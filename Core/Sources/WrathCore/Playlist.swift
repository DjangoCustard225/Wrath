import Foundation

/// One video of a playlist, as listed before it is opened. Not every site names its videos here.
public struct PlaylistVideo: Codable, Equatable, Sendable, Identifiable {
    /// Its place in the playlist, from 1.
    public let item: Int
    /// Its own link, or nil when only the playlist's link and its place lead to it.
    public let url: URL?
    public let title: String?
    public let author: String?
    public let duration: Double?
    public let thumbnail: URL?
    public var id: Int { item }

    public init(
        item: Int, url: URL?, title: String? = nil, author: String? = nil, duration: Double? = nil,
        thumbnail: URL? = nil
    ) {
        self.item = item
        self.url = url
        self.title = title
        self.author = author
        self.duration = duration
        self.thumbnail = thumbnail
    }

    /// The title, or a readable last part of the link, as in "world on fire" from /band/world-on-fire.
    public var name: String {
        if let title, !title.isEmpty { return title }
        let slug = url?.lastPathComponent.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression)
        if let slug, slug.contains(" "), slug.contains(where: \.isLetter) { return slug }
        return "Video \(item)"
    }
}

public struct PlaylistInfo: Codable, Equatable, Sendable {
    public let videos: [PlaylistVideo]
    /// Private, deleted and live videos, which can't be downloaded.
    public let unavailable: Int
    /// The playlist goes on past the videos listed here.
    public let more: Bool

    public init(videos: [PlaylistVideo], unavailable: Int = 0, more: Bool = false) {
        self.videos = videos
        self.unavailable = unavailable
        self.more = more
    }
}

/// Where a download came from, saved with it.
public struct PlaylistPlace: Codable, Equatable, Hashable, Sendable {
    /// Shared by the videos that were added together.
    public let batch: UUID
    public let title: String
    /// Its number among the videos added together, and how many those are.
    public let number: Int
    public let count: Int
    /// Its place in the playlist, when it has no link of its own.
    public let item: Int?

    public init(batch: UUID, title: String, number: Int, count: Int, item: Int? = nil) {
        self.batch = batch
        self.title = title
        self.number = number
        self.count = count
        self.item = item
    }

    /// "3 of 12 · Playlist name".
    public var label: String { "\(number) of \(count) · \(title)" }
}

extension DownloadJob {
    /// Those of `finished` to share now: all but the videos of a playlist that is still downloading.
    public static func readyToShare(_ finished: [DownloadJob], among jobs: [DownloadJob]) -> [DownloadJob] {
        let unfinished = Set(
            jobs.filter { $0.state == .queued || $0.state.isActive }.compactMap { $0.playlist?.batch })
        return finished.filter { job in job.playlist.map { !unfinished.contains($0.batch) } ?? true }
    }

    /// Downloads for the chosen videos of a playlist, in its order.
    public static func jobs(
        for videos: [PlaylistVideo], of title: String, at link: URL, choices: DownloadChoices
    ) -> [DownloadJob] {
        let batch = UUID()
        return videos.enumerated().map { index, video in
            let url = video.url ?? link
            var job = DownloadJob(
                url: url, kind: choices.kind, quality: choices.quality,
                options: choices.options.asDefaults.forSource(url))
            job.title = video.name
            job.author = video.author ?? ""
            job.thumbnail = video.thumbnail
            job.playlist = PlaylistPlace(
                batch: batch, title: title, number: index + 1, count: videos.count,
                item: video.url == nil ? video.item : nil)
            return job
        }
    }

    /// Whether what the link offers must be read before downloading. YouTube always has video and audio, and the
    /// chosen quality is a limit, so a playlist's videos go straight to downloading with half the requests.
    public var needsCheck: Bool {
        guard codecAvailability == nil else { return false }
        let options = effectiveOptions
        return playlist == nil || YouTubeLink.videoID(sourceURL) == nil || options.videoCodec != .automatic
            || options.audioCodec != .automatic || options.embedSubtitles
    }

    /// What it downloads, at whatever quality. Adding the same again can replace an earlier one that failed.
    public struct Source: Hashable, Sendable {
        let kind: MediaKind
        let item: Int?
        let page: String
    }
    public var source: Source {
        Source(kind: kind, item: playlist?.item, page: LinkInput.page(of: sourceURL))
    }

    /// The file it saves. There is no need for a second download with the same one while the first still waits.
    public struct Output: Hashable, Sendable {
        let source: Source
        let quality: Quality?
        let options: DownloadOptions
    }
    public var output: Output {
        Output(source: source, quality: kind == .video ? quality : nil, options: effectiveOptions)
    }

    /// Those of `jobs` that save something else than `others` and each other.
    public static func withoutRepeats(_ jobs: [DownloadJob], besides others: [DownloadJob]) -> [DownloadJob] {
        var known = Set(others.map(\.output))
        return jobs.filter { known.insert($0.output).inserted }
    }
}
