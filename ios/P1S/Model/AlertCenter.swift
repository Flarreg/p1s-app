import Foundation
import Observation

/// What needs attention before the next print, worked out by the Rust core
/// from the printer's live status and the maintenance log (see
/// `evaluate_alerts`), and the gate every print start goes through.
///
/// - Minor: a badge on Dashboard and Maintenance.
/// - Serious: one "Print anyway?" listing what could go wrong.
/// - Critical: three confirmations; the second and third wait 3 seconds
///   before their button works, as the person asked.
@MainActor
@Observable
final class AlertCenter {
    static let shared = AlertCenter()

    /// The one way the app says what a critical problem does to printing,
    /// so the warning, the Dashboard and Device all say it alike.
    static let gateRule = "Until it's fixed, starting a print takes three confirmations."

    /// Set at launch; status is read from here.
    weak var printer: PrinterModel?

    /// The print start waiting on the gate, shown by `PrintGatePresenter`.
    var gate: GateRequest?

    struct GateRequest: Identifiable {
        let id = UUID()
        let critical: Bool
        let alerts: [IssueAlert]
        fileprivate let answer: CheckedContinuation<Bool, Never>
    }

    private init() {}

    var thresholds: AlertThresholds {
        let d = UserDefaults.standard
        var t = defaultAlertThresholds()
        if d.object(forKey: PrefKey.alertMinorHours) != nil { t.minorHoursBefore = max(0, d.double(forKey: PrefKey.alertMinorHours)) }
        if d.object(forKey: PrefKey.alertCriticalShare) != nil { t.criticalOverdueShare = max(0.1, d.double(forKey: PrefKey.alertCriticalShare)) }
        if d.object(forKey: PrefKey.alertCriticalGate) != nil { t.criticalGate = d.bool(forKey: PrefKey.alertCriticalGate) }
        return t
    }

    /// Test alerts set in the demo printer's options. Ignored for a real printer.
    var demoAlerts: [DemoAlert] {
        get {
            guard printer?.isDemo == true else { return [] }
            return Self.parseDemo(UserDefaults.standard.string(forKey: PrefKey.alertDemo) ?? "")
        }
        set {
            let raw = newValue.map { "\($0.id)=\(Self.name($0.level))" }.joined(separator: ",")
            UserDefaults.standard.set(raw, forKey: PrefKey.alertDemo)
            revision += 1
        }
    }

    /// Bumped when settings that feed the alerts change, so views redraw.
    var revision = 0

    /// The inputs of the last evaluation and its answer. Several views read
    /// `alerts` on every status report; when nothing that feeds the rules
    /// changed, they get the answer already worked out instead of another
    /// trip into Rust.
    private struct Inputs: Equatable {
        var status: StatusSnapshot?
        var revision: Int
        var due: [MaintenanceDue]
        var spools: [SpoolLevel]
        var thresholds: AlertThresholds
        var demo: [DemoAlert]
        var hotIdleMinutes: Int
    }

    /// Since when a heater has been on with nothing printing.
    @ObservationIgnored private var hotIdleSince: Date?
    /// Minutes before a heater left on with nothing printing becomes an alert.
    static let hotIdleLimit = 15

    /// Whole minutes a heater has been on with nothing printing, from the
    /// live status. The printer doesn't reliably turn heaters off by itself.
    private func hotIdleMinutes(_ status: StatusSnapshot?) -> Int {
        guard let s = status, !s.jobActive,
              (s.nozzleTarget ?? 0) > 0 || (s.bedTarget ?? 0) > 0 else {
            hotIdleSince = nil
            return 0
        }
        let since = hotIdleSince ?? Date()
        hotIdleSince = since
        return Int(Date().timeIntervalSince(since) / 60)
    }

    private static func hotIdleAlerts(_ status: StatusSnapshot?, minutes: Int) -> [IssueAlert] {
        guard let s = status, minutes >= hotIdleLimit else { return [] }
        let nozzle = (s.nozzleTarget ?? 0) > 0
        let what = nozzle && (s.bedTarget ?? 0) > 0 ? "The nozzle and bed have" : nozzle ? "The nozzle has" : "The bed has"
        let temp = nozzle ? Format.temp(s.nozzleTarget) : Format.temp(s.bedTarget)
        return [IssueAlert(id: "heater:idle", level: .minor, origin: .printer,
                           title: nozzle ? "Nozzle heater left on" : "Bed heater left on",
                           why: "\(what) been heating (\(temp)) for \(minutes) minutes with nothing printing.",
                           risk: "Nothing for the print. A heater left on unattended wears the hotend and is a fire risk.",
                           fix: "Turn it off on the Controls screen, or start a print.",
                           steps: [nozzle ? "Open Controls and tap Nozzle, then Turn off." : "Open Controls and tap Bed, then Turn off.",
                                   "Or start the print you heated it for."],
                           fixedWhen: "The heater shows Off on the Dashboard, and this note goes away.",
                           goTo: .controls, codeNote: "")]
    }
    @ObservationIgnored private var memo: (inputs: Inputs, alerts: [IssueAlert])?

    /// Everything that needs attention now, most urgent first.
    var alerts: [IssueAlert] {
        let store = MaintenanceStore.shared
        let due = store.items.map { item in
            MaintenanceDue(id: item.id, title: item.title, why: item.detail,
                           intervalHours: item.intervalHours, hoursLeft: store.hoursLeft(item))
        }
        // A status saved at the last run isn't the printer now: no alerts from it.
        let live = printer?.statusIsCached == true ? nil : printer?.status
        let inputs = Inputs(status: live, revision: revision, due: due,
                            spools: SpoolStore.shared.levels, thresholds: thresholds, demo: demoAlerts,
                            hotIdleMinutes: hotIdleMinutes(live))
        if let memo, memo.inputs == inputs { return memo.alerts }
        let all = evaluateAlerts(status: inputs.status, maintenance: due, thresholds: inputs.thresholds, demo: inputs.demo)
            + spoolAlerts(spools: inputs.spools)
            + Self.hotIdleAlerts(inputs.status, minutes: inputs.hotIdleMinutes)
        // Most urgent first, as evaluateAlerts sorts its own.
        let sorted = all.sorted { a, b in
            a.level != b.level ? Self.rank(a.level) > Self.rank(b.level) : a.id < b.id
        }
        memo = (inputs, sorted)
        return sorted
    }

    var worst: AlertLevel? { current.first?.level }

    /// The alert list as last worked out. Views read this, not `alerts`,
    /// so they redraw when the list changes rather than on every status
    /// report: the list is worked out once per change of its inputs here,
    /// instead of once in each view that shows it.
    private(set) var current: [IssueAlert] = []
    @ObservationIgnored private var tracking = false

    /// Starts keeping `current` up to date. Called once at launch.
    func startTracking() {
        guard !tracking else { return }
        tracking = true
        track()
    }

    private func track() {
        // Reading `alerts` here records what it depends on (status,
        // maintenance, rolls, demo options, revision); any change to those
        // runs this again once.
        let next = withObservationTracking { alerts } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
        if Self.key(next) != Self.key(current) { current = next }
    }

    private static func key(_ list: [IssueAlert]) -> [String] {
        list.map { "\($0.id)|\(rank($0.level))|\($0.title)|\($0.why)|\($0.risk)|\($0.fix)" }
    }

    private static func rank(_ l: AlertLevel) -> Int {
        switch l {
        case .minor: 0
        case .serious: 1
        case .critical: 2
        }
    }

    /// Call before any print starts. Returns false when the person backs out.
    /// True when a print could start with no warning to confirm, for a
    /// start with nobody there to answer one.
    var clearWithoutAsking: Bool {
        if case .clear = printGate(alerts: alerts) { return true }
        return false
    }

    func clearToPrint() async -> Bool {
        let list = alerts
        let decision = printGate(alerts: list)
        let critical: Bool
        let shown: [IssueAlert]
        switch decision {
        case .clear:
            return true
        case .confirm(let a):
            critical = false
            shown = a
        case .critical(let a):
            critical = true
            shown = a
        }
        // One gate at a time: a second start while one is open is refused.
        guard gate == nil else { return false }
        let ok = await withCheckedContinuation { cont in
            gate = GateRequest(critical: critical, alerts: shown, answer: cont)
        }
        Diagnostics.shared.note("Print gate (\(critical ? "critical" : "serious"), \(shown.count) alerts): \(ok ? "printed anyway" : "backed out")")
        return ok
    }

    /// The presenter's answer. Safe to call more than once.
    /// The last time printing went ahead past critical warnings, kept so the
    /// Device screen can say so afterwards.
    var lastOverride: String? {
        get { UserDefaults.standard.string(forKey: "pref.alerts.lastOverride") }
        set { UserDefaults.standard.set(newValue, forKey: "pref.alerts.lastOverride") }
    }

    /// Records that a print went ahead past critical warnings.
    func overrode(_ alerts: [IssueAlert]) {
        let when = Date().formatted(date: .abbreviated, time: .shortened)
        let what = alerts.map(\.title).joined(separator: ", ")
        lastOverride = "You printed past a critical warning on \(when): \(what)."
        Diagnostics.shared.note("Print started past critical warnings: \(what)")
        revision += 1
    }

    func answer(_ ok: Bool) {
        guard let g = gate else { return }
        gate = nil
        g.answer.resume(returning: ok)
    }

    static func name(_ level: AlertLevel) -> String {
        switch level {
        case .minor: "minor"
        case .serious: "serious"
        case .critical: "critical"
        }
    }

    static func parseDemo(_ raw: String) -> [DemoAlert] {
        raw.split(separator: ",").compactMap { pair in
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2, !parts[0].isEmpty else { return nil }
            let level: AlertLevel
            switch parts[1] {
            case "minor": level = .minor
            case "serious": level = .serious
            case "critical": level = .critical
            default: return nil
            }
            return DemoAlert(id: parts[0], level: level)
        }
    }
}
