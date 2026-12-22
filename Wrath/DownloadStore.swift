import Foundation
import Observation
import UIKit
import WrathCore

@MainActor private final class JobTransferProgress {
    private let item: JobItem
    private var bytes: [Int64]
    private var totals: [Int64]
    private var lastTime = ProcessInfo.processInfo.systemUptime
    private var meter = TransferPresentationMeter()
    init(item: JobItem, tracks: [MediaTrack]) {
        self.item = item
        bytes = Array(repeating: 0, count: tracks.count)
        // Use declared sizes until upstream supplies updated transfer totals.
        totals = tracks.map { max(0, $0.bytes ?? 0) }
    }
    private var upstreamSpeed: Double?
    private var upstreamETA: Double?
    private var lastProgressTime = ProcessInfo.processInfo.systemUptime
    func update(index: Int, bytes: Int64, total: Int64, speed: Double?, eta: Double?) {
        guard item.job.state == .downloading, !item.isPaused else { return }
        guard self.bytes.indices.contains(index) else { return }
        self.bytes[index] = max(self.bytes[index], bytes)
        upstreamSpeed = speed
        upstreamETA = eta
        lastProgressTime = ProcessInfo.processInfo.systemUptime
        if total > 0 { totals[index] = total }
        refresh()
    }
    func refresh() {
        guard item.job.state == .downloading else { return }
        if item.isPaused {
            meter = TransferPresentationMeter()
            lastTime = ProcessInfo.processInfo.systemUptime
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastTime
        guard elapsed >= 0.25 else { return }
        let received = self.bytes.reduce(0, +)
        let expected = totals.reduce(0, +)
        let snapshot = meter.sample(bytes: received, total: totals.allSatisfy({ $0 > 0 }) ? expected : nil, time: now)
        item.receivedBytes = snapshot.received
        item.expectedBytes = snapshot.total ?? 0
        item.progressKnown = snapshot.fraction != nil
        item.progress = snapshot.fraction ?? 0
        let fresh = now - lastProgressTime < 2
        item.speed = fresh ? (upstreamSpeed ?? snapshot.speed) : snapshot.speed
        item.eta = fresh ? (upstreamETA ?? snapshot.eta) : snapshot.eta
        lastTime = now
    }
}

@Observable @MainActor final class DownloadStore {
    var items: [JobItem] = []
    var message: String?
    /// The failed social link, offered for account reconnect only on access errors.
    var failedSocialLink: URL?
    var kind: MediaKind { didSet { UserDefaults.standard.set(kind.rawValue, forKey: PreferenceKey.mediaKind) } }
    var quality: Quality { didSet { UserDefaults.standard.set(quality.rawValue, forKey: PreferenceKey.quality) } }
    var options: DownloadOptions {
        didSet {
            if let data = try? JSONEncoder().encode(options.asDefaults) {
                UserDefaults.standard.set(data, forKey: PreferenceKey.downloadOptions)
            }
        }
    }
    /// The running app's store, for the Live Activity's buttons.
    private(set) static weak var current: DownloadStore?
    var isDownloadOccupied = false
    /// Whether this download can show its progress in Picture in Picture.
    private(set) var hasProgressWindow = false
    /// The download whose work hasn't finished, including one that already failed but is still stopping.
    private(set) var runningID: UUID?
    var libraryBusyIDs: Set<UUID> = []
    var storage: StorageSnapshot?
    var measuringStorage = false
    var clearingCache = false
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
    var canAddDownload: Bool { !clearingCache }

    init() {
        kind = MediaKind(rawValue: UserDefaults.standard.string(forKey: PreferenceKey.mediaKind) ?? "video") ?? .video
        quality =
            Quality(rawValue: UserDefaults.standard.object(forKey: PreferenceKey.quality) as? Int ?? 1080) ?? .fullHD
        var restoredOptions =
            UserDefaults.standard.data(forKey: PreferenceKey.downloadOptions).flatMap {
                try? JSONDecoder().decode(DownloadOptions.self, from: $0)
            } ?? DownloadOptions()
        // Enabled SponsorBlock preferences now always remove segments.
        if restoredOptions.sponsorMode != .off { restoredOptions.sponsorMode = .remove }
        options = restoredOptions.asDefaults
        Self.current = self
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
            if complete { await files.pruneArtwork(keeping: Set(items.map(\.id))) }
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
                if job.filename != nil,
                    AppDirectories.saved(job.filename).map({ fm.fileExists(atPath: $0.path) }) != true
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
    @discardableResult func add(
        _ url: URL, availability: CodecAvailability? = nil, kind: MediaKind? = nil, quality: Quality? = nil,
        options: DownloadOptions? = nil
    ) -> Bool {
        guard canAddDownload else {
            message = "Wrath is clearing its cache. Try adding the link again shortly."
            return false
        }
        failedSocialLink = nil
        var job = DownloadJob(
            url: url, kind: kind ?? self.kind, quality: quality ?? self.quality,
            options: (options ?? self.options).forSource(url))
        if let availability { Self.configure(&job, with: availability) }
        // Adding a failed link again, for example after signing in, replaces its failed entry.
        for old in failed where old.job.sourceURL == job.sourceURL && old.job.kind == job.kind { removeFailed(old) }
        enqueue(JobItem(job))
        return true
    }

    /// Runs a failed download again. Whatever it already downloaded is still in its working folder, so yt-dlp
    /// continues from there.
    func retry(_ item: JobItem) {
        guard item.job.state == .failed, item.id != runningID else { return }
        guard canAddDownload else {
            message = "Wrath is clearing its cache. Try again shortly."
            return
        }
        failedSocialLink = nil
        item.prepareForRetry()
        items.removeAll { $0 === item }
        enqueue(item)
    }

    /// Forgets a failed download and deletes what it had downloaded.
    func removeFailed(_ item: JobItem) {
        guard item.job.state == .failed, item.id != runningID else { return }
        forget(item)
    }

    private func forget(_ item: JobItem) {
        items.removeAll { $0 === item }
        save()
        let folder = AppDirectories.working(for: item.id)
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }

    /// Starts `item`, or adds it to Up Next while another download runs.
    private func enqueue(_ item: JobItem) {
        // Links already waiting go first, so a new one joins the end of Up Next.
        let waits = isDownloadOccupied || !upNext.isEmpty
        item.job.state = waits ? .queued : .resolving
        items.append(item)
        save()
        Haptics.started()
        DownloadNotifier.requestPermissionIfNeeded()
        if waits {
            toast = "Added to Up Next"
            startNextIfReady()
        } else {
            isDownloadOccupied = true
            start(item)
        }
    }

    /// Adjusts a download's choices to what its link offers, as the add-link screen does.
    private static func configure(_ job: inout DownloadJob, with availability: CodecAvailability) {
        let choices = availability.adjusting(
            DownloadChoices(kind: job.kind, quality: job.quality, options: job.effectiveOptions))
        job.kind = choices.kind
        job.quality = choices.quality
        job.options = availability.optionsForDownload(choices.options, kind: choices.kind, quality: choices.quality)
            .forSource(job.sourceURL)
        job.codecAvailability = availability
    }

    /// Whether Up Next can move on. In the background that needs silent audio or Picture in Picture; otherwise
    /// iOS may not allow a new download to finish, and opening Wrath starts it.
    private var canContinueUpNext: Bool {
        !clearingCache && !upNext.isEmpty
            && (UIApplication.shared.applicationState != .background || keepAlive.isActive)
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

    func removeFromUpNext(_ item: JobItem) {
        guard item.job.state == .queued else { return }
        forget(item)
    }
    func toggleDownloadPause(_ item: JobItem) {
        guard item.job.state == .downloading else { return }
        item.isPaused.toggle()
        item.speed = 0
        item.eta = nil
        pauseControl.setPaused(item.isPaused)
        token?.setPaused(item.isPaused)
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
        guard item.job.state == .completed, let original = item.job.filename,
            !libraryBusyIDs.contains(item.id)
        else { return "This file is busy. Try again shortly." }
        libraryBusyIDs.insert(item.id)
        defer { libraryBusyIDs.remove(item.id) }
        do {
            let name = try await files.rename(original, stem: stem, isGallery: item.job.kind == .images)
            item.job.filename = name
            item.job.title = item.job.kind == .images ? name : (name as NSString).deletingPathExtension
            save()
            Task { await refreshStorage() }
            return nil
        } catch { return error.localizedDescription }
    }
    func deleteFiles(_ ids: Set<UUID>) async -> Set<UUID> {
        let candidates = library.filter {
            ids.contains($0.id) && !libraryBusyIDs.contains($0.id) && $0.job.filename != nil
        }
        let busy = Set(candidates.map(\.id))
        libraryBusyIDs.formUnion(busy)
        defer { libraryBusyIDs.subtract(busy) }
        let report = await files.delete(
            candidates.compactMap(\.job.filename),
            galleries: Set(candidates.filter { $0.job.kind == .images }.compactMap(\.job.filename)))
        let removed = Set(candidates.filter { $0.job.filename.map(report.deleted.contains) == true }.map(\.id))
        items.removeAll { removed.contains($0.id) }
        artworkQueue.removeAll { removed.contains($0.id) }
        for id in removed { try? FileManager.default.removeItem(at: AppDirectories.artwork(for: id)) }
        save()
        if !report.failures.isEmpty {
            message =
                "\(removed.count) deleted; \(report.failures.count) could not be deleted.\n"
                + report.failures.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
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
        // A download that finished meanwhile couldn't start the next one.
        startNextIfReady()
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
    func prepareForBackground() { keepAlive.resume() }

    func openProgressWindow() { keepAlive.openWindow() }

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
            item.preparationLabel = item.job.codecAvailability == nil ? "Checking link" : "Finding media"
            save()
            let ticker = startProgressTicker(for: item, background: background)
            defer { ticker.cancel() }
            if item.job.codecAvailability == nil {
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
            Haptics.success()
            if UIApplication.shared.applicationState == .active { toast = "Saved to Library" }
            keepArtwork(for: [item])
        } catch {
            recordFailure(error, for: item)
        }
        await finishRun(item, directory: directory, background: background)
    }

    /// Keeps the download running after you leave Wrath, in the way chosen in Settings. Returns a notice when
    /// that isn't possible.
    private func beginBackgroundWork(
        _ background: DownloadBackgroundSession, for item: JobItem, token: OperationToken
    ) async throws -> String? {
        let mode = BackgroundMode.current
        let awake = keepAlive.start(mode) { [weak self] playing in
            guard let self, let item = activeItem, item.isPaused == playing else { return }
            toggleDownloadPause(item)
        }
        hasProgressWindow = keepAlive.hasWindow
        if awake { return nil }
        let notice = try await background.begin(id: item.id, title: item.job.title) { [weak self, weak item] in
            guard let self, let item else { return }
            self.stopForSystem(item, token: token)
        }
        return notice ?? (mode.staysAwake ? "Silent audio couldn’t start, so iOS may stop this download early." : nil)
    }

    /// Reads what a link added without the add-link screen offers, then adjusts its choices to match.
    private func checkLink(_ item: JobItem, token: OperationToken) async throws {
        let availability = try await MediaEngine.shared.inspect(
            url: item.job.sourceURL, cache: AppDirectories.extractorCache, token: token)
        try Task.checkCancellation()
        guard !availability.mediaKinds.isEmpty else {
            throw EngineFailure(message: "No compatible formats were found for this link.")
        }
        Self.configure(&item.job, with: availability)
        save()
    }

    /// iOS expired the background task, or the user stopped it from the system progress UI.
    private func stopForSystem(_ item: JobItem, token: OperationToken) {
        guard item.job.state.isActive else { return }
        token.cancel()
        runner?.cancel()
        item.job.state = .failed
        item.job.error =
            "Background download stopped by iOS or cancelled from system progress. Retry to continue."
        message = item.job.error
        save()
    }

    private func startProgressTicker(for item: JobItem, background: DownloadBackgroundSession) -> Task<Void, Never> {
        Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { break }
                guard let self else { break }
                activeTransfer?.refresh()
                let glance = glance(at: item)
                background.update(glance.progress)
                keepAlive.show(glance)
                if background.showsSystemProgress { liveActivity.dismiss() } else { liveActivity.update(glance) }
            }
        }
    }

    private func progressSnapshot(_ item: JobItem) -> BackgroundDownloadProgress {
        BackgroundDownloadProgress(
            title: item.job.title, state: item.job.state, fraction: item.progress,
            known: item.progressKnown, phase: item.phase, paused: item.isPaused,
            receivedBytes: item.receivedBytes, expectedBytes: item.expectedBytes, speed: item.speed, eta: item.eta,
            hideDetails: AppLockServices.controller.isEnabled)
    }

    private func glance(at item: JobItem) -> DownloadGlance {
        let progress = progressSnapshot(item)
        artwork.show(progress.hidesDetails ? nil : item.downloadArtwork)
        let source = item.job.author.isEmpty ? item.job.sourceURL.host() : item.job.author
        return DownloadGlance(
            id: item.id, progress: progress, state: item.job.state, paused: item.isPaused,
            source: progress.hidesDetails ? nil : source, picture: artwork.picture, thumbnail: artwork.thumbnail,
            waiting: upNext.count)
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
            item.speed = event.speed ?? 0
            item.preparationLabel = "Image \(event.imageIndex ?? 1) of \(event.imageCount ?? 1)"
        case "progress":
            guard let index = event.index else { return }
            activeTransfer?.update(
                index: index, bytes: event.bytes ?? 0, total: event.total ?? 0, speed: event.speed, eta: event.eta)
        default:
            break
        }
    }

    /// Names that completed records still own, even if the file was moved in Files.
    private var reservedNames: Set<String> { Set(items.compactMap(\.job.filename)) }

    private func saveGallery(_ plan: MediaPlan, for item: JobItem, from directory: URL) async throws {
        guard let galleryFiles = plan.galleryFiles else {
            throw EngineFailure(message: "The gallery returned no files.")
        }
        try await pauseControl.wait()
        item.job.state = .processing
        item.phase = .saving
        item.progressKnown = false
        item.job.warning = plan.warnings?.joined(separator: " · ")
        let name = try LibraryFiles.publishGallery(
            directory.appendingPathComponent("gallery"), files: galleryFiles, to: AppDirectories.documents,
            title: plan.title, reservedNames: reservedNames)
        item.job.filename = name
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
        item.job.filename = try LibraryFiles.publish(
            staged, to: AppDirectories.documents, title: plan.title, reservedNames: reservedNames)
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
        let options = item.job.effectiveOptions
        // Media bytes are already local; FFmpeg only processes local inputs.
        let inputs = plan.tracks.map(\.url)
        let processed = try await ArtworkRecovery.finish(cover: cover) { artwork in
            let captions = try await SubtitleRecovery.finish(subtitle: plan.subtitle) { subtitle in
                let attempt = UUID()
                item.processingAttempt = attempt
                defer { if item.processingAttempt == attempt { item.processingAttempt = nil } }
                return try await MediaEngine.shared.remux(
                    inputs: inputs, output: directory.appendingPathComponent("finished"),
                    audioOnly: item.job.kind == .audio, token: token,
                    cover: artwork, segments: plan.sponsorSegments ?? [], sponsorMode: options.sponsorMode,
                    subtitle: subtitle
                ) { [weak item] phase, progress in
                    Task { @MainActor in
                        guard let item, item.job.state == .processing, !item.isPaused,
                            item.processingAttempt == attempt
                        else { return }
                        let samePhase = item.phase == phase
                        item.phase = phase
                        item.progressKnown = progress != nil
                        item.progress = progress.map { samePhase ? max(item.progress, $0) : $0 } ?? 0
                    }
                }
            }
            if let warning = captions.warning { addWarning(warning, to: item) }
            return captions.url
        }
        if let warning = processed.warning { addWarning(warning, to: item) }
        return processed.url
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
        failedSocialLink = nil
        let reason = error.localizedDescription
        message = reason
        if SocialPlatform.forURL(item.job.sourceURL)?.supportsCookies == true
            && (reason.localizedCaseInsensitiveContains("may require an authenticated session")
                || reason.localizedCaseInsensitiveContains("denied access"))
        {
            failedSocialLink = item.job.sourceURL
        }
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
    /// so without a copy the library would lose its artwork. Failures are retried on the next launch.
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
            _ = try await EmbeddedArtwork.prepare(url: item.job.thumbnail, destination: destination)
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

    private func finishRun(_ item: JobItem, directory: URL, background: DownloadBackgroundSession) async {
        item.isPaused = false
        activeTransfer = nil
        let glance = glance(at: item)
        // The activity stays for the next download, which couldn't start a new one from the background.
        let continuing = canContinueUpNext
        if !continuing {
            liveActivity.end(glance, inForeground: UIApplication.shared.applicationState == .active)
        }
        DownloadNotifier.post(for: item.job, hideDetails: AppLockServices.controller.isEnabled)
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
        guard runner == nil else { return }
        if continuing { liveActivity.end(glance, inForeground: UIApplication.shared.applicationState == .active) }
        keepAlive.stop()
        hasProgressWindow = false
    }
}
