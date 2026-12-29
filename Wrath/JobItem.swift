import Foundation
import Observation
import WrathCore

/// One download: its saved record plus the live progress shown while it runs.
@Observable @MainActor final class JobItem: Identifiable {
    var job: DownloadJob
    var progress: Double = 0
    var receivedBytes: Int64 = 0
    var expectedBytes: Int64 = 0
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
        job.warning = nil
        progress = 0
        progressKnown = false
        receivedBytes = 0
        expectedBytes = 0
        speed = 0
        eta = nil
        phase = .preparing
        isPaused = false
        preparationLabel = "Finding media"
        backgroundNotice = nil
        startedFromUpNext = false
    }

    /// What to call it in questions about it.
    var noun: String { job.kind == .images ? "gallery" : "file" }

    /// The saved file, or a gallery's folder.
    var fileURL: URL? { AppDirectories.saved(job.filename, isDirectory: job.kind == .images) }

    /// Every photo and video in a saved gallery.
    var galleryURLs: [URL] {
        guard job.kind == .images, let directory = fileURL else { return [] }
        return (job.galleryFiles ?? []).compactMap { file in
            file.isValid ? directory.appendingPathComponent(file.filename) : nil
        }
    }

    /// The files to share or save: the media file, or everything in a gallery.
    var savedURLs: [URL] {
        job.kind == .images ? galleryURLs : fileURL.map { [$0] } ?? []
    }

    var libraryArtwork: URL? {
        guard job.kind == .images else { return localArtwork ?? job.thumbnail }
        return galleryURLs.first { !GalleryFile.isVideo($0.lastPathComponent) } ?? galleryURLs.first
    }
}
