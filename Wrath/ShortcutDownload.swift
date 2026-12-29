import AppIntents
import WrathCore
import os

/// One run of the shortcut's action: checks the link, asks how to save it, and downloads it.
@MainActor struct ShortcutDownload {
    @MainActor enum Outcome {
        case saved(JobItem)
        /// Another download is running, so this one waits for it.
        case queued
        /// Wrath opened with the link, because it needs someone to look at it.
        case openedWrath

        var saved: JobItem? {
            if case .saved(let item) = self { item } else { nil }
        }
        var files: [IntentFile] { saved?.savedURLs.map { IntentFile(fileURL: $0) } ?? [] }
        var dialog: IntentDialog {
            switch self {
            case .saved(let item):
                // The card names it, too.
                item.isInPhotos
                    ? IntentDialog(
                        full: "Saved “\(item.job.title)” to Library and Photos.",
                        supporting: "Saved to Library and Photos")
                    : IntentDialog(full: "Saved “\(item.job.title)” to Library.", supporting: "Saved to Library")
            case .queued: "Another download is running, so this one was added to Up Next in Wrath."
            case .openedWrath: "Continue in Wrath."
            }
        }
    }

    /// Unless iOS gives more, an action has about 30 seconds in the background. Wrath opens a little earlier.
    private static let backgroundTime = Duration.seconds(22)

    let intent: DownloadLinkIntent
    private var store: DownloadStore { .shared }

    init(intent: DownloadLinkIntent) { self.intent = intent }

    func run() async throws -> Outcome {
        guard let url = LinkInput.parse(intent.link) else { throw DownloadLinkError.noLink }
        let lock = AppLockServices.controller
        // It couldn't be read if Wrath started before the device was unlocked.
        if lock.storageUnavailable { lock.reload() }
        guard !lock.isEnabled else { return try await open(url, "Unlock Wrath to download this link.") }

        let clock = ContinuousClock()
        let started = clock.now
        guard let availability = try await check(url) else {
            return try await open(url, "Sign in to \(url.siteName ?? "this website") in Wrath to download this link.")
        }
        guard availability.playlist == nil else {
            return try await open(url, "Choose what to download from this playlist in Wrath.")
        }
        guard !availability.mediaKinds.isEmpty else {
            throw DownloadLinkError.failed("No compatible formats were found for this link.")
        }
        let used = clock.now - started
        let choices = try await choose(from: availability, at: url)
        let item = store.addFromShortcut(url, availability: availability, choices: choices)
        guard item.shortcut == .inBackground else { return .queued }
        try await finish(item, by: clock.now + max(.seconds(5), Self.backgroundTime - used))
        switch item.job.state {
        case .completed: return .saved(item)
        case .failed: throw DownloadLinkError.failed(item.job.error ?? "The download stopped.")
        default: throw CancellationError()
        }
    }

    // MARK: - Before the download

    /// What the link offers, or nil if its website wants an account first.
    private func check(_ url: URL) async throws -> CodecAvailability? {
        intent.progress.totalUnitCount = -1
        intent.progress.localizedDescription = "Checking link"
        let inspector = LinkInspector(timeout: .seconds(20))
        let work = Task { await inspector.inspect(url, immediately: true) }
        // Not `work` itself: the check gives up in time even if the website never answers.
        do {
            repeat { try await Task.sleep(for: .milliseconds(100)) } while inspector.loading
        } catch {
            work.cancel()
            throw error
        }
        if let availability = inspector.availability { return availability }
        if inspector.needsSignIn { return nil }
        throw DownloadLinkError.failed(inspector.error ?? "Wrath couldn’t check this link.")
    }

    private func choose(from availability: CodecAvailability, at url: URL) async throws -> DownloadChoices {
        var preferred = DownloadChoices(kind: store.kind, quality: store.quality, options: store.options)
        switch intent.format {
        case .ask: break
        case .video: preferred.kind = .video
        case .audio: preferred.kind = .audio
        }
        if let quality = intent.quality.value { preferred.quality = quality }
        if let format = intent.audioFormat.value { preferred.options.audioFormat = format }
        let options = ShortcutOptions(link: url, availability: availability, preferred: preferred)
        guard intent.format == .ask, options.needsAsking else { return options.choices }
        try await ask(options)
        return options.choices
    }

    #if WRATH_COMPATIBILITY
        private func ask(_ options: ShortcutOptions) async throws {
            if options.kinds.count > 1 {
                let format = try await intent.$format.requestDisambiguation(
                    among: [.video, .audio], dialog: "How do you want to save “\(options.title)”?")
                options.choose(format == .audio ? .audio : .video)
            }
            let offered = options.offered
            guard offered.count > 1 else { return }
            if options.kind == .audio {
                let formats = ShortcutAudioFormat.allCases.filter { format in
                    format.value.map { offered.contains(.audio($0)) } ?? false
                }
                let format = try await intent.$audioFormat.requestDisambiguation(
                    among: formats, dialog: "Which audio format?")
                if let format = format.value { options.choose(.audio(format)) }
            } else {
                let qualities = ShortcutQuality.allCases.filter { quality in
                    quality.value.map { offered.contains(.video($0)) } ?? false
                }
                guard qualities.count > 1 else { return }
                let quality = try await intent.$quality.requestDisambiguation(
                    among: qualities, dialog: "Which quality?")
                if let quality = quality.value { options.choose(.video(quality)) }
            }
        }
    #else
        private func ask(_ options: ShortcutOptions) async throws {
            await options.loadArtwork()
            ShortcutOptions.asking[options.id] = options
            defer { ShortcutOptions.asking[options.id] = nil }
            try await intent.requestConfirmation(
                actionName: .download, dialog: "How do you want to save “\(options.title)”?", showDialogAsPrompt: false,
                snippetIntent: DownloadOptionsSnippet(options: options.id))
        }
    #endif

    // MARK: - The download

    /// Waits for the download. It ends with the shortcut, unless Wrath was opened to continue it.
    private func finish(_ item: JobItem, by deadline: ContinuousClock.Instant) async throws {
        let outOfTime = OSAllocatedUnfairLock(initialState: false)
        do {
            if #available(iOS 27, *), BackgroundTaskSetup.permitsLongShortcuts {
                try await intent.withMoreTime {
                    try await follow(item)
                } onTimeout: {
                    outOfTime.withLock { $0 = true }
                }
            } else if try await !follow(item, until: deadline) {
                try await bringForward("“\(item.job.title)” needs more time. Wrath will finish downloading it.") {
                    await store.continueInApp(item)
                }
                try await follow(item)
            }
        } catch {
            guard item.shortcut == .inBackground else { throw error }
            if error is CancellationError, !outOfTime.withLock({ $0 }) {
                store.cancel(item)
            } else {
                store.stopForShortcut(item)
            }
            throw error
        }
    }

    /// Passes the download's progress on until it is done. Returns false if `deadline` comes first.
    @discardableResult private func follow(
        _ item: JobItem, until deadline: ContinuousClock.Instant? = nil
    ) async throws -> Bool {
        let progress = intent.progress
        var pace = SteadyProgress(now: ProcessInfo.processInfo.systemUptime)
        while true {
            let snapshot = store.progressSnapshot(item)
            pace.show(snapshot, on: progress, now: ProcessInfo.processInfo.systemUptime)
            progress.localizedDescription = snapshot.title
            progress.localizedAdditionalDescription = snapshot.subtitle
            guard store.runningID == item.id else { return true }
            if let deadline, ContinuousClock.now >= deadline { return false }
            try await Task.sleep(for: .milliseconds(400))
        }
    }

    // MARK: - Opening Wrath

    private func open(_ url: URL, _ reason: IntentDialog) async throws -> Outcome {
        let preset = SharePreset(
            kind: intent.format == .video ? .video : intent.format == .audio ? .audio : nil,
            quality: intent.quality.value)
        try await bringForward(reason) { _ = LinkHandoff.shared.send(url.absoluteString, preset: preset) }
        return .openedWrath
    }

    private func bringForward(_ reason: IntentDialog, then work: @MainActor () async -> Void) async throws {
        #if WRATH_COMPATIBILITY
            try await intent.requestToContinueInForeground(reason)
        #else
            try await intent.continueInForeground(reason, alwaysConfirm: false)
        #endif
        await work()
    }
}

#if WRATH_COMPATIBILITY
    extension DownloadLinkIntent: ForegroundContinuableIntent {}
#endif

/// What a checked link offers and what is chosen from it, while the shortcut asks.
@MainActor final class ShortcutOptions {
    /// The ones on screen. iOS makes their card again after every tap, from nothing but its `id`.
    static var asking: [String: ShortcutOptions] = [:]

    let id = UUID().uuidString
    let link: URL
    let availability: CodecAvailability
    private(set) var choices: DownloadChoices

    init(link: URL, availability: CodecAvailability, preferred: DownloadChoices) {
        self.link = link
        self.availability = availability
        choices = availability.adjusting(preferred)
    }

    var title: String { availability.title ?? link.siteName ?? "this link" }
    /// "Channel · 4:12", or the website if the source names nobody.
    var details: String {
        let author = availability.author.flatMap { $0.isEmpty ? nil : $0 } ?? link.siteName
        return [author, MediaLabels.duration(availability.duration)].compactMap { $0 }.joined(separator: " · ")
    }
    var kind: MediaKind { choices.kind }
    var kinds: [MediaKind] { availability.mediaKinds }
    var chosen: ShortcutChoice { availability.shortcutChoice(for: choices) }
    var offered: [ShortcutChoice] { availability.shortcutChoices(for: kind, chosen: chosen) }
    /// A gallery is saved whole, and there is nothing to choose from a single format.
    var needsAsking: Bool { kind != .images && (kinds.count > 1 || offered.count > 1) }

    func choose(_ choice: ShortcutChoice) { choices = availability.adjusting(choice.applied(to: choices)) }

    func choose(_ kind: MediaKind) {
        var changed = choices
        changed.kind = kind
        choices = availability.adjusting(changed)
    }

    /// The estimated size, such as "42 MB".
    func size(of choice: ShortcutChoice) -> String? {
        let choices = availability.adjusting(choice.applied(to: choices))
        let options = availability.following(
            .current, choices.options, kind: choices.kind, quality: choices.quality)
        return availability.estimatedSize(kind: choices.kind, quality: choices.quality, options: options)
            .map(MediaLabels.bytes)
    }

    /// Gets the cover into memory, where the card finds it, without holding the card up for long.
    func loadArtwork() async {
        guard let url = availability.thumbnail else { return }
        await ShortcutCover.load(url, within: .seconds(2))
    }
}
