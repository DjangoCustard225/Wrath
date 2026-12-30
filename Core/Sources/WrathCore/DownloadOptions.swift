import Foundation

public enum CodecName {
    /// What people call a codec that a website or FFmpeg names.
    public static func label(_ codec: String) -> String {
        switch codec {
        case "h264": "H.264"
        case "hevc": "HEVC (H.265)"
        case "opus": "Opus"
        case "vorbis": "Vorbis"
        case "ac3": "AC-3"
        case "eac3", "ec-3": "E-AC-3"
        // Such as "pcm_s16le", the samples as they are.
        case _ where codec.hasPrefix("pcm_"): "PCM"
        default: codec.uppercased()
        }
    }
}
public enum VideoCodec: String, Codable, CaseIterable, Sendable {
    case automatic, h264, hevc, av1, vp9
    public var label: String {
        self == .automatic ? "Automatic" : CodecName.label(rawValue)
    }
}
public enum AudioCodec: String, Codable, CaseIterable, Sendable {
    case automatic, aac, opus
    public var label: String { self == .automatic ? "Automatic" : CodecName.label(rawValue) }
}
/// The kind of file an audio download becomes.
public enum AudioFormat: String, Codable, CaseIterable, Sendable {
    /// The website's own audio, untouched.
    case original
    case mp3, flac, wav

    /// Kilobits per second offered for MP3, best first.
    public static let mp3Bitrates = [320, 256, 192, 128]

    public var label: String { self == .original ? "Original" : rawValue.uppercased() }

    /// What to convert audio in `codec`, as FFmpeg names it, to. Nil when its file can be kept as it is.
    public func conversion(from codec: String?) -> AudioFormat? {
        guard self == .original else { return self }
        // An MP3 is copied unchanged. The others go into files that lose nothing either.
        return switch codec {
        case nil, "aac", "alac", "opus": nil
        case "mp3": .mp3
        case let codec? where codec.hasPrefix("pcm"): .wav
        default: .flac
        }
    }

    /// About how many bytes `seconds` of audio take, or nil for the original.
    func estimatedBytes(seconds: Double, bitrate: Int, sampleRate: Int?, channels: Int?) -> ClosedRange<Int64>? {
        let uncompressed = Double(sampleRate ?? 48_000) * Double(min(2, channels ?? 2)) * 2
        let (least, most): (Double, Double)
        switch self {
        case .original: return nil
        case .mp3: (least, most) = (Double(bitrate) * 125, Double(bitrate) * 125)
        // Speech shrinks to about a quarter, and loud music only to three quarters. Which it is shows only afterwards.
        case .flac: (least, most) = (uncompressed * 0.25, uncompressed * 0.75)
        case .wav: (least, most) = (uncompressed, uncompressed)
        }
        guard let low = Int64(exactly: (least * seconds).rounded()),
            let high = Int64(exactly: (most * seconds).rounded()), low >= 0
        else { return nil }
        return low...high
    }
}
public enum SponsorMode: String, Codable, Sendable {
    case off, remove
    /// Only in records from early builds, which could mark segments instead of removing them.
    case chapters
}
public enum SponsorCategory: String, Codable, CaseIterable, Sendable {
    case sponsor, selfpromo, interaction, intro, outro, preview
    case musicOfftopic = "music_offtopic"
    case filler
    public var label: String {
        switch self {
        case .sponsor: "Sponsors"
        case .selfpromo: "Self-promotion"
        case .interaction: "Subscribe & like reminders"
        case .intro: "Intros"
        case .outro: "Outros"
        case .preview: "Previews"
        case .musicOfftopic: "Non-music sections"
        case .filler: "Filler"
        }
    }
}
public struct SponsorSegment: Codable, Sendable {
    public let start: Double
    public let end: Double
}
public struct DownloadOptions: Codable, Hashable, Sendable {
    public var videoCodec: VideoCodec = .automatic
    public var audioCodec: AudioCodec = .automatic
    public var embedThumbnail = false
    public var embedSubtitles = false
    public var subtitleTrack = "automatic"
    public var sponsorMode: SponsorMode = .off
    public var sponsorCategories: Set<SponsorCategory> = [.sponsor]
    /// A specific audio track for this link, by format ID, or nil for the best one.
    public var audioTrack: String?
    /// For audio downloads. Videos keep the website's audio.
    public var audioFormat: AudioFormat = .original
    public var mp3Bitrate = AudioFormat.mp3Bitrates[0]
    public init() {}
    private enum CodingKeys: String, CodingKey {
        case videoCodec, audioCodec, embedThumbnail, embedSubtitles, subtitleTrack, sponsorMode, sponsorCategories,
            audioTrack, audioFormat, mp3Bitrate
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        videoCodec = try values.decodeIfPresent(VideoCodec.self, forKey: .videoCodec) ?? .automatic
        audioCodec = try values.decodeIfPresent(AudioCodec.self, forKey: .audioCodec) ?? .automatic
        embedThumbnail = try values.decodeIfPresent(Bool.self, forKey: .embedThumbnail) ?? false
        embedSubtitles = try values.decodeIfPresent(Bool.self, forKey: .embedSubtitles) ?? false
        subtitleTrack = try values.decodeIfPresent(String.self, forKey: .subtitleTrack) ?? "automatic"
        sponsorMode = try values.decodeIfPresent(SponsorMode.self, forKey: .sponsorMode) ?? .off
        sponsorCategories =
            try values.decodeIfPresent(Set<SponsorCategory>.self, forKey: .sponsorCategories) ?? [.sponsor]
        audioTrack = try values.decodeIfPresent(String.self, forKey: .audioTrack)
        audioFormat = try values.decodeIfPresent(AudioFormat.self, forKey: .audioFormat) ?? .original
        mp3Bitrate = try values.decodeIfPresent(Int.self, forKey: .mp3Bitrate) ?? AudioFormat.mp3Bitrates[0]
    }
    /// Applies only the settings that differ between `old` and `new`, keeping every other saved setting.
    /// Editing a link's adjusted options this way never saves an adjustment the user didn't make.
    public func merging(changesFrom old: DownloadOptions, to new: DownloadOptions) -> DownloadOptions {
        var result = self
        func apply<Value: Equatable>(_ setting: WritableKeyPath<DownloadOptions, Value>) {
            if new[keyPath: setting] != old[keyPath: setting] { result[keyPath: setting] = new[keyPath: setting] }
        }
        apply(\.videoCodec)
        apply(\.audioCodec)
        apply(\.embedThumbnail)
        apply(\.embedSubtitles)
        apply(\.subtitleTrack)
        apply(\.sponsorMode)
        apply(\.sponsorCategories)
        apply(\.audioTrack)
        apply(\.audioFormat)
        apply(\.mp3Bitrate)
        return result
    }

    /// The options worth remembering for the next link. A chosen audio track belongs to one source.
    public var asDefaults: DownloadOptions {
        var result = self
        result.audioTrack = nil
        return result
    }
    public func forSource(_ url: URL) -> DownloadOptions {
        var result = self
        if YouTubeLink.videoID(url) == nil { result.sponsorMode = .off }
        return result
    }
}
public enum YouTubeLink {
    /// Whether this is a playlist or channel, whose videos are chosen in Wrath, rather than one video.
    public static func isCollection(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        guard videoID(url) == nil, host == "youtube.com" || host.hasSuffix(".youtube.com") else { return false }
        let first = url.pathComponents.first { $0 != "/" } ?? ""
        return playlistID(url) != nil || first.hasPrefix("@") || ["channel", "c", "user"].contains(first)
    }

    /// The whole playlist of a video opened from one. Mixes, which YouTube makes up for each viewer, have none.
    public static func playlist(containing url: URL) -> URL? {
        guard videoID(url) != nil, let id = playlistID(url), !id.hasPrefix("RD"), !["WL", "LL"].contains(id)
        else { return nil }
        return URL(string: "https://www.youtube.com/playlist?list=" + id)
    }

    private static func playlistID(_ url: URL) -> String? {
        let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "list" }?.value
        guard let id, !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_".contains($0)) })
        else { return nil }
        return id
    }

    public static func videoID(_ url: URL) -> String? {
        let host = url.host?.lowercased() ?? ""
        let parts = url.pathComponents.filter { $0 != "/" }
        let candidate: String?
        if host == "youtu.be" || host == "www.youtu.be" {
            candidate = parts.first
        } else if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtube-nocookie.com"
            || host == "www.youtube-nocookie.com"
        {
            if ["shorts", "embed", "live"].contains(parts.first ?? ""), parts.count > 1 {
                candidate = parts[1]
            } else if parts == ["watch"] {
                candidate =
                    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" }
                    )?.value
            } else {
                return nil
            }
        } else {
            return nil
        }
        guard let candidate, candidate.utf8.count == 11,
            candidate.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
            })
        else { return nil }
        return candidate
    }
}
