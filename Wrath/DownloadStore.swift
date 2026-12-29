import Foundation
import Observation
import UIKit
import WrathCore

@Observable @MainActor final class DownloadStore {
    private(set) var items: [JobItem] = []
    var message: String?
    /// The failed link, when signing in to its website may help.
    var failedSignInLink: URL?
    var kind: MediaKind { didSet { UserDefaults.standard.set(kind.rawValue, forKey: PreferenceKey.mediaKind) } }
    var quality: Quality { didSet { UserDefaults.standard.set(quality.rawValue, forKey: PreferenceKey.quality) } }
    var options: DownloadOptions {
        didSet {
            if let data = try? JSONEncoder().encode(options.asDefaults) {
                UserDefaults.standard.set(data, forKey: PreferenceKey.downloadOptions)
            }
        }
    }
    /// Also used by shortcuts and the Live Activity's buttons, which can run without Wrath on screen.
    static let shared = DownloadStore()
    private(set) var isDownloadOccupied = false
    /// A link added without the add-link screen that leads to several videos, to be shown there for choosing.
    var linkWithSeveralVideos: URL?
    /// The download whose work hasn't finished, including one that already failed but is still stopping.
    private(set) var runningID: UUID?
    private(set) var libraryBusyIDs: Set<UUID> = []
    private(set) var storage: StorageSnapshot?
    private(set) var measuringStorage = false
    private(set) var clearingCache = false
    /// A saved download to open in Library, from the shortcut's menu.
    var itemToOpen: UUID?
    /// A short confirmation, such as after saving to Photos.
    var toast: String?
    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private var token: OperationToken?
    @ObservationIgnored private var pauseControl = DownloadPauseControl()
    @ObservationIgnored private var backgroundSession: DownloadBackgroundSession?
    @ObservationIgnored private var activeTransfer: JobTransferProgress?
    @ObservationIgnored private let liveActivity = DownloadLiveActivityController()
    @ObservationIgnored private let keepAlive = BackgroundKeepAlive()
    @ObservationIgnored private let artwork = GlanceArtwork()
    @ObservationIgnored private let shareMenu = FinishedShareMenu()
    /// Finished downloads the share menu hasn't been offered for.
    @ObservationIgnored private var unshared: [JobItem] = []
    @ObservationIgnored private let persistence = DispatchQueue(label: "Wrath.Persistence", qos: .utility)
    private let files = LibraryFiles(documents: AppDirectories.documents, support: AppDirectories.support)
    private let history = LibraryHistory(file: AppDirectories.history)
    /// Off until the saved records are read, so a failed launch never replaces them.
    @ObservationIgnored private var canSaveHistory = false
    @ObservationIgnored private var probingIDs: Set<UUID> = []
    @ObservationIgnored private var storageRefreshPending = false
    @ObservationIgnored private var artworkQueue: [JobItem] = []
    @ObservationIgnored private var artworkTask: Task<Void, Never>?
    var library: [JobItem] { items.filter { $0.job.state == .completed } }
    /// The one download that is resolving, downloading or processing, if any.
    var activeItem: JobItem? { items.first { $0.job.state.isActive } }
    /// Links waiting for the current download, in the order they were added. Downloads run one at a time.
    var upNext: [JobItem] { items.filter { $0.job.state == .queued } }
    /// Downloads that stopped before finishing. Retry continues them from what they already saved.
    var failed: [JobItem] { items.filter { $0.job.state == .failed } }
    /// Whether a new link waits in Up Next instead of starting at once.
    var addsToUpNext: Bool { isDownloadOccupied || !upNext.isEmpty }
    /// The places of a playlist's videos that are already in the library.
    func savedPlaces(in videos: [PlaylistVideo]) -> Set<Int> {
        // YouTube has several links for one video.
        func key(_ url: URL) -> String { YouTubeLink.videoID(url) ?? url.absoluteString }
        let saved = Set(library.map { key($0.job.sourceURL) })
        return Set(videos.filter { $0.url.map { saved.contains(key($0)) } == true }.map(\.item))
    }

    private init() {
        // Photo posts aren't a format to prefer, though earlier builds could save them as one.
        let savedKind = UserDefaults.standard.string(forKey: PreferenceKey.mediaKind).flatMap(MediaKind.init)
        kind = savedKind == .audio ? .audio : .video
        quality =
            Quality(rawValue: UserDefaults.standard.object(forKey: PreferenceKey.quality) as? Int ?? 1080) ?? .fullHD
        var restoredOptions =
            UserDefaults.standard.data(forKey: PreferenceKey.downloadOptions).flatMap {
                try? JSONDecoder().decode(DownloadOptions.self, from: $0)
            } ?? DownloadOptions()
        // Enabled SponsorBlock preferences now always remove segments.
        if restoredOptions.sponsorMode != .off { restoredOptions.sponsorMode = .remove }
        options = restoredOptions.asDefaults
        DownloadLiveActivityController.removeLeftovers()
        let complete: Bool
        do {
            complete = try restoreLibrary()
        } catch {
            message = "Could not restore downloads: \(error.localizedDescription)"
            return
        }
        Task.detached(priority: .utility) { AppDirectories.removeDiscardedWorking() }
        Task {
            // Only after a complete restore, so an unreadable record never discards saved thumbnails.
            if complete {
                SaveFolders.shared.forget(except: Set(items.compactMap(\.job.folder)))
                await files.pruneArtwork(keeping: Set(items.map(\.id)))
            }
            keepArtwork(for: items)
        }
    }

    /// Returns whether every saved record was read.
    private func restoreLibrary() throws -> Bool {
        let fm = FileManager.default
        try fm.createDirectory(at: AppDirectories.support, withIntermediateDirectories: true)
        try fm.createDirectory(at: AppDirectories.documents, withIntermediateDirectories: true)
        let restored = history.restore()
        message = restored.problem
        canSaveHistory = restored.canSave
        if restored.problem == nil {
            // Queued before any save, so the backup is always the file that was just read.
            let history = history
            persistence.async { if FileManager.default.fileExists(atPath: history.file.path) { try? history.backUp() } }
        }
        // Keep saved files that still exist, links waiting in Up Next, and downloads that can be retried.
        items = restored.jobs.compactMap { job in
            var job = job
            switch job.state {
            case .queued, .failed: break
            case .resolving, .downloading, .processing:
                job.state = .failed
                job.error = "Wrath closed before this download finished. Retry to continue."
            case .completed:
                // One in a folder outside Wrath stays, because that folder may just not be reachable now.
                if job.folder == nil, let file = job.savedFile,
                    file.url(in: SavePlace(directory: AppDirectories.documents)).map({ fm.fileExists(atPath: $0.path) })
                        != true
                {
                    return nil
                }
            case .cancelled: return nil
            }
            return JobItem(job)
        }
        if restored.problem != nil || items.count != restored.jobs.count { save() }
        // A retried download waiting in Up Next still has what it saved before.
        try AppDirectories.discardWorking(keeping: Set((failed + upNext).map(\.id)))
        return restored.problem == nil
    }
    /// Downloads `url` with this link's choices, which default to the saved ones, or adds it to Up Next while
    /// another download runs. Without `availability`, the download checks the link first: that is how the share
    /// sheet's Download Now starts at once and keeps going if you leave Wrath.
    func add(
        _ url: URL, availability: CodecAvailability? = nil, kind: MediaKind? = nil, quality: Quality? = nil,
        options: DownloadOptions? = nil
    ) {
        failedSignInLink = nil
        var job = DownloadJob(
            url: url, kind: kind ?? self.kind, quality: quality ?? self.quality,
            options: (options ?? self.options).forSource(url))
        if let availability { Self.configure(&job, with: availability) }
        enqueue([JobItem(job)])
    }

    /// Starts a download for the shortcut, ahead of Up Next, or adds it there while another one runs.
    func addFromShortcut(_ url: URL, availability: CodecAvailability, choices: DownloadChoices) -> JobItem {
        var job = DownloadJob(
            url: url, kind: choices.kind, quality: choices.quality, options: choices.options.forSource(url))
        Self.configure(&job, with: availability)
        // Shown until the download itself finds it.
        if let title = availability.title, !title.isEmpty { job.title = title }
        let item = JobItem(job)
        if !isDownloadOccupied { item.shortcut = .inBackground }
        enqueue([item], ahead: true)
        return item
    }

    /// Call when Wrath is open and the shortcut's own time may run out before its download is done.
    func continueInApp(_ item: JobItem) async {
        guard item.shortcut == .inBackground, item.id == runningID, let backgroundSession, let token else { return }
        item.shortcut = .inApp
        item.backgroundNotice = try? await beginBackgroundWork(backgroundSession, for: item, token: token)
    }

    /// Call when the shortcut ran out of time. Retry continues the download.
    func stopForShortcut(_ item: JobItem) {
        guard item.id == runningID, let token else { return }
        stop(item, token: token, reason: "iOS stopped the shortcut before this download finished. Retry to continue.")
    }

    /// Opens the share menu for a finished download, once Wrath is open.
    func share(_ item: JobItem) { shareMenu.share([item]) }

    /// Adds the chosen videos of a playlist to Up Next, or starts the first when nothing else is running.
    func add(_ videos: [PlaylistVideo], of title: String, at link: URL, choices: DownloadChoices) {
        failedSignInLink = nil
        enqueue(DownloadJob.jobs(for: videos, of: title, at: link, choices: choices).map { JobItem($0) })
    }

    /// Runs a failed download again. Whatever it already downloaded is still in its working folder, so yt-dlp
    /// continues from there.
    func retry(_ item: JobItem) {
        guard item.job.state == .failed, item.id != runningID else { return }
        failedSignInLink = nil
        item.prepareForRetry()
        items.removeAll { $0 === item }
        enqueue([item])
    }

    /// Forgets a failed download and deletes what it had downloaded.
    func removeFailed(_ item: JobItem) {
        guard item.job.state == .failed, item.id != runningID else { return }
        forget([item])
    }

    private func forget(_ removed: [JobItem]) {
        guard !removed.isEmpty else { return }
        let ids = Set(removed.map(\.id))
        items.removeAll { ids.contains($0.id) }
        save()
        shareFinished()
        let folders = ids.map(AppDirectories.working(for:))
        Task.detached(priority: .utility) {
            for folder in folders { try? FileManager.default.removeItem(at: folder) }
        }
    }

    /// Adds downloads to the end of Up Next. The first starts at once when nothing is running or waiting.
    /// - Parameter ahead: Starts it even if others are waiting, as long as nothing is running.
    private func enqueue(_ added: [JobItem], ahead: Bool = false) {
        guard let first = added.first else { return }
        // Adding a failed link again, for example after signing in, replaces its failed entry.
        for old in failed where added.contains(where: { $0.job.isSameDownload(as: old.job) }) { removeFailed(old) }
        let waits = ahead ? isDownloadOccupied : addsToUpNext
        let isOpen = UIApplication.shared.applicationState != .background
        for item in added { item.job.state = .queued }
        if !waits { first.job.state = .resolving }
        items += added
        save()
        if isOpen {
            Haptics.started()
            DownloadNotifier.requestPermissionIfNeeded()
        }
        if waits {
            if isOpen { toast = added.count == 1 ? "Added to Up Next" : "Added \(added.count) to Up Next" }
            startNextIfReady()
        } else {
            isDownloadOccupied = true
            start(first)
        }
    }

    /// Adjusts a download's choices to what its link offers, as the add-link screen does.
    private static func configure(_ job: inout DownloadJob, with availability: CodecAvailability) {
        let choices = availability.adjusting(
            DownloadChoices(kind: job.kind, quality: job.quality, options: job.effectiveOptions))
        job.kind = choices.kind
        job.quality = choices.quality
        let options = availability.following(
            .current, choices.options, kind: choices.kind, quality: choices.quality)
        job.options = availability.optionsForDownload(options, kind: choices.kind, quality: choices.quality)
            .forSource(job.sourceURL)
        job.codecAvailability = availability
    }

    /// Whether Up Next can move on. In the background that needs silent audio or Picture in Picture; otherwise
    /// iOS may not allow a new download to finish, and opening Wrath starts it.
    private var canContinueUpNext: Bool {
        !upNext.isEmpty && (UIApplication.shared.applicationState != .background || keepAlive.isActive)
    }

    /// Starts the first link in Up Next once nothing is running.
    func startNextIfReady() {
        guard !isDownloadOccupied, canContinueUpNext, let next = upNext.first else { return }
        next.job.state = .resolving
        next.startedFromUpNext = true
        isDownloadOccupied = true
        save()
        start(next)
    }

    func removeFromUpNext(_ item: JobItem) { removeFromUpNext([item]) }

    /// Removes links that are still waiting, along with anything a retried one had downloaded.
    func removeFromUpNext(_ waiting: [JobItem]) { forget(waiting.filter { $0.job.state == .queued }) }

    /// The videos waiting from the same playlist as `item`.
    func waitingWith(_ item: JobItem) -> [JobItem] {
        guard let batch = item.job.playlist?.batch else { return [] }
        return upNext.filter { $0.job.playlist?.batch == batch }
    }

    func toggleDownloadPause(_ item: JobItem) {
        guard item.job.state == .downloading else { return }
        item.isPaused.toggle()
        item.speed = 0
        item.eta = nil
        pauseControl.setPaused(item.isPaused)
        token?.setPaused(item.isPaused)
        publishProgress(now: true)
    }
    func cancel(_ item: JobItem) {
        if item.job.state == .queued { return removeFromUpNext(item) }
        guard item.job.state.isActive else { return }
        token?.cancel()
        runner?.cancel()
        backgroundSession?.finish(success: false)
        item.job.state = .cancelled
        item.isPaused = false
        item.speed = 0
        save()
    }
    func rename(_ item: JobItem, stem: String) async -> String? {
        guard item.job.state == .completed, let original = item.job.savedFile,
            !libraryBusyIDs.contains(item.id)
        else { return "This file is busy. Try again shortly." }
        guard let place = SaveFolders.shared.place(item.job.folder) else { return unreachable(item) }
        libraryBusyIDs.insert(item.id)
        defer { libraryBusyIDs.remove(item.id) }
        do {
            let name = try await files.rename(original, stem: stem, in: place)
            item.job.filename = name
            item.job.title = item.job.kind == .images ? name : (name as NSString).deletingPathExtension
            save()
            Task { await refreshStorage() }
            return nil
        } catch { return error.localizedDescription }
    }
    private func unreachable(_ item: JobItem) -> String {
        "“\(SaveFolders.shared.name(of: item.job.folder))”, the folder it was saved in, can’t be reached right now."
    }
    /// Why a saved download can't be opened, or nil if its file is there.
    func problemOpening(_ item: JobItem) -> String? {
        guard let url = item.fileURL else { return unreachable(item) }
        if FileManager.default.fileExists(atPath: url.path) { return nil }
        return "This \(item.noun) is no longer where Wrath saved it. It may have been moved or deleted in Files."
    }
    func deleteFiles(_ ids: Set<UUID>) async -> Set<UUID> {
        let candidates = library.filter {
            ids.contains($0.id) && !libraryBusyIDs.contains($0.id) && $0.job.filename != nil
        }
        let busy = Set(candidates.map(\.id))
        libraryBusyIDs.formUnion(busy)
        defer { libraryBusyIDs.subtract(busy) }
        var removed = Set<UUID>()
        var problems: [String] = []
        for item in candidates {
            guard let file = item.job.savedFile else { continue }
            guard let place = SaveFolders.shared.place(item.job.folder) else {
                // Otherwise it would stay in Library for good once its drive or folder is gone.
                removed.insert(item.id)
                problems.append("“\(file.name)” is no longer in Library. \(unreachable(item))")
                continue
            }
            do {
                try await files.delete(file, in: place)
                removed.insert(item.id)
            } catch {
                problems.append("“\(file.name)” could not be deleted. \(error.localizedDescription)")
            }
        }
        items.removeAll { removed.contains($0.id) }
        artworkQueue.removeAll { removed.contains($0.id) }
        for id in removed { try? FileManager.default.removeItem(at: AppDirectories.artwork(for: id)) }
        save()
        if !problems.isEmpty {
            let more = problems.count > 3 ? ["And \(problems.count - 3) more."] : []
            message = (problems.prefix(3) + more).joined(separator: "\n\n")
        }
        Task { await refreshStorage() }
        return removed
    }
    func refreshStorage() async {
        guard !measuringStorage else {
            storageRefreshPending = true
            return
        }
        measuringStorage = true
        defer { measuringStorage = false }
        repeat {
            storageRefreshPending = false
            let thumbnailBytes = await ThumbnailCache.shared.diskBytes
            storage = await files.storage(thumbnailBytes: thumbnailBytes)
        } while storageRefreshPending
    }
    func clearCaches() async {
        guard !clearingCache else { return }
        clearingCache = true
        await ThumbnailCache.shared.clear()
        do { try await MediaEngine.shared.clearExtractorCache(in: AppDirectories.support) } catch {
            message = "Could not clear the extractor cache: \(error.localizedDescription)"
        }
        await refreshStorage()
        clearingCache = false
    }
    func loadFileDetails(_ item: JobItem) async {
        guard item.job.kind != .images, item.job.state == .completed, item.job.savedMediaInfo == nil,
            let file = item.fileURL, !probingIDs.contains(item.id)
        else { return }
        probingIDs.insert(item.id)
        defer { probingIDs.remove(item.id) }
        if let info = await MediaEngine.shared.probe(file), item.job.filename == file.lastPathComponent,
            item.job.state == .completed, items.contains(where: { $0.id == item.id })
        {
            item.job.savedMediaInfo = info
            save()
        }
    }
    func saveToPhotos(_ items: [JobItem]) async {
        await saveToPhotos(urls: items.flatMap(\.savedURLs))
    }

    func saveToPhotos(urls: [URL]) async {
        do {
            let count = try await PhotoLibrarySaver.save(urls)
            toast = count == 1 ? "Saved to Photos" : "Saved \(count) items to Photos"
            Haptics.success()
        } catch {
            message = error.localizedDescription
            Haptics.failure()
        }
    }

    /// Opens a saved video or audio file. Returns false when iOS can't play it.
    func play(_ item: JobItem, staysInApp: Bool) async -> Bool {
        await MediaPlayer.shared.play(item, staysInApp: staysInApp) { [keepAlive] in keepAlive.playerClosed() }
    }

    /// Call when a video in a gallery stops, as `play` does for the library's videos.
    func playbackEnded() { keepAlive.playerClosed() }

    private func save() {
        guard canSaveHistory else { return }
        let snapshot = items.map(\.job)
        let history = history
        persistence.async { [weak self] in
            do { try history.save(snapshot) } catch {
                Task { @MainActor in self?.message = "Could not save download history: \(error.localizedDescription)" }
            }
        }
    }
    private func start(_ item: JobItem) {
        guard runner == nil else { return }
        let token = OperationToken()
        pauseControl = DownloadPauseControl()
        self.token = token
        runningID = item.id
        runner = Task { await run(item, token: token) }
    }
    /// Call when Wrath leaves the foreground.
    func prepareForBackground() {
        keepAlive.resume()
        publishProgress(now: true)
    }

    /// The running download if a Live Activity button may control it, which App Lock prevents.
    func controllableItem(id: String) -> JobItem? {
        guard !AppLockServices.controller.isEnabled, let item = activeItem, item.id.uuidString == id else { return nil }
        return item
    }

    func redactSystemProgress() { backgroundSession?.redactMediaDetails() }

    // MARK: - Running a download

    private func run(_ item: JobItem, token: OperationToken) async {
        let background = DownloadBackgroundSession()
        backgroundSession = background
        let directory = AppDirectories.working(for: item.id)
        do {
            let notice = try await beginBackgroundWork(background, for: item, token: token)
            try Task.checkCancellation()
            item.backgroundNotice = notice
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            item.job.state = .resolving
            item.preparationLabel = item.job.needsCheck ? "Checking link" : "Finding media"
            save()
            let ticker = startProgressTicker(for: item)
            defer { ticker.cancel() }
            if item.job.needsCheck {
                try await checkLink(item, token: token)
                item.preparationLabel = "Finding media"
            }
            let plan = try await MediaEngine.shared.download(
                job: item.job, cache: AppDirectories.extractorCache, directory: directory, token: token
            ) { [weak self, weak item] event in
                guard let self, let item, item.job.state.isActive, !token.isCancelled else { return }
                self.apply(event, to: item)
            }
            try Task.checkCancellation()
            if item.job.kind == .images {
                try await saveGallery(plan, for: item, from: directory)
            } else {
                try await saveMedia(plan, for: item, in: directory, token: token)
            }
            item.job.completed = Date()
            item.job.state = .completed
            // Before anything else, in case iOS stops Wrath meanwhile.
            save()
            Haptics.success()
            keepArtwork(for: [item])
            await followUp(item)
        } catch {
            recordFailure(error, for: item)
        }
        await finishRun(item, directory: directory, background: background)
    }

    /// Adds a finished download to Photos or offers to share it, as chosen in Settings.
    private func followUp(_ item: JobItem) async {
        var places = "Library"
        switch AfterDownload.current {
        case .off: break
        // The shortcut hands the files to whatever comes next in it.
        case .shareMenu: if item.shortcut == nil { unshared.append(item) }
        case .photos where PhotoLibraryCompatibility.canSave(item.job):
            do {
                _ = try await PhotoLibrarySaver.save(item.savedURLs)
                item.isInPhotos = true
                places = "Library and Photos"
            } catch {
                // Once is enough for a playlist.
                if message == nil {
                    message =
                        "“\(item.job.title)” is in Library, but not in Photos. \(error.localizedDescription)"
                }
            }
        case .photos: break
        }
        if UIApplication.shared.applicationState == .active { toast = "Saved to \(places)" }
    }

    /// Opens the share menu for finished downloads. A playlist's wait for its last one.
    private func shareFinished() {
        let ready = Set(DownloadJob.readyToShare(unshared.map(\.job), among: items.map(\.job)).map(\.id))
        guard !ready.isEmpty else { return }
        shareMenu.share(unshared.filter { ready.contains($0.id) })
        unshared.removeAll { ready.contains($0.id) }
    }

    /// Call when Wrath comes to the front.
    func becameActive() {
        // Up Next waits while Wrath is in the background, and after a relaunch.
        startNextIfReady()
        shareMenu.openWhenFree()
        // A drive may have been connected meanwhile.
        SaveFolders.shared.locate()
    }

    /// Keeps the download running after you leave Wrath, in the way chosen in Settings. Returns a notice when
    /// that isn't possible.
    private func beginBackgroundWork(
        _ background: DownloadBackgroundSession, for item: JobItem, token: OperationToken
    ) async throws -> String? {
        // The shortcut has time of its own.
        if item.shortcut == .inBackground { return nil }
        let mode = BackgroundMode.current
        let awake = keepAlive.start(mode) { [weak self] playing in
            guard let self, let item = activeItem, item.isPaused == playing else { return }
            toggleDownloadPause(item)
        }
        if awake { return nil }
        let notice = try await background.begin(id: item.id) { [weak self, weak item] in
            guard let self, let item else { return }
            self.stopForSystem(item, token: token)
        }
        return notice ?? (mode.staysAwake ? "Silent audio couldn’t start, so iOS may stop this download early." : nil)
    }

    /// Reads what a link added without the add-link screen offers, then adjusts its choices to match.
    private func checkLink(_ item: JobItem, token: OperationToken) async throws {
        let availability = try await MediaEngine.shared.inspect(
            url: item.job.sourceURL, item: item.job.playlist?.item, cache: AppDirectories.extractorCache,
            token: token)
        try Task.checkCancellation()
        if availability.playlist != nil {
            linkWithSeveralVideos = item.job.sourceURL
            cancel(item)
            throw CancellationError()
        }
        guard !availability.mediaKinds.isEmpty else {
            throw EngineFailure(message: "No compatible formats were found for this link.")
        }
        Self.configure(&item.job, with: availability)
        save()
    }

    /// iOS expired the background task, or the user stopped it from the system progress UI.
    private func stopForSystem(_ item: JobItem, token: OperationToken) {
        stop(
            item, token: token,
            reason: "Background download stopped by iOS or cancelled from system progress. Retry to continue.")
        message = item.job.error
    }

    private func stop(_ item: JobItem, token: OperationToken, reason: String) {
        guard item.job.state.isActive else { return }
        token.cancel()
        runner?.cancel()
        item.job.state = .failed
        item.job.error = reason
        save()
    }

    /// Passes progress on, and lets the speed drop when a download stalls. The numbers on Wrath's own screen come
    /// straight from the download, so this ticks slowly, and slower still when nobody is looking.
    private func startProgressTicker(for item: JobItem) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                let watched = !item.isPaused && UIApplication.shared.applicationState == .active
                let interval = Duration.milliseconds(watched ? 500 : 1_000)
                do { try await Task.sleep(for: interval, tolerance: interval / 5) } catch { break }
                guard let self else { break }
                activeTransfer?.refresh()
                publishProgress()
            }
        }
    }

    /// Shows the running download outside Wrath: in iOS's own progress or the Live Activity, and in Picture in
    /// Picture.
    /// - Parameter now: Rather than when each is next due, such as after a pause or when Wrath is left.
    private func publishProgress(now: Bool = false) {
        guard let backgroundSession, let item = activeItem, item.shortcut != .inBackground else { return }
        let glance = glance(at: item)
        backgroundSession.update(glance.progress)
        keepAlive.show(glance, now: now)
        if backgroundSession.showsSystemProgress {
            liveActivity.dismiss()
        } else {
            liveActivity.update(glance, now: now)
        }
    }

    func progressSnapshot(_ item: JobItem) -> BackgroundDownloadProgress {
        BackgroundDownloadProgress(
            title: item.job.title, state: item.job.state, fraction: item.progress,
            known: item.progressKnown, phase: item.phase, paused: item.isPaused,
            receivedBytes: item.receivedBytes, expectedBytes: item.expectedBytes, speed: item.speed, eta: item.eta,
            hideDetails: AppLockServices.controller.isEnabled)
    }

    private func glance(at item: JobItem) -> DownloadGlance {
        let progress = progressSnapshot(item)
        artwork.show(progress.hidesDetails ? nil : item.downloadArtwork)
        return DownloadGlance(
            id: item.id, progress: progress, state: item.job.state, paused: item.isPaused,
            source: progress.hidesDetails ? nil : item.downloadSource, picture: artwork.picture,
            thumbnail: artwork.thumbnail, waiting: upNext.count)
    }

    private func apply(_ event: DownloadEvent, to item: JobItem) {
        switch event.type {
        case "resolved":
            guard let plan = event.plan else { return }
            item.job.title = plan.title
            item.job.author = plan.author
            item.job.thumbnail = plan.thumbnail
            item.job.state = .downloading
            if item.job.kind != .images { activeTransfer = JobTransferProgress(item: item, tracks: plan.tracks) }
        case "galleryProgress":
            item.receivedBytes = event.bytes ?? item.receivedBytes
            item.progress = min(1, max(0, event.fraction ?? 0))
            item.progressKnown = true
            item.speed = item.isPaused ? 0 : event.speed ?? 0
            item.preparationLabel =
                "\(event.isVideo == true ? "Video" : "Photo") \(event.fileIndex ?? 1) of \(event.fileCount ?? 1)"
        case "progress":
            guard let index = event.index else { return }
            activeTransfer?.update(
                index: index, bytes: event.bytes ?? 0, total: event.total ?? 0, speed: event.speed, eta: event.eta)
        default:
            break
        }
    }

    /// Moves a finished download into the folder chosen in Settings, or into Wrath's own if that can't be used.
    private func publish(_ staged: URL, of plan: MediaPlan, for item: JobItem) async throws {
        let folders = SaveFolders.shared
        if let chosen = folders.chosen {
            var reason: String?
            if let place = await folders.placeForSaving(in: chosen.id) {
                do {
                    return try await publish(staged, of: plan, for: item, folder: chosen.id, in: place)
                } catch {
                    try Task.checkCancellation()
                    reason = error.localizedDescription
                }
            }
            addWarning(DownloadWarnings.savedInWrath(insteadOf: chosen.name, reason: reason), to: item)
        }
        guard let own = folders.place(nil) else { return }
        try await publish(staged, of: plan, for: item, folder: nil, in: own)
    }

    private func publish(
        _ staged: URL, of plan: MediaPlan, for item: JobItem, folder: UUID?, in place: SavePlace
    ) async throws {
        // Records keep their names, even if the file was moved in Files.
        let saved = items.filter { $0.job.folder == folder }.compactMap(\.job.savedFile)
        let file = try await files.publish(
            staged, gallery: item.job.kind == .images ? plan.galleryFiles : nil, title: plan.title,
            website: SaveFolders.shared.sortsByWebsite ? item.job.websiteFolder : nil, in: place, saved: saved)
        // Cancelled at the last moment. From here on, nothing waits until the download is complete.
        guard !Task.isCancelled, item.job.state.isActive else {
            await files.discard(file, in: place)
            throw CancellationError()
        }
        item.job.folder = folder
        item.job.subfolder = file.subfolder
        item.job.filename = file.name
    }

    private func saveGallery(_ plan: MediaPlan, for item: JobItem, from directory: URL) async throws {
        guard let galleryFiles = plan.galleryFiles else {
            throw EngineFailure(message: "The gallery returned no files.")
        }
        try await pauseControl.wait()
        item.job.state = .processing
        item.phase = .saving
        item.progressKnown = false
        item.job.warning = plan.warnings?.joined(separator: " · ")
        try await publish(directory.appendingPathComponent("gallery"), of: plan, for: item)
        item.job.galleryFiles = galleryFiles
        item.job.bytes = galleryFiles.reduce(0) { $0 + $1.bytes }
    }

    private func saveMedia(_ plan: MediaPlan, for item: JobItem, in directory: URL, token: OperationToken)
        async throws
    {
        item.job.sponsorSegmentsFound = plan.sponsorSegments?.count ?? 0
        item.job.warning = plan.subtitleWarning
        for warning in plan.warnings ?? [] { addWarning(warning, to: item) }
        try await pauseControl.wait()
        item.job.state = .processing
        item.progress = 0
        item.progressKnown = false
        item.phase = .preparing
        item.speed = 0
        item.eta = nil
        save()
        let cover = try await prepareCover(for: plan, item: item, in: directory)
        let staged = try await process(plan, for: item, cover: cover, in: directory, token: token)
        try await pauseControl.wait()
        item.phase = .saving
        item.progressKnown = false
        item.job.savedMediaInfo = await MediaEngine.shared.probe(staged, token: token)
        try Task.checkCancellation()
        let size = try staged.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw EngineFailure(message: "The processed file is empty.") }
        try await publish(staged, of: plan, for: item)
        item.job.bytes = Int64(size)
        if let cover { copyArtwork(cover, to: item) }
    }

    /// Downloads the thumbnail to embed. A failed download only adds a warning; cancellation propagates.
    private func prepareCover(for plan: MediaPlan, item: JobItem, in directory: URL) async throws -> URL? {
        guard item.job.effectiveOptions.embedThumbnail else { return nil }
        item.preparationLabel = "Preparing thumbnail"
        do {
            return try await EmbeddedArtwork.prepare(
                url: plan.thumbnail, destination: directory.appendingPathComponent("cover.jpg"))
        } catch {
            try Task.checkCancellation()
            if error is CancellationError { throw error }
            addWarning(ArtworkRecovery.warning, to: item)
            return nil
        }
    }

    /// Remuxes the downloaded tracks, retrying without artwork or subtitles if either one fails.
    private func process(
        _ plan: MediaPlan, for item: JobItem, cover: URL?, in directory: URL, token: OperationToken
    ) async throws -> URL {
        // Media bytes are already local; FFmpeg only processes local inputs.
        let inputs = plan.tracks.map(\.url)
        let conversion = await conversion(of: inputs, for: item, token: token)
        defer { item.processingAttempt = nil }
        let processed = try await ArtworkRecovery.finish(cover: cover) { artwork in
            if let conversion {
                return try await MediaEngine.shared.convert(
                    inputs[0], output: directory.appendingPathComponent("finished"), to: conversion,
                    bitrate: item.job.effectiveOptions.mp3Bitrate, title: plan.title, artist: plan.author,
                    cover: artwork, segments: plan.sponsorSegments ?? [], token: token,
                    progress: beginProcessing(item))
            }
            let captions = try await SubtitleRecovery.finish(subtitle: plan.subtitle) { subtitle in
                try await MediaEngine.shared.remux(
                    inputs: inputs, output: directory.appendingPathComponent("finished"),
                    audioOnly: item.job.kind == .audio, title: plan.title, artist: plan.author, token: token,
                    cover: artwork, segments: plan.sponsorSegments ?? [], subtitle: subtitle,
                    progress: beginProcessing(item))
            }
            if let warning = captions.warning { addWarning(warning, to: item) }
            return captions.url
        }
        if let warning = processed.warning { addWarning(warning, to: item) }
        return processed.url
    }

    /// The file to convert a finished audio download to, or nil to keep the website's audio.
    private func conversion(of inputs: [URL], for item: JobItem, token: OperationToken) async -> AudioFormat? {
        guard item.job.kind == .audio, let input = inputs.first else { return nil }
        let codec = await MediaEngine.shared.probe(input, token: token)?.audioCodec
        return item.job.effectiveOptions.audioFormat.conversion(from: codec)
    }

    /// Returns what shows how far an attempt at processing is, ignoring anything that still arrives from an earlier one.
    private func beginProcessing(_ item: JobItem) -> @Sendable (ProcessingPhase, Double?) -> Void {
        let attempt = UUID()
        item.processingAttempt = attempt
        return { [weak item] phase, progress in
            Task { @MainActor in
                guard let item, item.job.state == .processing, !item.isPaused, item.processingAttempt == attempt
                else { return }
                let samePhase = item.phase == phase
                item.phase = phase
                item.progressKnown = progress != nil
                item.progress = progress.map { samePhase ? max(item.progress, $0) : $0 } ?? 0
            }
        }
    }

    private func addWarning(_ warning: String, to item: JobItem) {
        item.job.warning = DownloadWarnings.appending(warning, to: item.job.warning)
    }

    private func recordFailure(_ error: Error, for item: JobItem) {
        guard item.job.state.isActive else { return }
        let cancelled = Task.isCancelled
        // The tracks downloaded but couldn't be processed, so retrying needs fresh ones.
        if item.job.state == .processing {
            try? FileManager.default.removeItem(at: AppDirectories.working(for: item.id))
        }
        item.job.state = cancelled ? .cancelled : .failed
        item.job.error = cancelled ? nil : error.localizedDescription
        item.speed = 0
        guard !cancelled else { return }
        Haptics.failure()
        // The rest of a playlist goes on. This one waits under Failed, without an alert for each.
        guard item.job.playlist == nil, item.shortcut != .inBackground else { return }
        failedSignInLink = nil
        message = error.localizedDescription
        if (error as? EngineFailure)?.needsSignIn == true, Website(for: item.job.sourceURL) != nil {
            failedSignInLink = item.job.sourceURL
        }
    }

    private func finishRun(_ item: JobItem, directory: URL, background: DownloadBackgroundSession) async {
        item.isPaused = false
        activeTransfer = nil
        let glance = glance(at: item)
        // The activity stays for the next download, which couldn't start a new one from the background.
        let continuing = canContinueUpNext
        if !continuing {
            liveActivity.end(glance, inForeground: UIApplication.shared.applicationState == .active)
        }
        // A playlist gets one notification, after its last video.
        if item.shortcut != .inBackground, item.job.playlist == nil || waitingWith(item).isEmpty {
            let batch = item.job.playlist?.batch
            let failures = batch == nil ? 0 : failed.count { $0.job.playlist?.batch == batch }
            DownloadNotifier.post(
                for: item.job, failures: failures, hideDetails: AppLockServices.controller.isEnabled)
        }
        // A failed download keeps its files and its place on the Downloads screen for Retry.
        if item.job.state != .failed { try? FileManager.default.removeItem(at: directory) }
        if item.job.state == .cancelled { items.removeAll { $0.id == item.id } }
        save()
        // Finishing the system task may suspend the app immediately. Wait for
        // the history write so a background completion survives the next launch.
        await withCheckedContinuation { continuation in
            persistence.async { continuation.resume() }
        }
        self.token = nil
        runner = nil
        runningID = nil
        isDownloadOccupied = false
        backgroundSession = nil
        background.finish(success: item.job.state == .completed)
        startNextIfReady()
        shareFinished()
        guard runner == nil else { return }
        if continuing { liveActivity.end(glance, inForeground: UIApplication.shared.applicationState == .active) }
        keepAlive.stop()
    }

    // MARK: - Library artwork

    /// Keeps the embedded cover as the library thumbnail, so it never needs downloading again.
    private func copyArtwork(_ image: URL, to item: JobItem) {
        let destination = AppDirectories.artwork(for: item.id)
        let manager = FileManager.default
        do {
            try manager.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? manager.removeItem(at: destination)
            try manager.copyItem(at: image, to: destination)
            item.localArtwork = destination
        } catch {
            try? manager.removeItem(at: destination)
        }
    }

    /// Saves local copies of library thumbnails one at a time. Social sites' image links expire,
    /// so without a copy the library would lose its artwork. Connection failures are retried on the next launch.
    private func keepArtwork(for candidates: [JobItem]) {
        let missing = candidates.filter { item in
            item.job.state == .completed && item.job.kind != .images && item.localArtwork == nil
                && item.job.thumbnail != nil && !artworkQueue.contains { $0 === item }
        }
        artworkQueue += missing
        guard artworkTask == nil else { return }
        artworkTask = Task {
            while !artworkQueue.isEmpty {
                await downloadArtwork(for: artworkQueue.removeFirst())
            }
            artworkTask = nil
        }
    }

    private func downloadArtwork(for item: JobItem) async {
        guard item.localArtwork == nil, items.contains(where: { $0 === item }) else { return }
        let destination = AppDirectories.artwork(for: item.id)
        do {
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            do {
                _ = try await EmbeddedArtwork.prepare(url: item.job.thumbnail, destination: destination)
            } catch is EmbeddedArtwork.Gone {
                // Asking again at every launch would never find it. A video still has its own frames.
                item.job.thumbnail = nil
                save()
                guard item.job.kind == .video, let video = item.fileURL else { return }
                _ = try await EmbeddedArtwork.frame(of: video, destination: destination)
            }
            // The download may have been deleted while its thumbnail loaded.
            if items.contains(where: { $0 === item }) {
                item.localArtwork = destination
            } else {
                try? FileManager.default.removeItem(at: destination)
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
        }
    }
}
