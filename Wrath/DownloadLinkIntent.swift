import AppIntents
import WrathCore

/// A Shortcuts and Siri action that downloads a link without opening Wrath, and passes the files on to whatever
/// comes next in the shortcut.
struct DownloadLinkIntent: AppIntent, ProgressReportingIntent {
    static var title: LocalizedStringResource { "Download with Wrath" }
    static var description: IntentDescription {
        IntentDescription(
            "Downloads the video, audio, or photos at a link, saves them in Library, and returns the files. Wrath opens only when it needs you, such as to choose from a playlist or while App Lock is on.",
            resultValueName: "Downloaded Files")
    }
    #if WRATH_COMPATIBILITY
        static var openAppWhenRun: Bool { false }
    #else
        static var supportedModes: IntentModes { [.background, .foreground(.dynamic)] }
    #endif

    @Parameter(
        title: "Link", description: "A media link, or shared text that contains one.",
        inputOptions: String.IntentInputOptions(
            keyboardType: .URL, capitalizationType: .none, multiline: false, autocorrect: false),
        requestValueDialog: "Which link do you want to download?",
        inputConnectionBehavior: .connectToPreviousIntentResult)
    var link: String

    @Parameter(title: "Format", description: "What to save.", default: .ask)
    var format: ShortcutFormat

    @Parameter(
        title: "Quality", description: "The closest quality the video offers is used.", default: .preferred)
    var quality: ShortcutQuality

    @Parameter(title: "Audio Format", description: "What to save audio as.", default: .preferred)
    var audioFormat: ShortcutAudioFormat

    static var parameterSummary: some ParameterSummary {
        Switch(\.$format) {
            Case(.video) { Summary("Download \(\.$link) as \(\.$format) in \(\.$quality)") }
            Case(.audio) { Summary("Download \(\.$link) as \(\.$format) in \(\.$audioFormat)") }
            DefaultCase { Summary("Download \(\.$link) as \(\.$format)") }
        }
    }

    #if WRATH_COMPATIBILITY
        @MainActor func perform() async throws
            -> some IntentResult & ReturnsValue<[IntentFile]> & ProvidesDialog & ShowsSnippetView
        {
            let outcome = try await ShortcutDownload(intent: self).run()
            return .result(value: outcome.files, dialog: outcome.dialog, view: ShortcutResultCard(item: outcome.saved))
        }
    #else
        @MainActor func perform() async throws
            -> some IntentResult & ReturnsValue<[IntentFile]> & ProvidesDialog & ShowsSnippetIntent
        {
            let outcome = try await ShortcutDownload(intent: self).run()
            return .result(
                value: outcome.files, dialog: outcome.dialog,
                snippetIntent: DownloadResultSnippet(download: outcome.saved?.id))
        }
    #endif
}

/// Without this, iOS gives a shortcut's action about 30 seconds in the background.
@available(iOS 27, *) extension DownloadLinkIntent: LongRunningIntent, CancellableIntent {
    /// Runs `work` for as long as it takes, provided it keeps reporting progress.
    @concurrent func withMoreTime(
        _ work: @escaping @MainActor @Sendable () async throws -> Void, onTimeout: @escaping @Sendable () -> Void
    ) async throws {
        try await performBackgroundTask {
            try await work()
        } onCancel: { reason in
            if reason == .timeout { onTimeout() }
        }
    }
}

enum ShortcutFormat: String, AppEnum {
    case ask, video, audio

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Format" }
    static var caseDisplayRepresentations: [ShortcutFormat: DisplayRepresentation] {
        [
            .ask: DisplayRepresentation(title: "Ask Each Time", image: .init(systemName: "questionmark.circle")),
            .video: DisplayRepresentation(title: "Video", image: .init(systemName: "film")),
            .audio: DisplayRepresentation(title: "Audio", image: .init(systemName: "waveform")),
        ]
    }
}

enum ShortcutQuality: String, AppEnum {
    case preferred, best, p4320, p2160, p1440, p1080, p720, p480, p360, p240, p144

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Video Quality" }
    static var caseDisplayRepresentations: [ShortcutQuality: DisplayRepresentation] {
        [
            .preferred: "Wrath’s Quality Setting", .best: "Best Quality", .p4320: "4320p", .p2160: "2160p",
            .p1440: "1440p", .p1080: "1080p", .p720: "720p", .p480: "480p", .p360: "360p", .p240: "240p",
            .p144: "144p",
        ]
    }

    /// Nil for the one chosen in Wrath's Settings.
    var value: Quality? {
        switch self {
        case .preferred: nil
        case .best: .best
        default: Int(rawValue.dropFirst()).flatMap(Quality.init(rawValue:))
        }
    }
}

enum ShortcutAudioFormat: String, AppEnum {
    case preferred, original, mp3, flac, wav

    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Audio Format" }
    static var caseDisplayRepresentations: [ShortcutAudioFormat: DisplayRepresentation] {
        [
            .preferred: "Wrath’s Format Setting", .original: "Original", .mp3: "MP3", .flac: "FLAC", .wav: "WAV",
        ]
    }

    /// Nil for the one chosen in Wrath's Settings.
    var value: AudioFormat? { AudioFormat(rawValue: rawValue) }
}

enum DownloadLinkError: Error, CustomLocalizedStringResourceConvertible {
    case noLink
    case failed(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .noLink: "Wrath couldn’t find a media link in that input."
        case .failed(let reason): "\(reason)"
        }
    }
}

/// Lists the action in Shortcuts, Spotlight and Siri without any setup.
struct WrathShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: DownloadLinkIntent(),
            phrases: ["Download with \(.applicationName)", "Save a link with \(.applicationName)"],
            shortTitle: "Download Link", systemImageName: "arrow.down.circle")
    }
}
