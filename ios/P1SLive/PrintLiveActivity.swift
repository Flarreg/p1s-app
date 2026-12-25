import ActivityKit
import SwiftUI
import WidgetKit

@main
struct PrintLiveBundle: WidgetBundle {
    var body: some Widget { PrintLiveActivity() }
}

/// The print on the Lock Screen. The countdown draws itself, so it keeps
/// moving with the app closed; everything else is as of the last report,
/// and says so. Once past its stale time it turns grey.
struct PrintLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PrintActivityAttributes.self) { context in
            LockScreenView(name: context.attributes.jobName, state: context.state, stale: context.isStale)
                .activityBackgroundTint(Color.black.opacity(0.6))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Text("\(context.state.percent)%").monospacedDigit() }
                DynamicIslandExpandedRegion(.trailing) { Countdown(state: context.state) }
                DynamicIslandExpandedRegion(.bottom) { Text(context.attributes.jobName).lineLimit(1) }
            } compactLeading: {
                Image(systemName: "printer")
            } compactTrailing: {
                Text("\(context.state.percent)%").monospacedDigit()
            } minimal: {
                Image(systemName: "printer")
            }
        }
    }
}

private struct Countdown: View {
    let state: PrintActivityAttributes.ContentState

    var body: some View {
        if state.phase == .printing, state.finishAt > Date() {
            Text(timerInterval: Date()...state.finishAt, countsDown: true)
                .monospacedDigit()
        } else {
            Text(state.phase == .paused ? "Paused" : "Starting")
        }
    }
}

private struct LockScreenView: View {
    let name: String
    let state: PrintActivityAttributes.ContentState
    let stale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).font(.headline).lineLimit(1)
                Spacer()
                Text("\(state.percent)%").font(.headline.monospacedDigit())
            }
            ProgressView(value: Double(state.percent), total: 100)
            HStack {
                Countdown(state: state).font(.subheadline)
                Spacer()
                Text(stale ? "Not updated since \(state.updatedAt.formatted(date: .omitted, time: .shortened))"
                           : "As of \(state.updatedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding()
        .opacity(stale ? 0.6 : 1)
    }
}
