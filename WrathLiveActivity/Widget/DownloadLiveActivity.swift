import ActivityKit
import SwiftUI
import WidgetKit
import WrathActivityShared

@main struct WrathLiveActivityBundle: WidgetBundle {
    var body: some Widget { DownloadLiveActivity() }
}

/// Download progress on the Lock Screen and in the Dynamic Island. Tapping it opens Wrath's progress screen.
struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            LockScreenProgress(state: context.state)
                .padding(16)
                .activityBackgroundTint(nil)
                .activitySystemActionForegroundColor(.orange)
                .widgetURL(DownloadActivityAttributes.progressURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    StatusSymbol(state: context.state).font(.title2).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if let fraction = context.state.fraction, !context.state.failed {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                            .font(.headline.monospacedDigit()).padding(.trailing, 4)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(context.state.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        ProgressBar(state: context.state)
                        Text(context.state.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } compactLeading: {
                StatusSymbol(state: context.state)
            } compactTrailing: {
                ProgressRing(state: context.state).frame(width: 18, height: 18)
            } minimal: {
                ProgressRing(state: context.state).frame(width: 18, height: 18)
            }
            .keylineTint(.orange)
            .widgetURL(DownloadActivityAttributes.progressURL)
        }
    }
}

private struct StatusSymbol: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        Image(
            systemName: state.failed
                ? "exclamationmark.circle.fill" : state.finished ? "checkmark.circle.fill" : "arrow.down.circle.fill"
        )
        .foregroundStyle(state.failed ? Color.secondary : Color.orange)
    }
}

private struct LockScreenProgress: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            StatusSymbol(state: state).font(.system(size: 30))
            VStack(alignment: .leading, spacing: 6) {
                Text(state.title).font(.headline).lineLimit(1)
                ProgressBar(state: state)
                Text(state.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// A Live Activity can't animate an indeterminate bar, so an unknown size shows an empty track, not a guess.
private struct ProgressBar: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        if !state.failed {
            ProgressView(value: state.fraction ?? 0).tint(.orange)
        }
    }
}

private struct ProgressRing: View {
    let state: DownloadActivityAttributes.ContentState

    var body: some View {
        ZStack {
            Circle().stroke(.orange.opacity(0.3), lineWidth: 3)
            if state.failed {
                Image(systemName: "exclamationmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.orange)
            } else if let fraction = state.fraction {
                Circle().trim(from: 0, to: fraction)
                    .stroke(.orange, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            } else {
                Image(systemName: "arrow.down").font(.system(size: 9, weight: .bold)).foregroundStyle(.orange)
            }
        }
    }
}
