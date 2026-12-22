import AVKit

/// How a download keeps running after you leave Wrath.
enum BackgroundMode: String, CaseIterable, Identifiable {
    /// What iOS offers: its own progress task on iOS 26, or a short grace period before that.
    case standard
    /// Plays silence, which keeps iOS from suspending Wrath.
    case silentAudio
    /// Silence, with the progress shown in a floating Picture in Picture window.
    case pictureInPicture

    var id: String { rawValue }

    /// Whether Wrath keeps itself running, which also lets Up Next continue in the background.
    var staysAwake: Bool { self != .standard }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .silentAudio: "Silent audio"
        case .pictureInPicture: "Picture in Picture"
        }
    }

    var summary: String {
        switch self {
        case .standard:
            if #available(iOS 26, *) { return "iOS runs one download and shows its own progress." }
            return "iOS allows about 30 seconds after you leave Wrath."
        case .silentAudio: return "Plays silence so downloads and Up Next keep going. Your music isn’t interrupted."
        case .pictureInPicture: return "Silent audio, plus a floating window with progress and a pause button."
        }
    }

    @MainActor static var available: [BackgroundMode] {
        allCases.filter { $0 != .pictureInPicture || AVPictureInPictureController.isPictureInPictureSupported() }
    }

    /// The saved choice. LiveContainer runs Wrath inside its own app, where iOS never allows Wrath's background
    /// task, so silent audio is the default there.
    static var current: BackgroundMode {
        UserDefaults.standard.string(forKey: PreferenceKey.backgroundMode).flatMap(BackgroundMode.init) ?? initial
    }
    static var initial: BackgroundMode { isInLiveContainer ? .silentAudio : .standard }
    static var isInLiveContainer: Bool { ProcessInfo.processInfo.environment["LC_HOME_PATH"] != nil }
}
