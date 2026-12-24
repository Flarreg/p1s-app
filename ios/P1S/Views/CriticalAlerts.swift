import SwiftUI

/// Critical alerts get in the way on purpose: a popup the moment one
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
            .sheet(item: $popup) { p in
                CriticalAlertSheet(alerts: p.alerts) {
                    popup = nil
                    router.section = .device
                }
                .onAppear { appeared = p.id }
            }
    }
}

private struct CriticalAlertSheet: View {
    let alerts: [IssueAlert]
    let showFix: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // The blunt line, naming what's wrong once; the card
                    // under it doesn't repeat the name.
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .foregroundStyle(.statusRed)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(alerts.count == 1 ? alerts[0].title : "\(alerts.count) critical problems")
                            Text(alerts.count == 1 ? "This can severely damage your printer." : "These can severely damage your printer.")
                                .font(.body).foregroundStyle(.secondary)
                        }
                    }
                    .font(.title2.weight(.semibold))
                    ForEach(alerts, id: \.id) { CriticalDetail(alert: $0, showTitle: alerts.count > 1) }
                    EmergencyStopPanel()
                    Text("Until this is fixed, starting a print takes three confirmations. That lifts by itself once it's fixed.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                .padding(24)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    // Only Emergency stop is red; fixing it is the calm way out.
                    Button { showFix() } label: {
                        Text("Show me how to fix it").frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("I understand") { dismiss() }
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                // The sheet's own colour, so the buttons don't sit on a
                // separate band.
                .background(Color(uiColor: .systemBackground))
            }
        }
        .presentationDetents([.large])
    }
}

/// What's wrong, what it can damage and how to fix it, for one alert.
struct CriticalDetail: View {
    let alert: IssueAlert
    var showTitle = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showTitle { Text(alert.title).font(.headline) }
            row("What's wrong", alert.why, color: .primary)
            row("What it can damage", alert.risk, color: .dangerText)
            row("How to fix it", alert.fix, color: .primary)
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
                    Button("How to fix it") { router.section = .device }
                        .buttonStyle(.bordered)
                }
                ForEach(critical, id: \.id) { CriticalDetail(alert: $0) }
                EmergencyStopPanel()
            }
            .padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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

    /// Red for warning text on light red: darker than system red in light
    /// mode so it reads at 4.5:1, system red in dark mode.
    static let dangerText = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .systemRed
            : UIColor(red: 0.70, green: 0.07, blue: 0.08, alpha: 1)
    })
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
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.statusRed)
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
