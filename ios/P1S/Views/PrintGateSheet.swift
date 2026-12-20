import SwiftUI

/// Shows the print gate when a print start asks for it. Sits in RootView.
struct PrintGatePresenter: View {
    @State private var center = AlertCenter.shared

    var body: some View {
        Color.clear
            .sheet(item: $center.gate, onDismiss: { center.answer(false) }) { request in
                PrintGateSheet(request: request)
                    .interactiveDismissDisabled()
            }
    }
}

/// "Print anyway?" for serious alerts; three steps for critical ones.
///
/// The second and third critical steps keep their button off for 5 seconds.
/// That wait was asked for: it's there so a critical warning can't be
/// tapped through without being read.
struct PrintGateSheet: View {
    let request: AlertCenter.GateRequest
    @State private var step = 1
    @State private var secondsLeft = 0

    private var steps: Int { request.critical ? 3 : 1 }
    private static let wait = 5

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(headline).font(.title2.weight(.semibold))
                    Text(intro).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(request.alerts, id: \.id) { a in
                            AlertConsequence(alert: a, showFix: step == 1)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .safeAreaInset(edge: .bottom) { buttons }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Don't print") { AlertCenter.shared.answer(false) }
                }
            }
        }
        .presentationDetents([.large])
        .task(id: step) {
            // Step 1 has no wait; steps 2 and 3 of a critical gate do.
            guard request.critical, step > 1 else { secondsLeft = 0; return }
            secondsLeft = Self.wait
            while secondsLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                secondsLeft -= 1
            }
        }
    }

    private var headline: String {
        guard request.critical else { return "Print anyway?" }
        switch step {
        case 1: return "This can severely damage your printer"
        case 2: return "Printing now risks a repair"
        default: return "Are you sure?"
        }
    }

    private var intro: String {
        guard request.critical else {
            return "There's something you should sort out first. You can still print."
        }
        switch step {
        case 1: return "Printing is held until this is fixed or you've read what can go wrong. Here's what it is and how to fix it."
        case 2: return "If you print now, this is what can happen to the printer. Parts damaged this way have to be replaced."
        default: return "Last check. The print starts as soon as you tap Print anyway."
        }
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            if request.critical {
                // On a critical warning the safe choice is the big one. No
                // button takes Return, so nothing goes through by reflex
                // (Escape still cancels).
                Button { AlertCenter.shared.answer(false) } label: {
                    Text("Don't print").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                if step < steps {
                    Button(role: .destructive) { step += 1 } label: {
                        Text(primaryLabel).monospacedDigit().frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .tint(secondsLeft > 0 ? .gray : .red)
                    .disabled(secondsLeft > 0)
                    .accessibilityHint(secondsLeft > 0 ? "Available in \(secondsLeft) seconds" : "")
                } else {
                    HoldToOverride(label: overrideLabel, waiting: secondsLeft) {
                        AlertCenter.shared.overrode(request.alerts)
                        AlertCenter.shared.answer(true)
                    }
                }
            } else {
                Button {
                    AlertCenter.shared.answer(true)
                } label: {
                    Text("Print anyway").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                Button("Don't print") { AlertCenter.shared.answer(false) }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.bar)
    }

    /// Names what's at risk, so the last press says what it costs.
    private var overrideLabel: String {
        let names = request.alerts.map(\.title)
        if names.count == 1 { return "Hold to print anyway, despite: \(names[0].lowercased())" }
        return "Hold to print anyway, despite \(names.count) critical problems"
    }

    private var primaryLabel: String {
        let base = step < steps ? "Continue" : "Print anyway"
        return secondsLeft > 0 ? "\(base) (\(secondsLeft))" : base
    }
}

/// One alert in the gate: the consequence in red, why, and the fix.
private struct AlertConsequence: View {
    let alert: IssueAlert
    let showFix: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: alert.level == .critical ? "exclamationmark.octagon.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(alert.level == .critical ? .red : .orange)
                    .accessibilityHidden(true)
                Text(alert.title).font(.headline)
            }
            Text(alert.risk)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
            Text(alert.why)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if showFix {
                Text("Fix: \(alert.fix)")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(origin)
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(alert.level == .critical ? 0.08 : 0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var origin: String {
        switch alert.origin {
        case .printer: "Reported by the printer"
        case .maintenanceLog: "From your maintenance log"
        case .demo: "Test alert from the demo printer"
        case .spoolTracker: "From this app's count of the roll"
        }
    }
}

/// The last step of a critical warning: press and hold for two seconds,
/// with the fill showing how far along, so it can't happen by a stray tap.
/// Letting go early starts again.
private struct HoldToOverride: View {
    let label: String
    let waiting: Int
    let done: () -> Void
    @State private var progress: CGFloat = 0
    @State private var holding = false
    private static let seconds = 2.0

    var body: some View {
        let ready = waiting == 0
        Text(ready ? label : "Wait \(waiting) s")
            .font(.body.weight(.semibold))
            .multilineTextAlignment(.center)
            .foregroundStyle(ready ? Color.red : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.horizontal, 12)
            .background {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.secondary.opacity(0.12))
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.25))
                            .frame(width: geo.size.width * progress)
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(ready ? Color.red.opacity(0.6) : Color.secondary.opacity(0.3), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onLongPressGesture(minimumDuration: Self.seconds, maximumDistance: 40) {
                guard ready else { return }
                done()
            } onPressingChanged: { pressing in
                guard ready else { return }
                holding = pressing
                withAnimation(pressing ? .linear(duration: Self.seconds) : .easeOut(duration: 0.2)) {
                    progress = pressing ? 1 : 0
                }
            }
            .sensoryFeedback(.warning, trigger: holding) { _, new in new }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(ready ? label : "Wait \(waiting) seconds")
            .accessibilityHint("Press and hold for two seconds.")
            .accessibilityAction { if ready { done() } }
    }
}
