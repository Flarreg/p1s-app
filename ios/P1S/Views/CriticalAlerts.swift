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

    struct Popup: Identifiable {
        let id = UUID()
        let alerts: [IssueAlert]
    }

    var body: some View {
        let _ = model.status
        let _ = AlertCenter.shared.revision
        let critical = AlertCenter.shared.alerts.filter { $0.level == .critical }
        Color.clear
            .onChange(of: critical.map(\.id), initial: true) { _, ids in
                // Forget ones that cleared, so a comeback pops up again.
                shown.formIntersection(ids)
                let new = critical.filter { !shown.contains($0.id) }
                guard !new.isEmpty else { return }
                shown.formUnion(new.map(\.id))
                popup = Popup(alerts: new)
            }
            .sheet(item: $popup) { p in
                CriticalAlertSheet(alerts: p.alerts) {
                    popup = nil
                    router.section = .device
                }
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
                    Label(alerts.count == 1 ? "This can severely damage your printer" : "\(alerts.count) problems can severely damage your printer",
                          systemImage: "exclamationmark.octagon.fill")
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.red)
                    ForEach(alerts, id: \.id) { CriticalDetail(alert: $0) }
                    EmergencyStopPanel()
                    Text("Printing stays held behind three warnings until this is fixed. It lifts by itself once it is.")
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
                    .buttonStyle(.bordered)
                    Button("I understand") { dismiss() }
                        .frame(minHeight: 44)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(.bar)
            }
        }
        .presentationDetents([.large])
    }
}

/// What's wrong, what it can damage and how to fix it, for one alert.
struct CriticalDetail: View {
    let alert: IssueAlert

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(alert.title).font(.headline)
            row("What's wrong", alert.why, color: .primary)
            row("What it can damage", alert.risk, color: .dangerText)
            row("How to fix it", alert.fix, color: .primary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.red.opacity(0.35), lineWidth: 1))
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
        let _ = model.status
        let critical = AlertCenter.shared.alerts.filter { $0.level == .critical }
        if !critical.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Printing is held", systemImage: "exclamationmark.octagon.fill")
                        .font(.headline).foregroundStyle(.red)
                    Spacer()
                    Button("How to fix it") { router.section = .device }
                        .buttonStyle(.bordered)
                }
                ForEach(critical, id: \.id) { CriticalDetail(alert: $0) }
                EmergencyStopPanel()
            }
            .padding(16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .transition(.move(edge: .top).combined(with: .opacity))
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
    @State private var confirm = false
    private var stop: EmergencyStop { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(role: .destructive) { confirm = true } label: {
                Label("Emergency stop", systemImage: "stop.circle.fill")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(stop.running)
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
                Text("Stops the print, turns both heaters off, runs every fan at full to cool it, and turns the light on. Power stays on.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        // A solid alert, not a popover: this is the one step that ends a print.
        .alert("Emergency stop?", isPresented: $confirm) {
            Button("Cancel", role: .cancel) {}
            Button("Stop everything", role: .destructive) { stop.run(model) }
        } message: {
            Text(model.status?.jobActive == true
                 ? "Stops the print for good and turns both heaters off. The fans run at full to cool the printer."
                 : "Turns both heaters off and runs the fans at full to cool the printer.")
        }
    }

    @ViewBuilder private func icon(_ s: EmergencyStop.Step.State) -> some View {
        switch s {
        case .waiting: ProgressView().controlSize(.mini)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .sent: Image(systemName: "paperplane.circle.fill").foregroundStyle(.orange)
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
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
    /// Red for warning text on light red: darker than system red in light
    /// mode so it reads at 4.5:1, system red in dark mode.
    static let dangerText = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? .systemRed
            : UIColor(red: 0.70, green: 0.07, blue: 0.08, alpha: 1)
    })
}
