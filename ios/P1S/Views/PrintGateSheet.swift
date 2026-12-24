import SwiftUI

/// Shows the print gate when a print start asks for it. Sits in RootView.
struct PrintGatePresenter: View {
    @State private var center = AlertCenter.shared
    @State private var appeared: UUID?

    var body: some View {
        Color.clear
            .task(id: center.gate?.id) {
                // A sheet that's already open stops this one showing, and
                // the print start would then wait for an answer nobody can
                // give. If it isn't up in 3 seconds, back out and say why.
                guard let request = center.gate else { return }
                try? await Task.sleep(for: .seconds(3))
                guard center.gate?.id == request.id, appeared != request.id else { return }
                center.answer(false)
                center.printer?.show(text: "The print didn't start: its warning couldn't open over another window. Close that window and try again.",
                                     isError: true)
            }
            // "Print anyway?" is a sheet; a critical gate is full screen,
            // like every critical warning (WarningScreen).
            .sheet(item: gate(critical: false), onDismiss: { center.answer(false) }) { request in
                PrintGateSheet(request: request)
                    .interactiveDismissDisabled()
                    .onAppear { appeared = request.id }
            }
            .fullScreenCover(item: gate(critical: true), onDismiss: { center.answer(false) }) { request in
                PrintGateSheet(request: request)
                    .followsAppTheme()
                    .onAppear { appeared = request.id }
            }
    }

    private func gate(critical: Bool) -> Binding<AlertCenter.GateRequest?> {
        Binding(
            get: { center.gate.flatMap { $0.critical == critical ? $0 : nil } },
            // Closing it any way counts as "Don't print", so the print start
            // waiting on the answer always gets one.
            set: { if $0 == nil, center.gate?.critical == critical { center.answer(false) } }
        )
    }
}

/// "Print anyway?" for serious alerts; three different steps for critical
/// ones, each more alarming than the last, modeled on the way GitHub
/// guards deleting a repository:
///
/// 1. What's wrong, the part at risk and the fix. No wait.
/// 2. Red: the damage spelled out, and what a repair means. 3 s wait.
/// 3. Final chance, all red: type "print anyway", wait 3 s, then press
///    and hold.
///
/// The waits were asked for, so a critical warning can't be tapped
/// through without being read.
struct PrintGateSheet: View {
    let request: AlertCenter.GateRequest
    @State private var step = 1
    /// Height of step 3's scrolling part, to centre its text in it.
    @State private var finalHeight: CGFloat = 0
    @State private var secondsLeft = 0
    @State private var typed = ""
    @FocusState private var typing: Bool

    private static let wait = 3
    static let phrase = "print anyway"

    private var typedOK: Bool {
        typed.trimmingCharacters(in: .whitespaces).lowercased() == Self.phrase
    }

    var body: some View {
        NavigationStack {
            Group {
                if !request.critical {
                    serious
                } else {
                    switch step {
                    case 1: criticalFirst
                    case 2: criticalSecond.dsTransition(.push(from: .trailing))
                    default: criticalFinal.dsTransition(.push(from: .trailing))
                    }
                }
            }
            .animation(.dsSpring, value: step)
            .navigationBarTitleDisplayMode(.inline)
            // A critical gate is full screen and each step names itself
            // ("Step 1 of 3…"), so it has no bar.
            .toolbar(request.critical ? .hidden : .automatic, for: .navigationBar)
        }
        .presentationDetents([.large])
        .sensoryFeedback(trigger: step) { _, new in new == 3 ? .error : .warning }
        .task(id: step) {
            // Step 1 has no wait; steps 2 and 3 of a critical gate do.
            guard request.critical, step > 1 else { secondsLeft = 0; return }
            // Already set by the button that moved here, so the wait shows
            // in the step's first frame.
            if secondsLeft == 0 { secondsLeft = Self.wait }
            while secondsLeft > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                secondsLeft -= 1
            }
        }
    }

    // MARK: Serious

    private var serious: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Print anyway?").font(.title2.weight(.semibold))
                Text("There's something you should sort out first. You can still print.")
                    .foregroundStyle(.secondary)
                ForEach(request.alerts, id: \.id) { AlertConsequence(alert: $0, showFix: true) }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Button { AlertCenter.shared.answer(true) } label: {
                    Text("Print anyway").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                Button("Don't print") { AlertCenter.shared.answer(false) }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .keyboardShortcut(.cancelAction)
            }
            .controlSize(.large)
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .background(.bar)
        }
    }

    // MARK: Critical, step 1: what's wrong and the fix

    private var criticalFirst: some View {
        let one = request.alerts.count == 1
        return WarningScreen(
            kind: "Step 1 of 3: critical problem",
            icon: "exclamationmark.octagon.fill",
            title: one ? "\(request.alerts[0].title) can damage your printer" : "\(request.alerts.count) problems can damage your printer",
            subtitle: "Until this is fixed, printing takes three confirmations. Here's what's wrong and how to fix it."
        ) {
            ForEach(request.alerts, id: \.id) { AlertConsequence(alert: $0, showFix: true) }
            if request.alerts.contains(where: { $0.origin == .printer || $0.origin == .demo }) {
                WarningControls()
            }
        } actions: {
            // The safe choice is the big one. No button takes Return,
            // so nothing goes through by reflex (Escape still cancels).
            dontPrintButton
            Button { secondsLeft = Self.wait; step = 2 } label: {
                Text("Print anyway…").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .tint(.statusRed)
            .accessibilityIdentifier("gate.next")
        }
    }

    // MARK: Critical, step 2: the damage, in red

    private var criticalSecond: some View {
        WarningScreen(
            kind: "Step 2 of 3: what can happen",
            icon: "exclamationmark.octagon.fill",
            title: "Printing now can break your printer",
            subtitle: "Here's what it can cost you if this goes wrong."
        ) {
            ForEach(request.alerts, id: \.id) { a in
                VStack(alignment: .leading, spacing: 6) {
                    Text(a.title).font(.headline)
                    Text(a.risk).foregroundStyle(Color.dangerText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.statusRed.opacity(0.5), lineWidth: 1))
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("What a repair means").font(.headline)
                consequence("The damaged part has to be repaired or replaced before you can print again.")
                consequence("Parts can take days to arrive, and the printer can't be used until then.")
                consequence("The print itself is likely to fail and waste the filament.")
            }
        } actions: {
            if secondsLeft > 0 { WaitBar(secondsLeft: secondsLeft, total: Self.wait) }
            dontPrintButton
            Button(role: .destructive) { secondsLeft = Self.wait; step = 3 } label: {
                // The count is on the button too, so waiting and ready
                // never look alike.
                Text(secondsLeft > 0 ? "I understand the risk (\(secondsLeft))" : "I understand the risk")
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .frame(maxWidth: .infinity)
            }
            // Waiting: a grey outline-style button that still reads in
            // light mode (a disabled filled button washes out to white).
            // It can't be pressed until the count ends.
            .buttonStyle(GateNextStyle(ready: secondsLeft == 0))
            .allowsHitTesting(secondsLeft == 0)
            .accessibilityAddTraits(secondsLeft > 0 ? .isStaticText : [])
            .accessibilityIdentifier("gate.next")
            .accessibilityHint(secondsLeft > 0 ? "Available in \(secondsLeft) seconds" : "")
        }
    }

    private func consequence(_ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "xmark.circle.fill").foregroundStyle(.statusRed)
        }
    }

    // MARK: Critical, step 3: final chance

    private var criticalFinal: some View {
        VStack(alignment: .leading, spacing: 0) {
        // The title stays put above the scrolling part, so the keyboard
        // can't push it out of sight.
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(.system(size: 40))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Step 3 of 3").font(.subheadline.weight(.semibold)).opacity(0.8)
                Text("Final chance").font(.largeTitle.weight(.bold))
            }
            Spacer(minLength: 12)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .padding(.bottom, 8)
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("You're about to print past a critical warning. If it goes wrong, the damage to the printer is done and can't be undone.")
                    .font(.title3)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(request.alerts, id: \.id) { a in
                        Label(a.title, systemImage: "exclamationmark.triangle.fill").font(.headline)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("To print anyway, type \(Text("\(Self.phrase)").bold()) below.")
                    TextField("", text: $typed, prompt: Text("Type the two words here").foregroundStyle(Color.white.opacity(0.45)))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($typing)
                        // Once the phrase is right the keyboard goes away, so
                        // it can't cover the hold button.
                        .onChange(of: typedOK) { _, ok in if ok { typing = false } }
                        .font(.title3.monospaced())
                        .padding(12)
                        .background(Color.black.opacity(0.22), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(typedOK ? 0.9 : 0.4), lineWidth: 1))
                        .accessibilityLabel("Type print anyway to continue")
                        .accessibilityIdentifier("gate.type")
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: 620, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            // Centred in the space there is, so a short warning on a big
            // screen doesn't leave the lower half of the sheet empty.
            .frame(maxWidth: .infinity, minHeight: finalHeight, alignment: .center)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { finalHeight = $0 }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        // Pinned to the bottom edge, which rides up with the keyboard, so
        // the hold is always in sight.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // The way out first and biggest, in the same place as on steps
            // 1 and 2. The bar rides up with the keyboard, so it's always
            // in sight.
            VStack(spacing: 10) {
                Button { AlertCenter.shared.answer(false) } label: {
                    Text("Don't print").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(.white)
                .foregroundStyle(Color.finalWarning)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("gate.cancel")
                HoldToOverride(label: overrideLabel,
                               waiting: secondsLeft,
                               locked: !typedOK) {
                    AlertCenter.shared.overrode(request.alerts)
                    AlertCenter.shared.answer(true)
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: 620)
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .frame(maxWidth: .infinity)
            .background(Color.finalWarning)
        }
        }
        .toolbar(.hidden, for: .navigationBar)
        .background(Color.finalWarning.ignoresSafeArea())
        .environment(\.colorScheme, .dark)
    }

    private var dontPrintButton: some View {
        Button { AlertCenter.shared.answer(false) } label: {
            Text("Don't print").frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.cancelAction)
    }

    /// Names what's at risk, so the last press says what it costs.
    private var overrideLabel: String {
        let names = request.alerts.map(\.title)
        if names.count == 1 { return "Hold to print with the \(names[0].lowercased())" }
        return "Hold to print with \(names.count) critical problems"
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
                    .foregroundStyle(alert.level == .critical ? .statusRed : .statusOrange)
                    .accessibilityHidden(true)
                Text(alert.title).font(.headline)
            }
            Text(alert.risk)
                .foregroundStyle(.statusRed)
                .fixedSize(horizontal: false, vertical: true)
            Text(alert.why)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if showFix {
                FixSteps(alert: alert).font(.subheadline)
            }
            Text(origin)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The same card as the full-screen warning's: a plain fill with an
        // edge in the alert's colour.
        .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder((alert.level == .critical ? Color.statusRed : Color.statusOrange).opacity(0.5), lineWidth: 1))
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
/// Letting go early starts again. Sits on the red final screen, so it's
/// drawn in white.
private struct HoldToOverride: View {
    let label: String
    let waiting: Int
    /// Until the phrase is typed.
    var locked = false
    let done: () -> Void
    @State private var progress: CGFloat = 0
    @State private var holding = false
    private static let seconds = 2.0

    private var ready: Bool { waiting == 0 && !locked }
    private var shown: String {
        if locked { return "Type \(PrintGateSheet.phrase) first" }
        if waiting > 0 { return "Wait \(waiting) s" }
        return label
    }

    var body: some View {
        Text(shown)
            .font(.body.weight(.semibold))
            .monospacedDigit()
            .multilineTextAlignment(.center)
            .foregroundStyle(ready ? Color.finalWarning : Color.white.opacity(0.7))
            .frame(maxWidth: .infinity, minHeight: 50)
            .padding(.horizontal, 12)
            .background {
                GeometryReader { geo in
                    // Locked: a dim outline. Ready: solid white. Held: a red
                    // bar fills it from the left over the two seconds.
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(ready ? Color.white : Color.black.opacity(0.25))
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.finalWarning.opacity(0.3))
                            .frame(width: geo.size.width * progress)
                    }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(ready ? 0.9 : 0.3), lineWidth: 1))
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
            .accessibilityLabel(shown)
            .accessibilityHint(ready ? "Press and hold for two seconds." : "")
            .accessibilityAction { if ready { done() } }
    }
}

/// The wait before a step's button works, shown big enough to read: the
/// seconds left and a bar that fills.
private struct WaitBar: View {
    let secondsLeft: Int
    let total: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Read this first. You can go on in \(secondsLeft) s.", systemImage: "timer")
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(Color.dangerText)
                .contentTransition(.numericText(countsDown: true))
            ProgressView(value: Double(total - secondsLeft), total: Double(total))
                .tint(.statusRed)
                .animation(.linear(duration: 1), value: secondsLeft)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}


/// Step 2's go-on button: grey with readable text while the count runs,
/// solid red once it may be pressed.
private struct GateNextStyle: ButtonStyle {
    let ready: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(ready ? Color.white : Color.secondary)
            // The same height and capsule as the large system button above
            // it, so the two choices differ by colour, not size.
            .frame(minHeight: 50)
            .background(
                Capsule()
                    .fill(ready ? Color.stopFill : Color(uiColor: .tertiarySystemFill))
            )
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

extension Color {
    /// The deep red of the gate's final step.
    static let finalWarning = Color(red: 0.62, green: 0.05, blue: 0.06)
}
