import Foundation
import UserNotifications

/// A local notification when failure detection raises an alert, so the
/// person hears about it while the app is open in Split View or on another
/// screen. iPadOS doesn't run the detector in the background.
enum FailureNotifier {
    static func post(_ finding: WatchFinding, job: String?) {
        guard Prefs.watchNotify else { return }
        let content = UNMutableNotificationContent()
        content.title = finding.title
        let name = job.flatMap { $0.isEmpty ? nil : $0 } ?? "Your print"
        content.body = "\(name): \(finding.detail)"
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        let request = UNNotificationRequest(identifier: "app.p1s.watch.\(UUID().uuidString)",
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

extension WatchFindingKind {
    var icon: String {
        switch self {
        case .spaghetti: "scribble.variable"
        case .partMoved: "arrow.left.and.right.square"
        case .nothingOnPlate: "square.dashed"
        case .cameraDark: "lightbulb.slash"
        case .nozzleTemperature: "flame"
        case .bedTemperature: "square.stack.3d.down.forward"
        case .layerStalled: "pause.circle"
        case .partFanOff: "fan.slash"
        case .spoolLow: "circle.dashed"
        }
    }

    /// Seen in the camera picture, as opposed to the printer's reports.
    var fromCamera: Bool {
        switch self {
        case .spaghetti, .partMoved, .nothingOnPlate, .cameraDark: true
        default: false
        }
    }
}

extension WatchMode {
    var label: String {
        switch self {
        case .idle: "Off"
        case .learning: "Learning the print"
        case .watching: "Watching camera and reports"
        case .reportsOnly: "Watching the printer's reports"
        }
    }
}
