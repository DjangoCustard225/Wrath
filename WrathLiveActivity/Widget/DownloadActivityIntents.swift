import AppIntents

// iOS runs a Live Activity's buttons in the app, matching these by name to the working versions in
// Wrath/DownloadActivityIntents.swift. Names and parameters must stay the same in both files.

struct SetDownloadPausedIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Pause or Resume Download" }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Download") var download: String
    @Parameter(title: "Paused") var paused: Bool

    init() {}
    init(download: String, paused: Bool) {
        self.download = download
        self.paused = paused
    }

    func perform() async throws -> some IntentResult { .result() }
}

struct CancelDownloadIntent: LiveActivityIntent {
    static var title: LocalizedStringResource { "Cancel Download" }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Download") var download: String

    init() {}
    init(download: String) { self.download = download }

    func perform() async throws -> some IntentResult { .result() }
}
