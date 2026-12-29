import Foundation

public enum MediaKind: String, Codable, CaseIterable, Sendable { case video, audio, images }

/// The photos and videos in a post or an album.
public struct GalleryInfo: Codable, Equatable, Sendable {
    public let count: Int
    /// How many of `count` are videos.
    public let videos: Int
    /// Videos and other attachments that can't be saved with them.
    public let skippedVideos: Int
    public init(count: Int, videos: Int = 0, skippedVideos: Int = 0) {
        self.count = count
        self.videos = videos
        self.skippedVideos = skippedVideos
    }
    private enum CodingKeys: String, CodingKey { case count, videos, skippedVideos }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        count = try values.decode(Int.self, forKey: .count)
        videos = try values.decodeIfPresent(Int.self, forKey: .videos) ?? 0
        skippedVideos = try values.decodeIfPresent(Int.self, forKey: .skippedVideos) ?? 0
    }
}

public struct GalleryFile: Codable, Equatable, Sendable, Identifiable {
    public let filename: String
    public let bytes: Int64
    public var id: String { filename }
    public init(filename: String, bytes: Int64) {
        self.filename = filename
        self.bytes = bytes
    }
    public var isVideo: Bool { Self.isVideo(filename) }
    public static func isVideo(_ filename: String) -> Bool {
        ["mp4", "m4v", "mov", "webm"].contains((filename as NSString).pathExtension.lowercased())
    }
    public var isValid: Bool {
        filename == (filename as NSString).lastPathComponent && !filename.hasPrefix(".") && bytes > 0
            && (isVideo
                || ["jpg", "jpeg", "png", "webp", "gif", "avif", "heic"].contains(
                    (filename as NSString).pathExtension.lowercased()))
    }
}
public struct Quality: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init?(rawValue: Int) {
        guard (0...65536).contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }
    public static let best = Quality(rawValue: 0)!
    public static let fullHD = Quality(rawValue: 1080)!
    /// The ones to choose from before a video is known, from the highest. `current` is always among them.
    public static func common(including current: Quality = .best) -> [Quality] {
        let heights = Set([2160, 1440, 1080, 720, 480, 360, current.rawValue]).subtracting([0])
        return [.best] + heights.sorted(by: >).compactMap(Quality.init(rawValue:))
    }
    public var label: String { self == .best ? "Best available" : "\(rawValue)p" }
    // Keep the integer encoding used by existing queue/preferences records.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(Int.self)
        guard let quality = Self(rawValue: value) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid video resolution")
        }
        self = quality
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}
public struct MediaTrack: Codable, Sendable {
    public let url: URL
    public let bytes: Int64?
}
public struct SubtitleCue: Codable, Sendable {
    public let start: Double
    public let end: Double
    public let text: String
}
public struct MediaSubtitle: Codable, Sendable {
    public let language: String
    public let name: String
    public let cues: [SubtitleCue]
}
/// A part of a video, in the times of the downloaded file.
public struct MediaChapter: Codable, Sendable {
    public let start: Double
    public let end: Double
    public let title: String
}
public struct MediaPlan: Codable, Sendable {
    public let title: String
    public let author: String
    public let thumbnail: URL?
    public let tracks: [MediaTrack]
    public let sponsorSegments: [SponsorSegment]?
    public let subtitle: MediaSubtitle?
    public let subtitleWarning: String?
    public let warnings: [String]?
    public let galleryFiles: [GalleryFile]?
    public let chapters: [MediaChapter]?
    /// All of the text that a post came with, or empty when `title` is all of it.
    public let postText: String?
}
public enum JobState: String, Codable, Sendable {
    case queued, resolving, downloading, processing, completed, failed, cancelled
    public var isActive: Bool { [.resolving, .downloading, .processing].contains(self) }
}
public struct SavedSubtitleInfo: Codable, Sendable, Equatable {
    public let language: String?
    public let name: String?
}
public struct SavedChapter: Codable, Sendable, Hashable {
    public let start: Double
    public let title: String
}
public struct SavedMediaInfo: Codable, Sendable, Equatable {
    public let duration: Double?
    public let width: Int?
    public let height: Int?
    public let videoCodec: String?
    public let audioCodec: String?
    public let subtitles: [SavedSubtitleInfo]
    /// Nil in records from before Wrath saved chapters.
    public let chapters: [SavedChapter]?
}
public struct DownloadJob: Identifiable, Codable, Sendable {
    public var id = UUID()
    public var sourceURL: URL
    public var kind: MediaKind
    public var quality: Quality
    public var title: String
    public var author = ""
    public var thumbnail: URL?
    public var state: JobState = .queued
    public var bytes: Int64 = 0
    // Unused, but older builds require these keys to read the library, so they stay in the saved record.
    public var progress: Double = 0
    public var totalBytes: Int64 = 0
    public var speed: Double = 0
    public var error: String?
    public var warning: String?
    public var filename: String?
    public var created = Date()
    public var completed: Date?
    public var options: DownloadOptions?
    public var sponsorSegmentsFound: Int?
    public var codecAvailability: CodecAvailability?
    public var savedMediaInfo: SavedMediaInfo?
    public var galleryFiles: [GalleryFile]?
    /// The text of the post, such as an Instagram caption.
    public var postText: String?
    /// The playlist this was added from.
    public var playlist: PlaylistPlace?
    /// The folder outside Wrath that it is saved in, or nil for Wrath's own.
    public var folder: UUID?
    /// Its website's folder in there.
    public var subfolder: String?
    /// The post's text to show under the title, without the first line if that is the title.
    public var caption: String? {
        guard let postText else { return nil }
        let rest = postText.hasPrefix(title + "\n") ? String(postText.dropFirst(title.count)) : postText
        let caption = rest.trimmingCharacters(in: .whitespacesAndNewlines)
        return caption.isEmpty || caption == title ? nil : caption
    }
    /// Whether the title is only the shortened start of `caption`, so that showing both would repeat it.
    public var isTitleInCaption: Bool {
        guard title.hasSuffix("…"), let caption else { return false }
        return caption.hasPrefix(title.dropLast())
    }
    public var effectiveOptions: DownloadOptions { (options ?? DownloadOptions()).forSource(sourceURL) }
    public init(url: URL, kind: MediaKind, quality: Quality, options: DownloadOptions = DownloadOptions()) {
        sourceURL = url
        self.kind = kind
        self.quality = quality
        title = url.host ?? "New download"
        self.options = options
    }
}
extension URL {
    /// The website's name, such as "reddit.com".
    public var siteName: String? { host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } }
}
public enum LinkInput {
    // A constant, valid pattern, compiled once.
    private static let sharedLink = try! NSRegularExpression(
        pattern: #"https?://[^\s<>"']+"#, options: [.caseInsensitive])

    /// Sites whose apps copy a caption together with the link.
    private static let captionSites = [
        "youtube.com", "youtu.be", "youtube-nocookie.com", "instagram.com", "instagr.am", "tiktok.com", "facebook.com",
        "fb.com", "fb.watch", "x.com", "twitter.com", "t.co", "reddit.com", "redd.it", "threads.com", "threads.net",
    ]

    public static func parse(_ text: String) -> URL? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        var candidate = value
        if value.contains(where: { $0.isWhitespace }) {
            // Social apps copy captions + a link (sometimes with trailing punctuation).
            // Don't silently extract arbitrary URLs from an unrelated text message.
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            let matches = sharedLink.matches(in: value, range: range)
            guard matches.count == 1, let match = matches.first,
                let swiftRange = Range(match.range, in: value)
            else { return nil }
            candidate = String(value[swiftRange]).trimmingCharacters(in: trailingPunctuation)
            guard URL(string: candidate)?.host?.lowercased().isHost(in: captionSites) == true else { return nil }
        }
        return webURL(candidate)
    }

    /// Every web link in text shared to Wrath, in order and without repeats. Unlike `parse`, which guards
    /// pasting against stray links in a message, this accepts links to any site: sharing is a deliberate choice.
    public static func links(in text: String, limit: Int = 20) -> [URL] {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.contains(where: \.isWhitespace) { return parse(value).map { [$0] } ?? [] }
        var seen = Set<String>()
        var result: [URL] = []
        for match in sharedLink.matches(in: value, range: NSRange(value.startIndex..<value.endIndex, in: value)) {
            guard result.count < limit, let range = Range(match.range, in: value),
                let url = webURL(String(value[range]).trimmingCharacters(in: trailingPunctuation)),
                seen.insert(url.absoluteString).inserted
            else { continue }
            result.append(url)
        }
        return result
    }

    /// `links` with each page only once. Safari, for example, shares a video as both youtube.com and m.youtube.com.
    public static func withoutRepeats(_ links: [URL]) -> [URL] {
        var places: [String: Int] = [:]
        var result: [URL] = []
        for link in links {
            let page = page(of: link)
            if let place = places[page] {
                // The link that also names the video's playlist can offer all of it.
                if YouTubeLink.playlist(containing: result[place]) == nil, YouTubeLink.playlist(containing: link) != nil
                {
                    result[place] = link
                }
            } else {
                places[page] = result.count
                result.append(link)
            }
        }
        return result
    }

    /// The same for every address of a page: its mobile and desktop versions, and any link to a YouTube video.
    public static func page(of link: URL) -> String {
        if let video = YouTubeLink.videoID(link) { return "youtube:" + video }
        guard var parts = URLComponents(url: link, resolvingAgainstBaseURL: false), let host = parts.host?.lowercased()
        else { return link.absoluteString }
        let version = ["www.", "m.", "mobile."].first { host.hasPrefix($0) } ?? ""
        parts.scheme = nil
        parts.host = String(host.dropFirst(version.count))
        if parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
        return parts.string ?? link.absoluteString
    }

    /// Punctuation that ends a sentence around a link rather than belonging to it.
    private static let trailingPunctuation = CharacterSet(charactersIn: ".,;!)]}”’")

    /// An http(s) link with a host and no embedded credentials, assuming https when the scheme is missing.
    private static func webURL(_ candidate: String) -> URL? {
        let normalized = candidate.contains("://") ? candidate : "https://" + candidate
        guard let url = URL(string: normalized), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
            let host = url.host, !host.isEmpty, url.user == nil, url.password == nil
        else { return nil }
        return url
    }

    public static func filename(title: String, extension ext: String) -> String {
        let stem = cleanName(title, limit: 180)
        let safeExt = ["mp4", "mkv", "m4a", "opus", "ogg", "mp3", "webm", "flac", "wav"].contains(ext) ? ext : "mkv"
        return "\(stem.isEmpty ? "Download" : stem).\(safeExt)"
    }

    /// `text` without characters file systems refuse, in at most `limit` bytes. Empty if nothing usable is left.
    static func cleanName(_ text: String, limit: Int) -> String {
        let invalid = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        return text.unicodeScalars.map { invalid.contains($0) ? "_" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
            .limited(toBytes: limit)
    }
}
