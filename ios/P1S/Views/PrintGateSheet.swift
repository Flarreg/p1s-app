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
                    if request.critical {
                        Text("Step \(step) of \(steps)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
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
        case 1: return "This could damage the printer"
        case 2: return "Read this before you go on"
        default: return "Are you sure?"
        }
    }

    private var intro: String {
        guard request.critical else {
            return "There's something you should sort out first. You can still print."
        }
        switch step {
        case 1: return "Printing is held until you've been through three steps. Here's what's wrong and how to fix it."
        case 2: return "If you print now, this is what can happen. It may not be cheap to put right."
        default: return "Last check. The print starts as soon as you tap Print anyway."
        }
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button(role: request.critical ? .destructive : nil) {
                if step < steps {
                    step += 1
                } else {
                    AlertCenter.shared.answer(true)
                }
            } label: {
                Text(primaryLabel)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .tint(request.critical ? .red : Color.appAccent)
            .disabled(secondsLeft > 0)
            .accessibilityHint(secondsLeft > 0 ? "Available in \(secondsLeft) seconds" : "")

            Button("Don't print") { AlertCenter.shared.answer(false) }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .background(.bar)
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
