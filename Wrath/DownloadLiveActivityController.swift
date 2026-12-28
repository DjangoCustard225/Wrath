@preconcurrency import ActivityKit
import UIKit
import WrathActivityShared
import WrathCore

/// Shows download progress on the Lock Screen and in the Dynamic Island when iOS isn't already showing its
/// own continued-processing progress for the download. One activity follows Up Next from download to download,
/// because iOS only lets an activity start while Wrath is open.
@MainActor final class DownloadLiveActivityController {
    private typealias State = DownloadActivityAttributes.ContentState
    /// Seconds between updates. Each one draws the activity again, and nobody sees it while Wrath is open.
    private static var interval: TimeInterval { UIApplication.shared.applicationState == .active ? 10 : 2 }
    /// Without an update for this long, the activity says the download stopped.
    private static let staleAfter: TimeInterval = 90
    private var activity: Activity<DownloadActivityAttributes>?
    /// Set when this download's activity could not start, so it isn't requested on every update.
    private var unavailable = false
    private var latest: State?
    private var lastUpdate: TimeInterval = 0

    /// Removes activities left on the Lock Screen by a run that iOS or the user ended.
    static func removeLeftovers() {
        Task {
            for activity in Activity<DownloadActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// - Parameter now: Rather than when the next update is due.
    func update(_ glance: DownloadGlance, now isDue: Bool) {
        let state = Self.state(glance)
        guard let activity else {
            start(with: state)
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let moved = state.id != latest?.id || state.stage != latest?.stage
        // Unchanged progress still refreshes now and then, so a long quiet step isn't taken for a stopped one.
        let wait = state == latest ? Self.staleAfter / 3 : isDue || moved ? 0 : Self.interval
        guard now - lastUpdate >= wait else { return }
        latest = state
        lastUpdate = now
        Task { await activity.update(Self.content(state)) }
    }

    /// Ends the activity, leaving the result visible for a while if Wrath is in the background.
    func end(_ glance: DownloadGlance, inForeground: Bool) {
        // The next download tries again, for example after Live Activities are turned on in Settings.
        unavailable = false
        guard let activity else { return }
        self.activity = nil
        latest = nil
        let policy: ActivityUIDismissalPolicy =
            glance.state == .cancelled || inForeground ? .immediate : .after(.now + 15 * 60)
        let content = ActivityContent(state: Self.state(glance), staleDate: nil)
        Task { await activity.end(content, dismissalPolicy: policy) }
    }

    /// Removes the activity because iOS shows its own progress instead.
    func dismiss() {
        guard let activity else { return }
        self.activity = nil
        latest = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private func start(with state: State) {
        // Activities can only start while Wrath is in the foreground, which is when downloads begin.
        guard !unavailable, ActivityAuthorizationInfo().areActivitiesEnabled else {
            unavailable = true
            return
        }
        do {
            activity = try Activity.request(attributes: DownloadActivityAttributes(), content: Self.content(state))
            latest = state
            lastUpdate = ProcessInfo.processInfo.systemUptime
        } catch {
            unavailable = true
        }
    }

    private static func content(_ state: State) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: .now + staleAfter)
    }

    private static func state(_ glance: DownloadGlance) -> State {
        let progress = glance.progress
        let stage: DownloadActivityAttributes.Stage =
            switch glance.state {
            case .queued, .resolving: .preparing
            case .downloading: glance.paused ? .paused : .downloading
            case .processing: .processing
            case .completed: .finished
            case .failed, .cancelled: .failed
            }
        let detail =
            stage == .paused
            ? "Paused" : progress.transferred ?? (stage == .downloading ? "Starting" : progress.subtitle)
        return State(
            id: glance.id.uuidString, title: progress.title.limited(toBytes: 240),
            source: glance.source?.limited(toBytes: 100), stage: stage, detail: detail, rate: progress.rate,
            remaining: progress.remaining, fraction: progress.fraction, thumbnail: glance.thumbnail,
            waiting: glance.waiting, controls: !progress.hidesDetails)
    }
}
