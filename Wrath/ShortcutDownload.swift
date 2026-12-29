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
    private let card = ShortcutCard()
    private let clock = ContinuousClock()
    /// How long menus were open, which doesn't count towards that time.
    private var asking = Duration.zero
    private var store: DownloadStore { .shared }
    private var asks: Bool { intent.format == .ask }

    init(intent: DownloadLinkIntent) { self.intent = intent }

    func run() async throws -> Outcome {
        defer { card.finish() }
        do { return try await download() } catch {
            if let cancellation = card.cancellation { throw cancellation }
            // Done was tapped before anything was chosen.
            if card.isClosed, error is CancellationError, !Task.isCancelled { return Outcome() }
            throw error
        }
    }

    private func download() async throws -> Outcome {
        guard let url = LinkInput.parse(intent.link) else { throw DownloadLinkError.noLink }
        let lock = AppLockServices.controller
        // It couldn't be read if Wrath started before the device was unlocked.
        if lock.storageUnavailable { lock.reload() }
        guard !lock.isEnabled else { return try await open(url, .locked) }
        guard !YouTubeLink.isCollection(url) else { return try await open(url, .playlist) }

        let started = clock.now
        // The link is checked while the menu is open.
        let work = Task { try await check(url) }
        card.onCancel = { work.cancel() }
        defer { work.cancel() }
        var preferred = DownloadChoices(kind: store.kind, quality: store.quality, options: store.options)
        if asks {
            switch try await askWhatToSave(from: url, checking: work) {
            case .video: preferred.kind = .video
            case .audio: preferred.kind = .audio
            case .gallery: preferred.kind = .images
            case .playlist(let playlist): return try await open(playlist, .playlist)
            case .more: return try await open(url, .options)
            }
        } else {
            preferred.kind = intent.format == .audio ? .audio : .video
        }
        showCheck(of: url, for: preferred.kind)
        guard let availability = try await work.value else {
            return try await open(url, .signIn(to: url.siteName ?? "this website"))
        }
        guard availability.playlist == nil else { return try await open(url, .playlist) }
        guard !availability.mediaKinds.isEmpty else {
            throw DownloadLinkError.failed("No compatible formats were found for this link.")
        }

        let choices = try await choose(from: availability, at: url, preferring: preferred)
        let used = clock.now - started - asking
        let item = store.addFromShortcut(url, availability: availability, choices: choices)
        guard item.shortcut == .inBackground else {
            guard card.isShowing else {
                return Outcome(message: "Another download is running, so this one was added to Up Next in Wrath.")
            }
            // iOS leaves the card there if the action ends before it was closed or Wrath was opened.
            _ = try? await ask(
                "Added to Up Next", about: item.job.title, [.openWrath("Another download is still running")])
            return Outcome()
        }
        try await finish(item, by: clock.now + max(.seconds(5), Self.backgroundTime - used))
        // It goes on in Wrath, which is open now. Only a shortcut that asks nothing may need its files.
        if asks, item.shortcut == .inApp { return Outcome() }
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

    /// - Parameter subject: Goes on a second line of the heading.
    private func ask(_ heading: String, about subject: String, _ rows: [ShortcutRow]) async throws -> ShortcutRow {
        let opened = clock.now
        defer { asking += clock.now - opened }
        if #available(iOS 26, *) { return try await card.ask(heading, about: subject, rows, from: intent) }
        ShortcutRow.show(rows)
        return try await intent.$choice.requestDisambiguation(
            among: rows,
            // iOS reads this as Markdown, where an ordinary line break is only a space.
            dialog: "\(heading)\u{2028}\(subject)")
    }

    private func askWhatToSave(
        from url: URL, checking work: Task<CodecAvailability?, any Error>
    ) async throws -> Request {
        let isYouTube = YouTubeLink.videoID(url) != nil
        let playlist = YouTubeLink.playlist(containing: url)
        var rows = [ShortcutRow.video, .audio]
        if playlist != nil { rows.append(.playlist) }
        if !isYouTube { rows.append(.gallery) }
        rows.append(.more)
        // The link's title takes the place of its address once it is known.
        let naming = Task { [card, rows] in
            if let title = try? await work.value?.title { card.rename(title, above: rows) }
        }
        defer { naming.cancel() }
        switch try await ask("What do you want to save?", about: url.shortened, rows).id {
        case ShortcutRow.audio.id: return .audio
        case ShortcutRow.gallery.id: return .gallery
        case ShortcutRow.playlist.id: return playlist.map { .playlist($0) } ?? .more
        case ShortcutRow.more.id: return .more
        default: return .video
        }
    }

    private func showCheck(of url: URL, for kind: MediaKind) {
        let row: ShortcutRow = kind == .video ? .video : kind == .audio ? .audio : .gallery
        card.update(
            ShortcutCard.Content(
                heading: "Checking link", subject: url.shortened,
                rows: [ShortcutRow(id: "check", title: row.title, details: "One moment", icon: row.icon)],
                progress: .unknown))
    }

    private func show(_ snapshot: BackgroundDownloadProgress, of item: JobItem, offersWrath: Bool) {
        let isStarting = snapshot.transferred == nil && item.job.state != .processing
        let details =
            snapshot.transferred == nil
            ? ["One moment"]
            : [
                item.isPaused ? "Paused" : nil, snapshot.fraction?.formatted(.progress), snapshot.rate,
                snapshot.remaining,
            ]
        card.update(
            ShortcutCard.Content(
                heading: "Downloading",
                subject: snapshot.title,
                rows: [
                    ShortcutRow(
                        id: "download",
                        title: snapshot.transferred ?? (isStarting ? "Getting ready" : snapshot.subtitle),
                        details: details.compactMap { $0 }.joined(separator: " · "),
                        icon: item.job.kind == .video ? .video : item.job.kind == .audio ? .audio : .gallery)
                ] + (offersWrath ? [.openWrath("If iOS stops this one, continue there")] : []),
                progress: snapshot.fraction.map { .fraction($0) } ?? .unknown))
    }

    /// The quality or audio format, asked for only when the menu is on and there is something to choose.
    private func choose(
        from availability: CodecAvailability, at url: URL, preferring preferred: DownloadChoices
    ) async throws -> DownloadChoices {
        var preferred = preferred
        if let quality = intent.quality.value, !asks { preferred.quality = quality }
        if let format = intent.audioFormat.value, !asks { preferred.options.audioFormat = format }
        let choices = availability.adjusting(preferred)
        guard asks, choices.kind != .images else { return choices }
        let offered = availability.shortcutChoices(
            for: choices.kind, chosen: availability.shortcutChoice(for: choices))
        guard offered.count > 1 else { return fitForPhotos(choices, from: availability) }
        let rows = offered.map { choice in
            let choices = fitForPhotos(availability.adjusting(choice.applied(to: choices)), from: availability)
            let size = availability.estimatedSize(
                kind: choices.kind, quality: choices.quality, options: choices.options)
            let refused =
                choices.kind == .video && availability.photosRefuses(choices.options, quality: choices.quality)
            return ShortcutRow(choice, notes: [size.map(MediaLabels.bytes), refused ? "Not for Photos" : nil])
        }
        let row = try await ask(
            choices.kind == .audio ? "Choose a format" : "Choose a quality", about: availability.title ?? url.shortened,
            rows)
        guard let choice = ShortcutChoice(id: row.id) else { return choices }
        return fitForPhotos(availability.adjusting(choice.applied(to: choices)), from: availability)
    }

    /// The menu at the end offers Photos, so the file should be one it accepts.
    private func fitForPhotos(_ choices: DownloadChoices, from availability: CodecAvailability) -> DownloadChoices {
        var choices = choices
        choices.options = availability.following(
            .photos, choices.options, kind: choices.kind, quality: choices.quality)
        return choices
    }

    private func photosAccepts(_ item: JobItem) -> Bool {
        let job = item.job
        guard !item.isInPhotos, !PhotoLibrarySaver.isDenied, PhotoLibraryCompatibility.canSave(job) else {
            return false
        }
        guard job.kind == .video, let availability = job.codecAvailability else { return true }
        return !availability.photosRefuses(job.effectiveOptions, quality: job.quality)
    }

    private func askWhatNext(_ item: JobItem) async throws -> Outcome {
        // Done was tapped while it was downloading.
        guard !card.isClosed else { return saved(item) }
        let outcome = Outcome(saved: item)
        var problem: String?
        while true {
            var rows = [ShortcutRow.share, item.job.kind == .images ? .view : .play]
            if problem == nil, photosAccepts(item) {
                rows.insert(.photos(opensWrath: !PhotoLibrarySaver.isAllowed), at: 0)
            }
            // The card has a button for this.
            if #unavailable(iOS 26) { rows.append(.done) }
            let place = item.isInPhotos ? "Saved to Library and Photos" : "Saved to Library"
            // It is saved, so closing the menu is the same as Done.
            guard let row = try? await ask(problem ?? place, about: item.job.title, rows) else { return outcome }
            switch row.id {
            case "photos" where PhotoLibrarySaver.isAllowed:
                do {
                    _ = try await PhotoLibrarySaver.save(item.savedURLs)
                    item.isInPhotos = true
                } catch { problem = "Photos couldn’t add this file" }
            case "photos":
                try await bringForward(.photos) { [store] in await store.saveToPhotos([item]) }
                return outcome
            case ShortcutRow.share.id:
                try await bringForward(.share) { [store] in store.share(item) }
                return outcome
            case ShortcutRow.play.id:
                try await bringForward(.play) { [store] in store.itemToOpen = item.id }
                return outcome
            default: return outcome
            }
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
        var isLimited = true
        do {
            if #available(iOS 27, *), BackgroundTaskSetup.permitsLongShortcuts {
                isLimited = false
                try await intent.withMoreTime {
                    try await self.follow(item)
                } onTimeout: {
                    outOfTime.withLock { $0 = true }
                }
            } else if try await !follow(item, until: deadline) {
                try await bringForward(.moreTime(for: item.job.title)) { [store] in await store.continueInApp(item) }
                if !asks { try await follow(item) }
            }
        } catch {
            guard item.shortcut == .inBackground else { throw error }
            // iOS cancels the action, too: without more time, or when the shortcut is started again.
            let isWanted = outOfTime.withLock { $0 } || card.isClosed || (isLimited && clock.now >= deadline)
            if error is CancellationError, card.cancellation != nil || !isWanted {
                store.cancel(item)
            } else {
                store.stopForShortcut(item)
            }
            throw error
        }
    }

    /// Passes the download's progress on until it is done. Returns false if Wrath has to continue it: `deadline`
    /// came first, or the card was up by then and its row for that was tapped.
    @discardableResult private func follow(
        _ item: JobItem, until deadline: ContinuousClock.Instant? = nil
    ) async throws -> Bool {
        let progress = intent.progress
        var pace = SteadyProgress(now: ProcessInfo.processInfo.systemUptime)
        var drawn = clock.now - .seconds(1)
        while true {
            let snapshot = store.progressSnapshot(item)
            if card.cancellation != nil { throw CancellationError() }
            let isLate = deadline.map { clock.now >= $0 } ?? false
            if clock.now >= drawn + .seconds(1) {
                show(snapshot, of: item, offersWrath: isLate)
                drawn = clock.now
            }
            pace.show(snapshot, on: progress, now: ProcessInfo.processInfo.systemUptime)
            progress.localizedDescription = snapshot.title
            progress.localizedAdditionalDescription = snapshot.subtitle
            guard store.runningID == item.id else { return true }
            if isLate, !card.isShowing || card.tapped?.opensWrath == true { return false }
            try await Task.sleep(for: .milliseconds(400))
        }
    }

    // MARK: - Opening Wrath

    /// Why Wrath has to be open.
    private struct Reason {
        /// What iOS says if it asks before opening Wrath.
        let dialog: String
        /// What the card says, if Wrath isn't open yet.
        var heading = "Continue in Wrath"
        var details = "It takes over from here"

        static let locked = Reason(dialog: "Unlock Wrath to download this link.")
        static let options = Reason(dialog: "Choose the options in Wrath.")
        static let photos = Reason(dialog: "Allow Wrath to add to Photos.")
        static let share = Reason(dialog: "Share it from Wrath.")
        static let play = Reason(dialog: "Open it in Wrath.")
        static let playlist = Reason(
            dialog: "Choose what to download from this playlist in Wrath.", heading: "This is a playlist",
            details: "Choose what to download")
        static func signIn(to site: String) -> Reason {
            Reason(
                dialog: "Sign in to \(site) in Wrath to download this link.", heading: "Sign in to download this",
                details: "Sign in to \(site)")
        }
        static func moreTime(for title: String) -> Reason {
            Reason(dialog: "“\(title)” needs more time. Wrath will finish downloading it.")
        }
    }

    private func open(_ url: URL, _ reason: Reason) async throws -> Outcome {
        let preset = SharePreset(
            kind: intent.format == .video ? .video : intent.format == .audio ? .audio : nil,
            quality: intent.quality.value)
        if card.isShowing, card.tapped?.opensWrath != true {
            _ = try await ask(reason.heading, about: url.shortened, [.openWrath(reason.details)])
        }
        try await bringForward(reason) { _ = LinkHandoff.shared.send(url.absoluteString, preset: preset) }
        return Outcome()
    }

    private func bringForward(_ reason: Reason, then work: @MainActor () async -> Void) async throws {
        // The row that was tapped on the card has opened it already.
        if !card.isShowing {
            #if WRATH_COMPATIBILITY
                try await intent.requestToContinueInForeground("\(reason.dialog)")
            #else
                try await intent.continueInForeground("\(reason.dialog)", alwaysConfirm: false)
            #endif
        }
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
