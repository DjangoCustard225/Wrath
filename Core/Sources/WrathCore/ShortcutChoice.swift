import Foundation

/// One way to save a link that the shortcut offers: a video in some quality, or audio in some format.
public enum ShortcutChoice: Hashable, Identifiable, Sendable {
    case video(Quality)
    case audio(AudioFormat)

    /// Such as "video-1080" or "audio-mp3".
    public var id: String {
        switch self {
        case .video(let quality): "video-\(quality.rawValue)"
        case .audio(let format): "audio-\(format.rawValue)"
        }
    }

    public init?(id: String) {
        let parts = id.split(separator: "-", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "video":
            guard let quality = Int(parts[1]).flatMap(Quality.init(rawValue:)) else { return nil }
            self = .video(quality)
        case "audio":
            guard let format = AudioFormat(rawValue: parts[1]) else { return nil }
            self = .audio(format)
        default: return nil
        }
    }

    public var kind: MediaKind {
        switch self {
        case .video: .video
        case .audio: .audio
        }
    }

    public var label: String {
        switch self {
        case .video(let quality): quality == .best ? "Best" : quality.label
        case .audio(let format): format.label
        }
    }

    /// What it means, such as "Full HD" or "Lossless".
    public var details: String? {
        switch self {
        case .video(let quality):
            [4320: "8K", 2160: "4K", 1440: "Quad HD", 1080: "Full HD", 720: "HD"][quality.rawValue]
        case .audio(.original): "As the website has it"
        case .audio(.mp3): "Plays everywhere"
        case .audio(.flac): "Lossless"
        case .audio(.wav): "Uncompressed"
        }
    }

    /// `preferred` with this choice in place of its own.
    public func applied(to preferred: DownloadChoices) -> DownloadChoices {
        var result = preferred
        result.kind = kind
        switch self {
        case .video(let quality): result.quality = quality
        case .audio(let format): result.options.audioFormat = format
        }
        return result
    }
}

extension CodecAvailability {
    /// The one to show as chosen. "Best" is the link's highest quality, when that is known.
    public func shortcutChoice(for choices: DownloadChoices) -> ShortcutChoice {
        guard choices.kind != .audio else { return .audio(choices.options.audioFormat) }
        guard choices.quality == .best else { return .video(choices.quality) }
        return .video(qualities.first { $0 != .best } ?? .best)
    }

    /// What to offer for `kind`, best first: as many as fit, and always `chosen`.
    public func shortcutChoices(for kind: MediaKind, chosen: ShortcutChoice, limit: Int = 6) -> [ShortcutChoice] {
        guard mediaKinds.contains(kind) else { return [] }
        guard kind == .video else { return AudioFormat.allCases.map { .audio($0) } }
        let named = qualities.filter { $0 != .best }
        let all = (named.isEmpty ? qualities : named).map { ShortcutChoice.video($0) }
        guard all.count > limit else { return all }
        let standard: Set<Int> = [2160, 1440, 1080, 720, 480, 360]
        var kept = all.filter { choice in
            if case .video(let quality) = choice { return standard.contains(quality.rawValue) }
            return false
        }
        if kept.count < 3 { kept = Array(all.prefix(limit)) }
        guard all.contains(chosen), !kept.contains(chosen) else { return kept }
        // In its place among the others, rather than the one next to it.
        kept = all.filter { kept.contains($0) || $0 == chosen }
        while kept.count > limit, let last = kept.lastIndex(where: { $0 != chosen }) { kept.remove(at: last) }
        return kept
    }
}
