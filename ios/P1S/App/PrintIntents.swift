import AppIntents
import Foundation

/// Siri and Shortcuts: ask how the print is going, or pause it. No new
/// screens; both run inside the app. Pausing asks to confirm first, like the
/// Pause button does. Resume and stop aren't offered by voice: stopping
/// can't be undone, and resuming needs a look at the plate first.

/// Waits for a report newer than `seconds` old, up to `timeout`. False when
/// none came, so the answer says so instead of reading out old figures.
@MainActor
private func freshStatus(_ printer: PrinterModel, seconds: UInt32 = 5, timeout: Duration = .seconds(10)) async -> Bool {
    printer.wake()
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if printer.isConnected, let age = printer.secondsSinceUpdate(), age <= seconds, printer.status != nil { return true }
        try? await Task.sleep(for: .milliseconds(250))
    }
    return false
}

struct PrintStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Check my print"
    static let description = IntentDescription("Says what the printer is doing, how far along the print is, and when it should finish.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let printer = AlertCenter.shared.printer, printer.isConfigured else {
            return .result(dialog: "No printer is set up in the app yet.")
        }
        guard await freshStatus(printer), let s = printer.status else {
            return .result(dialog: "The printer didn't answer. Check that it's on and on the same Wi-Fi as this iPad.")
        }
        return .result(dialog: IntentDialog(stringLiteral: Self.sentence(s)))
    }

    @MainActor
    static func sentence(_ s: StatusSnapshot) -> String {
        let name = s.jobName.flatMap { $0.isEmpty ? nil : $0 } ?? "The print"
        switch s.state {
        case .printing, .preparing:
            var parts = ["\(name) is \(s.percent.map { "\($0)% done" } ?? "printing")"]
            if let left = s.remainingMinutes, left > 0 {
                parts.append("\(Format.duration(minutes: left)) left")
                if let at = Format.finishTime(minutes: left) { parts.append("done at \(at)") }
            }
            return parts.joined(separator: ", ") + "."
        case .paused:
            return "\(name) is paused at \(s.percent.map { "\($0)%" } ?? "part way")."
        case .finished:
            return "\(name) has finished."
        case .failed:
            return s.errorText.map { "\(name) stopped. \($0)" } ?? "\(name) stopped."
        case .idle:
            return "The printer is idle."
        case .unknown:
            return "The printer is on, but it didn't say what it's doing."
        }
    }
}

struct PausePrintIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause my print"
    static let description = IntentDescription("Pauses the print after you confirm. Resume it from the app or the printer.")
    static let openAppWhenRun = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let printer = AlertCenter.shared.printer, printer.isConfigured else {
            return .result(dialog: "No printer is set up in the app yet.")
        }
        guard await freshStatus(printer), let s = printer.status else {
            return .result(dialog: "The printer didn't answer, so nothing was paused.")
        }
        guard s.state == .printing || s.state == .preparing else {
            return .result(dialog: IntentDialog(stringLiteral: PrintStatusIntent.sentence(s) + " There's nothing to pause."))
        }
        let name = s.jobName.flatMap { $0.isEmpty ? nil : $0 } ?? "the print"
        // A plain spoken question: confirmations with a custom view have
        // been reported to fail under Siri.
        try await requestConfirmation(
            result: .result(dialog: IntentDialog(stringLiteral: "Pause \(name)? The nozzle stays hot while it's paused.")),
            confirmationActionName: .custom(acceptLabel: "Pause", acceptAlternatives: [], denyLabel: "Cancel",
                                            denyAlternatives: [], destructive: false)
        )
        guard let session = printer.currentSession else {
            return .result(dialog: "The printer disconnected, so nothing was paused.")
        }
        do {
            switch try await session.pause() {
            case .confirmed: return .result(dialog: "Paused. Resume it from the app or the printer.")
            case .sent: return .result(dialog: "Sent the pause. The printer hasn't confirmed it yet, so check the app.")
            }
        } catch {
            return .result(dialog: "The pause didn't go through. Check the app.")
        }
    }
}

struct PrintDeckShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PrintStatusIntent(),
                    phrases: ["How's my print in \(.applicationName)", "Check my print in \(.applicationName)"],
                    shortTitle: "Check my print", systemImageName: "printer")
        AppShortcut(intent: PausePrintIntent(),
                    phrases: ["Pause my print in \(.applicationName)"],
                    shortTitle: "Pause my print", systemImageName: "pause.circle")
    }
}
