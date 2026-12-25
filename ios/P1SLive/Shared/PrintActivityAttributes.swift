#if canImport(ActivityKit)
import ActivityKit
import Foundation

/// What the Lock Screen shows for a print. Shared by the app, which starts
/// and updates it, and the widget extension, which draws it. Only in the
/// separate Lock Screen build (PrintDeck-live.ipa).
struct PrintActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case preparing, printing, paused }
        var phase: Phase
        var percent: Int
        /// When the printer said it would finish, as of `updatedAt`.
        var finishAt: Date
        /// When the app last heard from the printer. With the app closed
        /// nothing new arrives, so the Lock Screen says "as of" this time.
        var updatedAt: Date
    }

    var jobName: String
}
#endif
