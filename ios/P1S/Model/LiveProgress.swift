import Foundation

/// The print on the Lock Screen, in the separate Lock Screen build only
/// (compiled with LIVE_ACTIVITY). In the main build this does nothing.
///
/// iPadOS shows Live Activities on iPad from iPadOS 26. The app can only
/// update it while it runs; with the app closed the countdown keeps going
/// by itself and the rest says "as of" the last report. When and how often
/// to update is decided by p1s-assist's live rules.
@MainActor
final class LiveProgress {
    static let shared = LiveProgress()

    #if LIVE_ACTIVITY && canImport(ActivityKit)
    private var activity: Any?
    private var shown: LiveShown?
    #endif

    func observe(_ s: StatusSnapshot) {
        #if LIVE_ACTIVITY && canImport(ActivityKit)
        if #available(iOS 16.2, *) { update(s) }
        #endif
    }
}

#if LIVE_ACTIVITY && canImport(ActivityKit)
import ActivityKit

@available(iOS 16.2, *)
extension LiveProgress {
    private var current: Activity<PrintActivityAttributes>? { activity as? Activity<PrintActivityAttributes> }

    fileprivate func update(_ s: StatusSnapshot) {
        let now = Date()
        let percent = UInt8(clamping: Int(s.percent ?? 0))
        let finish = now.addingTimeInterval(TimeInterval(s.remainingMinutes ?? 0) * 60)
        let step = liveActivityStep(shown: shown, state: s.state, percent: percent,
                                    finishAt: finish.timeIntervalSince1970, now: now.timeIntervalSince1970)
        let phase: PrintActivityAttributes.ContentState.Phase
        switch s.state {
        case .paused: phase = .paused
        case .preparing: phase = .preparing
        default: phase = .printing
        }
        let state = PrintActivityAttributes.ContentState(phase: phase, percent: Int(percent), finishAt: finish, updatedAt: now)
        // Grey once well past the expected finish with no news.
        let content = ActivityContent(state: state, staleDate: finish.addingTimeInterval(10 * 60))
        switch step {
        case .nothing:
            return
        case .start:
            guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
            let name = s.jobName.flatMap { $0.isEmpty ? nil : $0 } ?? "Print"
            activity = try? Activity.request(attributes: PrintActivityAttributes(jobName: name), content: content)
        case .update:
            guard let current else { shown = nil; return }
            Task { await current.update(content) }
        case .end:
            if let current {
                let final = ActivityContent(state: state, staleDate: nil)
                Task { await current.end(final, dismissalPolicy: .after(now.addingTimeInterval(15 * 60))) }
            }
            activity = nil
            shown = nil
            return
        }
        if current != nil {
            shown = LiveShown(state: s.state, percent: percent, finishAt: finish.timeIntervalSince1970, sentAt: now.timeIntervalSince1970)
        }
    }
}
#endif
