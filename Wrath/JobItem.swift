import Foundation
import Observation
import WrathCore

/// One download: its saved record plus the live progress shown while it runs.
@Observable @MainActor final class JobItem: Identifiable {
    var job: DownloadJob { didSet { if job.state != oldValue.state { stateChanged() } } }
    /// Tells the store, whose lists go by the state.
    @ObservationIgnored var stateChanged: () -> Void = {}
    var progress: Double = 0
    var receivedBytes: Int64 = 0
    var expectedBytes: Int64 = 0
    /// `expectedBytes` is a guess, because the website doesn't say how large the file is.
    var expectedIsEstimate = false
    var speed: Double = 0
    var eta: Double?
    var progressKnown = false
    var phase: ProcessingPhase = .preparing
    var isPaused = false
    var preparationLabel = "Finding media"
    var backgroundNotice: String?
    /// The library's own copy of the source thumbnail, once saved.
    var localArtwork: URL?
    /// Started on its own from Up Next, rather than when the user added it.
    var startedFromUpNext = false
    @ObservationIgnored var processingAttempt: UUID?
    nonisolated let id: UUID
    /// `progress` limited to 0...1 for progress bars and percentages.
    var clampedProgress: Double { min(1, max(0, progress)) }

    init(_ job: DownloadJob) {
        self.job = job
        id = job.id
        let artwork = AppDirectories.artwork(for: job.id)
        if job.state == .completed, FileManager.default.fileExists(atPath: artwork.path) { localArtwork = artwork }
    }

    /// Clears the last attempt's progress and error, keeping the link's choices.
    func prepareForRetry() {
        job.error = nil
        job.needsSignIn = nil
        job.warning = nil
        progress = 0
        progressKnown = false
        receivedBytes = 0
        expectedBytes = 0
        expectedIsEstimate = false
        speed = 0
        eta = nil
        phase = .preparing
        isPaused = false
        preparationLabel = "Finding media"
        backgroundNotice = nil
        startedFromUpNext = false
    }

    /// Whether it ends within seconds, as far as anyone can tell.
    var isNearlyDone: Bool {
        guard !isPaused else { return false }
        return switch job.state {
        case .downloading: (eta ?? .infinity) < 20 || clampedProgress > 0.9
        case .processing: true
        default: false
        }
    }

    /// The website to sign in to, if the download failed for want of an account.
    var signInSite: Website? { job.needsSignIn == true ? Website(for: job.sourceURL) : nil }

    /// What to call it in questions about it.
    var noun: String { job.kind == .images ? "gallery" : "file" }

    /// The name to start from when renaming it.
    var editableName: String {
        job.savedFile.map { LibraryFiles.editableName(of: $0, title: job.title) } ?? job.title
    }

    /// The saved file, or a gallery's folder. Nil while the folder it was saved in can't be reached.
    var fileURL: URL? {
        SaveFolders.shared.place(job.folder).flatMap { job.savedFile?.url(in: $0) }
    }

    /// Every photo and video in a saved gallery.
    var galleryURLs: [URL] {
        guard let directory = fileURL else { return [] }
        return (job.savedFile?.gallery ?? []).map { directory.appendingPathComponent($0) }
    }

    /// The files to share or save: the media file, or everything in a gallery.
    var savedURLs: [URL] {
        job.kind == .images ? galleryURLs : fileURL.map { [$0] } ?? []
    }

    var libraryArtwork: URL? {
        guard job.kind == .images else { return localArtwork ?? job.thumbnail }
        let files = job.savedFile?.gallery ?? []
        return (files.first { !GalleryFile.isVideo($0) } ?? files.first).flatMap { fileURL?.appendingPathComponent($0) }
    }
}
