import SwiftUI

/// Critical alerts get in the way on purpose: a full-screen warning the moment one
/// appears, and a red card at the top of the dashboard until it's fixed.
/// Each alert pops up once; if it clears and comes back, it pops up again.
/// Minor and serious alerts stay as badges and the one question at print
/// start, with no popups.
struct CriticalAlertPresenter: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router
    @State private var shown: Set<String> = []
    @State private var popup: Popup?
    /// Set when the popup is on screen. Another sheet that's already open
    /// stops a new one showing; until this is set, the popup is offered
    /// again every 2 seconds, so it appears as soon as that sheet closes.
    @State private var appeared: UUID?

    struct Popup: Identifiable {
        let id = UUID()
        let alerts: [IssueAlert]
    }

    var body: some View {
        let critical = AlertCenter.shared.current.filter { $0.level == .critical }
        Color.clear
            .onChange(of: critical.map(\.id), initial: true) { _, ids in
                // Forget ones that cleared, so a comeback pops up again.
                shown.formIntersection(ids)
                let new = critical.filter { !shown.contains($0.id) }
                guard !new.isEmpty else { return }
                shown.formUnion(new.map(\.id))
                popup = Popup(alerts: new)
            }
            .task(id: popup?.id) {
                guard let first = popup else { return }
                for _ in 0..<150 {
                    try? await Task.sleep(for: .seconds(2))
                    guard let current = popup, appeared != current.id else { return }
                    // Not on screen yet: offer it again.
                    popup = nil
                    try? await Task.sleep(for: .milliseconds(50))
                    popup = Popup(alerts: first.alerts)
                    return
                }
            }
            // Full screen, like every critical warning (WarningScreen).
            .fullScreenCover(item: $popup) { p in
                CriticalAlertSheet(alerts: p.alerts, showFix: {
                    popup = nil
                    router.section = .device
                }, go: { place in
                    popup = nil
                    router.open(place)
                })
                .followsAppTheme()
                .onAppear { appeared = p.id }
            }
    }
}

private struct CriticalAlertSheet: View {
    let alerts: [IssueAlert]
    let showFix: () -> Void
    /// Closes the warning and opens the screen where a fix starts.
    let go: (AlertPlace) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let one = alerts.count == 1
        WarningScreen(
            kind: one ? "Critical problem" : "\(alerts.count) critical problems",
            icon: "exclamationmark.octagon.fill",
            title: one ? alerts[0].title : "Your printer has \(alerts.count) problems that can damage it",
            subtitle: one ? "This can damage your printer. Fix it before you print again." : "Fix these before you print again."
        ) {
            // The title already names a single problem, so its card doesn't.
            // With one problem, its screen is the big button at the bottom.
            ForEach(alerts, id: \.id) { CriticalDetail(alert: $0, showTitle: !one, go: one ? nil : go) }
            // The steps say "Bed off below" and the like: the controls they
            // need are here, so fixing it never means leaving the warning.
            if alerts.contains(where: { $0.origin == .printer || $0.origin == .demo }) {
                WarningControls()
            }
            Text(AlertCenter.gateRule)
                .font(.footnote).foregroundStyle(.secondary)
        } actions: {
            // Pinned with the buttons, so it's on screen however long the
            // steps above are (in landscape they pushed it out of sight).
            EmergencyStopPanel()
                .padding(.bottom, 4)
            // Only the emergency stop is red; fixing it is the calm way out.
            if one, let place = alerts[0].goTo {
                Button { go(place) } label: {
                    Label(FixSteps.label(place), systemImage: FixSteps.icon(place)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityHint("Closes this warning and goes to the screen where the fix starts")
            } else {
                Button { showFix() } label: {
                    Text("Open Device").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            // A plain text button under the main one: a grey pill on the
            // dark page was nearly invisible.
            Button { dismiss() } label: {
                Text("Close").frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.cancelAction)
            .accessibilityHint("The problem stays on the Dashboard and Device screens")
        }
    }
}

/// What's wrong, what it can damage and how to fix it, for one alert.
struct CriticalDetail: View {
    let alert: IssueAlert
    var showTitle = true
    /// Opens the screen where the fix starts. Nil hides that button.
    var go: ((AlertPlace) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showTitle { Text(alert.title).font(.headline) }
            row("What's wrong", alert.why, color: .primary)
            row("What it can damage", alert.risk, color: .dangerText)
            FixSteps(alert: alert, go: go)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A plain card with a red edge: grey labels stay readable on it,
        // which they weren't on a pink fill.
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.statusRed.opacity(0.5), lineWidth: 1))
    }

    private func row(_ label: String, _ text: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The red card at the top of the dashboard while anything is critical.
struct CriticalAlertCard: View {
    @Environment(PrinterModel.self) private var model
    @Environment(Router.self) private var router

    var body: some View {
        let critical = AlertCenter.shared.current.filter { $0.level == .critical }
        if !critical.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Fix this before printing", systemImage: "exclamationmark.octagon.fill")
                        .font(.headline).foregroundStyle(.statusRed)
                    Spacer()
                    Button("Open Device") { router.section = .device }
                        .buttonStyle(.bordered)
                }
                ForEach(critical, id: \.id) { CriticalDetail(alert: $0, go: { router.open($0) }) }
                // The steps name "Bed off below" and the like, as on the
                // full-screen warning; without these the card's steps
                // pointed at buttons that weren't there.
                if critical.contains(where: { $0.origin == .printer || $0.origin == .demo }) {
                    WarningControls()
                }
                EmergencyStopPanel()
            }
            .padding(DS.panelInset)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: DS.card)
            .dsTransition(.move(edge: .top).combined(with: .opacity))
        }
    }
}

// MARK: - Emergency stop

/// Everything the P1S accepts over the network to make it safe at once:
/// stop the print, both heaters off, every fan the app controls at full to
/// cool down, and the chamber light on so the camera shows what happened.
/// The P1S has no remote power-off; cutting power needs a smart plug.
@MainActor
@Observable
final class EmergencyStop {
    static let shared = EmergencyStop()

    /// What it does, in the one place it's described.
    static let summary = "Turns both heaters off, runs every fan at full to cool the printer and turns the light on. A running print is stopped for good. Power stays on."

    struct Step: Identifiable {
        let id: String
        let title: String
        var state: State = .waiting
        enum State { case waiting, done, sent, failed(String) }
    }

    private(set) var steps: [Step] = []
    private(set) var running = false
    var started: Bool { !steps.isEmpty }

    func run(_ model: PrinterModel) {
        guard !running, let session = model.currentSession else {
            model.show(text: "Not connected to the printer, so nothing was sent. Switch the printer off at its power switch.", isError: true)
            return
        }
        let printing = model.status?.jobActive == true
        var plan: [(String, String, (PrinterSession) async throws -> CommandResult)] = []
        if printing { plan.append(("stop", "Stop the print", { try await $0.stop() })) }
        plan += [
            ("nozzle", "Nozzle heater off", { try await $0.setNozzleTemp(celsius: 0) }),
            ("bed", "Bed heater off", { try await $0.setBedTemp(celsius: 0) }),
            ("part", "Part fan to full", { try await $0.setFan(fan: .part, percent: 100) }),
            ("aux", "Side fan to full", { try await $0.setFan(fan: .aux, percent: 100) }),
            ("chamber", "Exhaust fan to full", { try await $0.setFan(fan: .chamber, percent: 100) }),
            ("light", "Chamber light on, for the camera", { try await $0.setLight(on: true) }),
        ]
        steps = plan.map { Step(id: $0.0, title: $0.1) }
        running = true
        Task { @MainActor in
            for (i, item) in plan.enumerated() {
                do {
                    let r = try await item.2(session)
                    steps[i].state = r == .confirmed ? .done : .sent
                } catch {
                    steps[i].state = .failed(describe(error))
                }
            }
            running = false
        }
    }

    func reset() {
        guard !running else { return }
        steps = []
    }
}

/// The emergency stop button, its one confirmation and what it did.
struct EmergencyStopPanel: View {
    @Environment(PrinterModel.self) private var model
    private var stop: EmergencyStop { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // One deliberate gesture, no extra popup: hold for a second.
            HoldToStop(disabled: stop.running) { stop.run(model) }
            if stop.started {
                ForEach(stop.steps) { step in
                    HStack(spacing: 8) {
                        icon(step.state)
                        Text(step.title)
                        Spacer()
                        Text(label(step.state)).font(.footnote).foregroundStyle(.secondary)
                    }
                    .font(.subheadline)
                }
                if let s = model.status {
                    Text("Nozzle \(Format.temp(s.nozzleTemp)), bed \(Format.temp(s.bedTemp)), cooling")
                        .font(.subheadline.monospacedDigit())
                        .contentTransition(.numericText())
                        .animation(.snappy, value: s.nozzleTemp)
                }
                Text("The printer can't be switched off from the app. To cut the power, use the switch on the back of the printer.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(EmergencyStop.summary)
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func icon(_ s: EmergencyStop.Step.State) -> some View {
        switch s {
        case .waiting: ProgressView().controlSize(.mini)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.statusGreen)
        case .sent: Image(systemName: "paperplane.circle.fill").foregroundStyle(.statusOrange)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.statusRed)
        }
    }

    private func label(_ s: EmergencyStop.Step.State) -> String {
        switch s {
        case .waiting: "Sending"
        case .done: "Printer confirmed"
        case .sent: "Sent, not confirmed yet"
        case .failed(let why): why
        }
    }
}

extension Color {
    /// Status colours: the system colours in dark mode, darker ones in light
    /// mode (Apple's Increase Contrast shades) so status text and marks
    /// read at 4.5:1 on white. System orange and green are 2.2:1 there.
    // 0xAD5700 (hue 30°) rather than 0xC93400 (hue 16°), which read as red
    // beside statusRed in light mode. 5.07:1 on white, 4.55:1 on grouped grey.
    static let statusOrange = adaptive(dark: .systemOrange, light: 0xAD5700)
    static let statusGreen = adaptive(dark: .systemGreen, light: 0x1E7A34)
    static let statusRed = adaptive(dark: .systemRed, light: 0xD70015)
    /// The favourite star: a deep gold in light mode (system yellow is
    /// 1.5:1 on white).
    static let statusGold = adaptive(dark: .systemYellow, light: 0x9A6700)

    private static func adaptive(dark: UIColor, light hex: UInt32) -> Color {
        let lightColor = UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                                 blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : lightColor })
    }

    /// Red for warning text: darker than system red in light mode, and
    /// Apple's increased-contrast red (#FF6961) in dark mode, so it reads at
    /// 4.5:1 or better on the dark cards (system red was 4.1:1 on #2C2C2E).
    static let dangerText = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 0.412, blue: 0.380, alpha: 1)
            : UIColor(red: 0.70, green: 0.07, blue: 0.08, alpha: 1)
    })
    /// The emergency stop's fill: deep red in both modes, so its white text
    /// reads at 5.4:1 (system red under white was 3.4:1).
    static let stopFill = Color(red: 0.843, green: 0.0, blue: 0.082)
}

/// Emergency stop as a press-and-hold: a second's hold, with the bar
/// filling, so it can't go off by a brush of the hand but needs no popup.
private struct HoldToStop: View {
    let disabled: Bool
    let action: () -> Void
    @State private var progress: CGFloat = 0
    @State private var holding = false
    private static let seconds = 1.0

    var body: some View {
        Label(holding ? "Keep holding…" : "Hold for emergency stop", systemImage: "stop.circle.fill")
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.stopFill)
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.3))
                            .frame(width: geo.size.width * progress)
                    }
                }
            }
            .opacity(disabled ? 0.5 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onLongPressGesture(minimumDuration: Self.seconds, maximumDistance: 40) {
                guard !disabled else { return }
                progress = 0
                holding = false
                action()
            } onPressingChanged: { pressing in
                guard !disabled else { return }
                holding = pressing
                withAnimation(pressing ? .linear(duration: Self.seconds) : .easeOut(duration: 0.2)) {
                    progress = pressing ? 1 : 0
                }
            }
            .sensoryFeedback(.warning, trigger: holding) { _, new in new }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("Emergency stop")
            .accessibilityHint(EmergencyStop.summary + " Press and hold for one second.")
            .accessibilityAction { if !disabled { action() } }
    }
}

extension ShapeStyle where Self == Color {
    static var statusOrange: Color { Color.statusOrange }
    static var statusGreen: Color { Color.statusGreen }
    static var statusRed: Color { Color.statusRed }
    static var statusGold: Color { Color.statusGold }
}

/// How to fix an alert: numbered steps, one act each, then what fixed
/// looks like, and a button to the screen where the fix starts.
struct FixSteps: View {
    let alert: IssueAlert
    /// Opens the screen for `alert.goTo`. Nil leaves the button out.
    var go: ((AlertPlace) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("How to fix it").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            if alert.steps.isEmpty {
                Text(alert.fix).fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(alert.steps.enumerated()), id: \.offset) { i, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(i + 1).")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 18, alignment: .trailing)
                        Text(step).fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if !alert.fixedWhen.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("You'll know it's fixed when").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    Text(alert.fixedWhen).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 4)
            }
            if !alert.codeNote.isEmpty {
                Text(alert.codeNote)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let place = alert.goTo, let go {
                Button {
                    go(place)
                } label: {
                    Label(Self.label(place), systemImage: Self.icon(place))
                }
                .buttonStyle(.bordered)
                .padding(.top, 4)
                .accessibilityHint("Goes to the screen where the fix starts")
            }
        }
    }

    static func label(_ place: AlertPlace) -> String {
        switch place {
        case .controls: "Open Controls"
        case .device: "Open Device"
        case .maintenance: "Open Maintenance"
        case .sdCard: "Open SD card"
        case .settings: "Open Settings"
        }
    }

    static func icon(_ place: AlertPlace) -> String {
        switch place {
        case .controls: "slider.horizontal.3"
        case .device: "printer"
        case .maintenance: "wrench.and.screwdriver"
        case .sdCard: "sdcard"
        case .settings: "gearshape"
        }
    }
}

extension Router {
    /// Shows the screen where an alert's fix starts.
    func open(_ place: AlertPlace) {
        switch place {
        case .controls: section = .controls
        case .device: section = .device
        case .maintenance:
            section = .device
            showMaintenance = true
        case .sdCard: section = .files
        case .settings: section = .settings
        }
    }
}

/// The printer's controls a critical fault needs at once, on the warning
/// itself: live temperatures with each heater's off switch, pause or stop
/// for a running print, and the fans at full to cool down.
struct WarningControls: View {
    @Environment(PrinterModel.self) private var model
    @State private var confirmStop = false

    var body: some View {
        let s = model.status
        let connected = model.isConnected
        VStack(alignment: .leading, spacing: 12) {
            Text("Printer controls").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            heater("Nozzle", icon: "flame", now: s?.nozzleTemp, target: s?.nozzleTarget, key: "nozzle") {
                try await $0.setNozzleTemp(celsius: 0)
            }
            heater("Bed", icon: "square.stack.3d.down.forward", now: s?.bedTemp, target: s?.bedTarget, key: "bed") {
                try await $0.setBedTemp(celsius: 0)
            }
            HStack(spacing: 10) {
                if s?.jobActive == true {
                    if s?.state == .paused {
                        Button {
                            confirmStop = true
                        } label: {
                            Label("Stop print", systemImage: "stop.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(.statusRed)
                    } else {
                        Button {
                            model.perform("Pause", success: "Paused") { try await $0.pause() }
                        } label: {
                            Label(model.pending == "Pause" ? "Pausing…" : "Pause print", systemImage: "pause.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.pending != nil)
                        Button {
                            confirmStop = true
                        } label: {
                            Label("Stop print", systemImage: "stop.fill").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .tint(.statusRed)
                    }
                }
                Button {
                    for fan in [FanKind.part, .aux, .chamber] {
                        model.perform("Fans to full", key: "fan.\(fan)") { try await $0.setFan(fan: fan, percent: 100) }
                    }
                } label: {
                    Label("Fans to full", systemImage: "fan").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Runs the part, aux and chamber fans at full to cool the printer")
            }
            .controlSize(.large)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .disabled(!connected)
        .overlay(alignment: .bottomLeading) {
            if !connected {
                Text("Not connected to the printer, so these can't be sent.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .padding(16)
            }
        }
        .confirmationDialog("Stop this print?", isPresented: $confirmStop, titleVisibility: .visible) {
            Button("Stop print", role: .destructive) {
                model.perform("Stop", success: "Print stopped") { try await $0.stop() }
            }
        } message: {
            Text("The job is canceled and can't be resumed.")
        }
    }

    /// A heater's live temperature, its target, and its off switch.
    private func heater(_ title: String, icon: String, now: Float?, target: Float?, key: String,
                        off: @escaping (PrinterSession) async throws -> CommandResult) -> some View {
        let on = (target ?? 0) > 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(on ? "\(Format.temp(now)) heating to \(Format.temp(target))" : "\(Format.temp(now)), heater off")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 12)
                Button {
                    model.perform("\(title) off", key: key, off)
                } label: {
                    Text("\(title) off").frame(minWidth: 96)
                }
                .buttonStyle(.borderedProminent)
                .tint(.statusRed)
                .disabled(!on)
                .accessibilityHint(on ? "Turns the \(title.lowercased()) heater off" : "The heater is already off")
            }
            if model.commandStates[key] != nil {
                CommandStatus(key: key).padding(.leading, 32)
            }
        }
    }
}
