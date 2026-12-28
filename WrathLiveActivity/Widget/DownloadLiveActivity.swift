import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit
import WrathActivityShared

private typealias ActivityState = DownloadActivityAttributes.ContentState

@main struct WrathLiveActivityBundle: WidgetBundle {
    var body: some Widget { DownloadLiveActivity() }
}

/// Download progress on the Lock Screen and in the Dynamic Island. Tapping it opens Wrath's progress screen.
struct DownloadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DownloadActivityAttributes.self) { context in
            LockScreenProgress(state: context.state, isStale: context.isStale)
                .padding(16)
                .activityBackgroundTint(nil)
                .activitySystemActionForegroundColor(.orange)
                .widgetURL(DownloadActivityAttributes.progressURL)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Artwork(state: state, width: 64).padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Percentage(state: state).font(.headline).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Heading(state: state).frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            ProgressBar(state: state)
                            Details(state: state, isStale: context.isStale)
                        }
                        Controls(state: state, isStale: context.isStale)
                    }
                    .padding(.horizontal, 4)
                }
            } compactLeading: {
                StageSymbol(stage: state.stage)
            } compactTrailing: {
                ProgressRing(state: state).frame(width: 18, height: 18)
            } minimal: {
                ProgressRing(state: state).frame(width: 18, height: 18)
            }
            .keylineTint(.orange)
            .widgetURL(DownloadActivityAttributes.progressURL)
        }
    }
}

private struct LockScreenProgress: View {
    let state: ActivityState
    let isStale: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Artwork(state: state, width: 72)
                Heading(state: state).frame(maxWidth: .infinity, alignment: .leading)
                Controls(state: state, isStale: isStale)
            }
            ProgressBar(state: state)
            Details(state: state, isStale: isStale)
        }
    }
}

private struct Heading: View {
    let state: ActivityState

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(state.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            if let source = state.source {
                Text(source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }
}

/// The media's thumbnail, or the stage's symbol when there is none to show.
private struct Artwork: View {
    let state: ActivityState
    let width: CGFloat

    var body: some View {
        if let image = state.thumbnail.flatMap(UIImage.init(data:)) {
            Image(uiImage: image).resizable().scaledToFill()
                .frame(width: width, height: width * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
        } else {
            StageSymbol(stage: state.stage).font(.system(size: 28))
        }
    }
}

private struct StageSymbol: View {
    let stage: DownloadActivityAttributes.Stage

    private var name: String {
        switch stage {
        case .preparing: "link.circle.fill"
        case .downloading: "arrow.down.circle.fill"
        case .paused: "pause.circle.fill"
        case .processing: "gearshape.circle.fill"
        case .finished: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        }
    }

    var body: some View {
        Image(systemName: name).foregroundStyle(stage == .failed ? Color.secondary : Color.orange)
    }
}

private struct Percentage: View {
    let state: ActivityState

    var body: some View {
        if let fraction = state.fraction, state.stage.isRunning {
            Text(fraction, format: .percent.precision(.fractionLength(0)).rounded(rule: .down)).monospacedDigit()
                .contentTransition(.numericText(value: fraction))
        }
    }
}

/// "42% · 120 MB of 280 MB" beside "3.4 MB/s · 1m 20s left", then what waits in Up Next.
private struct Details: View {
    let state: ActivityState
    let isStale: Bool

    private var pace: String { [state.rate, state.remaining].compactMap { $0 }.joined(separator: " · ") }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isStale && state.stage.isRunning {
                Text("Stopped. Open Wrath to continue.")
            } else {
                HStack(spacing: 6) {
                    Percentage(state: state)
                    Text(state.detail)
                    Spacer(minLength: 8)
                    Text(pace).monospacedDigit().layoutPriority(1)
                }
                if state.waiting > 0 {
                    Label("\(state.waiting) more in Up Next", systemImage: "list.bullet")
                }
            }
        }
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
}

private struct Controls: View {
    let state: ActivityState
    let isStale: Bool

    var body: some View {
        if state.controls && state.stage.isRunning && !isStale {
            HStack(spacing: 8) {
                if state.stage == .downloading || state.stage == .paused {
                    let paused = state.stage == .paused
                    Button(intent: SetDownloadPausedIntent(download: state.id, paused: !paused)) {
                        symbol(paused ? "play.fill" : "pause.fill")
                    }
                    .tint(.orange)
                    .accessibilityLabel(paused ? "Resume download" : "Pause download")
                }
                Button(intent: CancelDownloadIntent(download: state.id)) { symbol("xmark") }
                    .tint(.secondary)
                    .accessibilityLabel("Cancel download")
            }
            .buttonStyle(.bordered).buttonBorderShape(.circle)
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.footnote.weight(.bold)).frame(width: 18, height: 18)
    }
}

/// A Live Activity can't animate an indeterminate bar, so an unknown size shows an empty track, not a guess.
private struct ProgressBar: View {
    let state: ActivityState

    var body: some View {
        if state.stage != .failed {
            ProgressView(value: state.fraction ?? 0).tint(state.stage == .paused ? .secondary : .orange)
        }
    }
}

private struct ProgressRing: View {
    let state: ActivityState

    private var symbol: String? {
        switch state.stage {
        case .failed: "exclamationmark"
        case .finished: "checkmark"
        case .paused: "pause.fill"
        default: state.fraction == nil ? "arrow.down" : nil
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(.orange.opacity(0.3), lineWidth: 3)
            if let fraction = state.fraction, state.stage != .failed {
                Circle().trim(from: 0, to: fraction)
                    .stroke(.orange, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if let symbol {
                Image(systemName: symbol).font(.system(size: 8, weight: .bold)).foregroundStyle(.orange)
            }
        }
    }
}
