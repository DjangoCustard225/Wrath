import AppIntents

// The Live Activity's buttons. WrathLiveActivity/Widget/DownloadActivityIntents.swift declares the same
// intents for the widget to show; iOS runs these, in the app. They stay out of Shortcuts, and do nothing
// while App Lock is on.

struct SetDownloadPausedIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Pause or Resume Download" }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Download") var download: String
    @Parameter(title: "Paused") var paused: Bool

    @MainActor func perform() async throws -> some IntentResult {
        if let store = DownloadStore.current, let item = store.controllableItem(id: download), item.isPaused != paused {
            store.toggleDownloadPause(item)
        }
        return .result()
    }
}

struct CancelDownloadIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Cancel Download" }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Download") var download: String

    @MainActor func perform() async throws -> some IntentResult {
        if let store = DownloadStore.current, let item = store.controllableItem(id: download) { store.cancel(item) }
        return .result()
    }
}
