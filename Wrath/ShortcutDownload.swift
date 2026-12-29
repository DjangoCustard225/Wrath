import AppIntents
import WrathCore
import os

/// One run of the shortcut's action: asks what to save, downloads it, and asks what to do with it. With a format
/// chosen in the action, it asks nothing.
@MainActor final class ShortcutDownload {
    @MainActor struct Outcome {
        var saved: JobItem?
        /// Shown at the end, unless a menu or Wrath itself already made it clear.
        var message: String?
        var files: [IntentFile] { saved?.savedURLs.map { IntentFile(fileURL: $0) } ?? [] }
    }

    /// Unless iOS gives more, an action has about 30 seconds in the background. Wrath opens a little earlier.
    private static let backgroundTime = Duration.seconds(22)

    private let intent: DownloadLinkIntent
    private let clock = ContinuousClock()
    /// How long menus were open, which doesn't count towards that time.
    private var asking = Duration.zero
    private var store: DownloadStore { .shared }
    private var asks: Bool { intent.format == .ask }

    init(intent: DownloadLinkIntent) { self.intent = intent }

    func run() async throws -> Outcome {
        guard let url = LinkInput.parse(intent.link) else { throw DownloadLinkError.noLink }
        let lock = AppLockServices.controller
        // It couldn't be read if Wrath started before the device was unlocked.
        if lock.storageUnavailable { lock.reload() }
        guard !lock.isEnabled else { return try await open(url, "Unlock Wrath to download this link.") }
        guard !YouTubeLink.isCollection(url) else { return try await open(url, Self.choosesInWrath) }

        let started = clock.now
        // The link is checked while the menu is open.
        let work = Task { try await check(url) }
        defer { work.cancel() }
        var preferred = DownloadChoices(kind: store.kind, quality: store.quality, options: store.options)
        if asks {
            switch try await askWhatToSave(from: url) {
            case .video: preferred.kind = .video
            case .audio: preferred.kind = .audio
            case .gallery: preferred.kind = .images
            case .playlist(let playlist): return try await open(playlist, Self.choosesInWrath)
            case .more: return try await open(url, "Choose the options in Wrath.")
            }
        } else {
            preferred.kind = intent.format == .audio ? .audio : .video
        }
        guard let availability = try await work.value else {
            return try await open(url, "Sign in to \(url.siteName ?? "this website") in Wrath to download this link.")
        }
        guard availability.playlist == nil else { return try await open(url, Self.choosesInWrath) }
        guard !availability.mediaKinds.isEmpty else {
            throw DownloadLinkError.failed("No compatible formats were found for this link.")
        }

        let choices = try await choose(from: availability, preferring: preferred)
        let used = clock.now - started - asking
        let item = store.addFromShortcut(url, availability: availability, choices: choices)
        guard item.shortcut == .inBackground else {
            return Outcome(message: "Another download is running, so this one was added to Up Next in Wrath.")
        }
        try await finish(item, by: clock.now + max(.seconds(5), Self.backgroundTime - used))
        switch item.job.state {
        case .completed: return asks ? try await askWhatNext(item) : saved(item)
        case .failed: throw DownloadLinkError.failed(item.job.error ?? "The download stopped.")
        default: throw CancellationError()
        }
    }

    // MARK: - Menus

    private enum Request {
        case video, audio, gallery, more
        case playlist(URL)
    }

    private func ask(_ heading: String, _ rows: [ShortcutRow]) async throws -> ShortcutRow {
        let opened = clock.now
        defer { asking += clock.now - opened }
        ShortcutRow.show(rows)
        return try await intent.$choice.requestDisambiguation(among: rows, dialog: "\(heading)")
    }

    private func askWhatToSave(from url: URL) async throws -> Request {
        let isYouTube = YouTubeLink.videoID(url) != nil
        let playlist = YouTubeLink.playlist(containing: url)
        var rows = [ShortcutRow.video, .audio]
        if playlist != nil { rows.append(.playlist) }
        if !isYouTube { rows.append(.gallery) }
        rows.append(.more)
        switch try await ask("Wrath\n\(url.shortened)", rows).id {
        case ShortcutRow.audio.id: return .audio
        case ShortcutRow.gallery.id: return .gallery
        case ShortcutRow.playlist.id: return playlist.map { .playlist($0) } ?? .more
        case ShortcutRow.more.id: return .more
        default: return .video
        }
    }

    /// The quality or audio format, asked for only when the menu is on and there is something to choose.
    private func choose(
        from availability: CodecAvailability, preferring preferred: DownloadChoices
    ) async throws -> DownloadChoices {
        var preferred = preferred
        if let quality = intent.quality.value, !asks { preferred.quality = quality }
        if let format = intent.audioFormat.value, !asks { preferred.options.audioFormat = format }
        let choices = availability.adjusting(preferred)
        guard asks, choices.kind != .images else { return choices }
        let offered = availability.shortcutChoices(
            for: choices.kind, chosen: availability.shortcutChoice(for: choices))
        guard offered.count > 1 else { return choices }
        let rows = offered.map { ShortcutRow($0, size: size(of: $0, in: availability, choices: choices)) }
        let title = availability.title ?? "Download"
        let row = try await ask(
            "\(title)\n\(choices.kind == .audio ? "Choose a format" : "Choose a quality")", rows)
        guard let choice = ShortcutChoice(id: row.id) else { return choices }
        return availability.adjusting(choice.applied(to: choices))
    }

    /// The estimated size, such as "42 MB".
    private func size(
        of choice: ShortcutChoice, in availability: CodecAvailability, choices: DownloadChoices
    ) -> String? {
        let choices = availability.adjusting(choice.applied(to: choices))
        let options = availability.following(.current, choices.options, kind: choices.kind, quality: choices.quality)
        return availability.estimatedSize(kind: choices.kind, quality: choices.quality, options: options)
            .map(MediaLabels.bytes)
    }

    private func askWhatNext(_ item: JobItem) async throws -> Outcome {
        var outcome = Outcome(saved: item)
        var rows = [ShortcutRow.share, item.job.kind == .images ? .view : .play, .done]
        if !item.isInPhotos, !PhotoLibrarySaver.isDenied, PhotoLibraryCompatibility.canSave(item.job) {
            rows.insert(.photos, at: 0)
        }
        let place = item.isInPhotos ? "Saved to Library and Photos" : "Saved to Library"
        // It is saved, so closing the menu is the same as Done.
        guard let row = try? await ask("\(place)\n\(item.job.title)", rows) else { return outcome }
        switch row.id {
        case ShortcutRow.photos.id: outcome.message = try await saveToPhotos(item)
        case ShortcutRow.share.id: try await bringForward("Share it from Wrath.") { [store] in store.share(item) }
        case ShortcutRow.play.id: try await bringForward("Open it in Wrath.") { [store] in store.itemToOpen = item.id }
        default: break
        }
        return outcome
    }

    /// Returns what to say about it, if Wrath isn't on screen to say it.
    private func saveToPhotos(_ item: JobItem) async throws -> String? {
        guard PhotoLibrarySaver.isAllowed else {
            // iOS asks for permission only while Wrath is open.
            try await bringForward("Allow Wrath to add to Photos.") { [store] in await store.saveToPhotos([item]) }
            return nil
        }
        do {
            _ = try await PhotoLibrarySaver.save(item.savedURLs)
            item.isInPhotos = true
            return "Saved to Photos"
        } catch {
            return "It’s in Library, but not in Photos. \(error.localizedDescription)"
        }
    }

    private func saved(_ item: JobItem) -> Outcome {
        Outcome(
            saved: item, message: "Saved “\(item.job.title)” to \(item.isInPhotos ? "Library and Photos" : "Library").")
    }

    // MARK: - Checking and downloading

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

    /// Waits for the download. It ends with the shortcut, unless Wrath was opened to continue it.
    private func finish(_ item: JobItem, by deadline: ContinuousClock.Instant) async throws {
        let outOfTime = OSAllocatedUnfairLock(initialState: false)
        do {
            if #available(iOS 27, *), BackgroundTaskSetup.permitsLongShortcuts {
                try await intent.withMoreTime {
                    try await self.follow(item)
                } onTimeout: {
                    outOfTime.withLock { $0 = true }
                }
            } else if try await !follow(item, until: deadline) {
                try await bringForward("“\(item.job.title)” needs more time. Wrath will finish downloading it.") {
                    [store] in await store.continueInApp(item)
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
            if let deadline, clock.now >= deadline { return false }
            try await Task.sleep(for: .milliseconds(400))
        }
    }

    // MARK: - Opening Wrath

    private static let choosesInWrath: IntentDialog = "Choose what to download from this playlist in Wrath."

    private func open(_ url: URL, _ reason: IntentDialog) async throws -> Outcome {
        let preset = SharePreset(
            kind: intent.format == .video ? .video : intent.format == .audio ? .audio : nil,
            quality: intent.quality.value)
        try await bringForward(reason) { _ = LinkHandoff.shared.send(url.absoluteString, preset: preset) }
        return Outcome()
    }

    /// - Parameter reason: What iOS says if it asks before opening Wrath.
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

extension URL {
    /// Short enough for a menu's heading, such as "youtube.com/watch?v=jNQXAC9IVRw".
    fileprivate var shortened: String {
        let text = [siteName, path == "/" ? nil : path, query.map { "?" + $0 }].compactMap { $0 }.joined()
        return text.count > 40 ? text.prefix(39) + "…" : text
    }
}
