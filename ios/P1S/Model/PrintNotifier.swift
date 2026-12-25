import Foundation
import UserNotifications

/// "Your print is due to finish" reminders.
///
/// iPadOS doesn't let the app keep its printer connection open in the
/// background, so it can't see the print end. Instead, when the app leaves
/// the foreground mid-print, it schedules one local notification for the
/// finish time the printer last reported, and cancels it on return.
enum PrintNotifier {
    private static let id = "app.p1s.print-due"

    /// Ask for permission. Called when the person turns the setting on.
    static func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        return granted
    }

    /// True when iPadOS allows this app's notifications.
    static func isAllowed() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        default: return false
        }
    }

    /// The app is going to the background: remind at the reported finish.
    static func scheduleIfPrinting(_ status: StatusSnapshot?) {
        cancel()
        guard Prefs.notifyWhenDue,
              let status, status.jobActive, status.state != .paused,
              let minutes = status.remainingMinutes, minutes > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Print due to finish"
        let job = status.jobName.flatMap { $0.isEmpty ? nil : $0 } ?? "Your print"
        // The clock time stays useful when the notification is read later.
        let at = Format.finishTime(minutes: minutes).map { " at \($0)" } ?? " now"
        content.body = "\(job) should have finished\(at), going by the time left when you closed the app."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(minutes) * 60, repeats: false)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: trigger))
    }

    /// The bed has cooled after a print, seen while the app is open (in
    /// Split View, or on another screen).
    static func plateCooled(job: String?, celsius: Int) {
        let content = UNMutableNotificationContent()
        content.title = "The plate has cooled"
        let name = job.flatMap { $0.isEmpty ? nil : $0 } ?? "Your print"
        content.body = "The bed is below \(Format.temp(Float(celsius))). \(name) should come off the plate easily now."
        content.sound = .default
        let request = UNNotificationRequest(identifier: "app.p1s.plate-cooled", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// Back in the app: the live status takes over again.
    static func cancel() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
    }
}
