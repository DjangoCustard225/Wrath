import Foundation

public struct SubtitleChoice: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let language: String
    public let name: String
    public let automatic: Bool
    public init(id: String, language: String, name: String, automatic: Bool = false) {
        self.id = id
        self.language = language
        self.name = name
        self.automatic = automatic
    }
    public var label: String { automatic ? "\(name) · Auto-generated" : name }
}

/// One separate audio stream the source offers.
public struct AudioTrackChoice: Codable, Equatable, Hashable, Sendable, Identifiable {
    public let id: String
    /// `aac`, `opus`, or the source's own codec name.
    public let codec: String
    /// Kilobits per second.
    public let bitrate: Int?
    public let sampleRate: Int?
    public let channels: Int?
    public let language: String?
    /// YouTube's dynamic range compressed ("stable volume") version of a track.
    public let stableVolume: Bool
    public let estimatedBytes: Int64?
    /// Whether the website gave the size, rather than only a bitrate.
    public let exactSize: Bool

    public init(
        id: String, codec: String, bitrate: Int? = nil, sampleRate: Int? = nil, channels: Int? = nil,
        language: String? = nil, stableVolume: Bool = false, estimatedBytes: Int64? = nil, exactSize: Bool = true
    ) {
        self.id = id
        self.codec = codec
        self.bitrate = bitrate
        self.sampleRate = sampleRate
        self.channels = channels
        self.language = language
        self.stableVolume = stableVolume
        self.estimatedBytes = estimatedBytes
        self.exactSize = exactSize
    }

    private enum CodingKeys: String, CodingKey {
        case id, codec, bitrate, sampleRate, channels, language, stableVolume, estimatedBytes, exactSize
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        codec = try values.decode(String.self, forKey: .codec)
        bitrate = try values.decodeIfPresent(Int.self, forKey: .bitrate)
        sampleRate = try values.decodeIfPresent(Int.self, forKey: .sampleRate)
        channels = try values.decodeIfPresent(Int.self, forKey: .channels)
        language = try values.decodeIfPresent(String.self, forKey: .language)
        stableVolume = try values.decodeIfPresent(Bool.self, forKey: .stableVolume) ?? false
        estimatedBytes = try values.decodeIfPresent(Int64.self, forKey: .estimatedBytes)
        exactSize = try values.decodeIfPresent(Bool.self, forKey: .exactSize) ?? true
    }

    /// "Opus · 129 kbps", with the language when tracks differ by language.
    public func label(showingLanguage: Bool) -> String {
        var parts = [CodecName.label(codec)]
        if let bitrate { parts.append("\(bitrate) kbps") }
        if showingLanguage, let language {
            parts.append(Locale.current.localizedString(forLanguageCode: language) ?? language)
        }
        if stableVolume { parts.append("Stable volume") }
        return parts.joined(separator: " · ")
    }

    /// "48 kHz · Stereo".
    public var details: String? {
        var parts: [String] = []
        if let sampleRate {
            let kilohertz = Double(sampleRate) / 1000
            parts.append(
                (kilohertz.rounded() == kilohertz ? String(Int(kilohertz)) : String(format: "%.1f", kilohertz))
                    + " kHz")
        }
        switch channels {
        case 1: parts.append("Mono")
        case 2: parts.append("Stereo")
        case let count?: parts.append("\(count) channels")
        case nil: break
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// What to save from a link: the format, the video quality and the other options.
public struct DownloadChoices: Equatable, Sendable {
    public var kind: MediaKind
    public var quality: Quality
    public var options: DownloadOptions
    public init(kind: MediaKind, quality: Quality, options: DownloadOptions) {
        self.kind = kind
        self.quality = quality
        self.options = options
    }
}

public struct CodecChoice: Codable, Equatable, Sendable {
    public let kind: MediaKind
    public let quality: Quality
    public let videoCodec: VideoCodec
    public let audioCodec: AudioCodec
    public let estimatedBytes: Int64?
    /// Whether the website gave the size, or there is no way to find out more. Otherwise it can be measured.
    public let exactSize: Bool
    public init(
        kind: MediaKind, quality: Quality, videoCodec: VideoCodec, audioCodec: AudioCodec,
        estimatedBytes: Int64? = nil, exactSize: Bool = true
    ) {
        self.kind = kind
        self.quality = quality
        self.videoCodec = videoCodec
        self.audioCodec = audioCodec
        self.estimatedBytes = estimatedBytes
        self.exactSize = exactSize
    }
    private enum CodingKeys: String, CodingKey {
        case kind, quality, videoCodec, audioCodec, estimatedBytes, exactSize
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(MediaKind.self, forKey: .kind)
        quality = try values.decode(Quality.self, forKey: .quality)
        videoCodec = try values.decode(VideoCodec.self, forKey: .videoCodec)
        audioCodec = try values.decode(AudioCodec.self, forKey: .audioCodec)
        estimatedBytes = try values.decodeIfPresent(Int64.self, forKey: .estimatedBytes)
        exactSize = try values.decodeIfPresent(Bool.self, forKey: .exactSize) ?? true
    }
}

/// The choices that decide how large a download is.
public struct SizeQuestion: Hashable, Sendable {
    public let kind: MediaKind
    public let quality: Quality
    public let videoCodec: VideoCodec
    public let audioCodec: AudioCodec
    public let audioTrack: String?
}

public struct CodecAvailability: Codable, Equatable, Sendable {
    public let gallery: GalleryInfo?
    /// Set instead of `choices` when the link leads to several videos.
    public let playlist: PlaylistInfo?
    public let choices: [CodecChoice]
    public let thumbnailAvailable: Bool
    public let thumbnail: URL?
    public let subtitles: [SubtitleChoice]
    public let exactQualities: Bool
    public let title: String?
    public let author: String?
    public let duration: Double?
    /// Separate audio streams, best first. Empty when the source only offers combined streams.
    public let audioTracks: [AudioTrackChoice]
    public init(
        choices: [CodecChoice], audioTracks: [AudioTrackChoice] = [], thumbnailAvailable: Bool = false,
        title: String? = nil, author: String? = nil, duration: Double? = nil, exactQualities: Bool = false,
        subtitles: [SubtitleChoice] = [], thumbnail: URL? = nil, gallery: GalleryInfo? = nil,
        playlist: PlaylistInfo? = nil
    ) {
        self.choices = choices
        self.audioTracks = audioTracks
        self.thumbnailAvailable = thumbnailAvailable
        self.title = title
        self.author = author
        self.duration = duration
        self.exactQualities = exactQualities
        self.subtitles = subtitles
        self.thumbnail = thumbnail
        self.gallery = gallery
        self.playlist = playlist
    }
    private enum CodingKeys: String, CodingKey {
        case choices, thumbnailAvailable, thumbnail, subtitles, exactQualities, title, author, duration, gallery,
            audioTracks, playlist
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        choices = try values.decode([CodecChoice].self, forKey: .choices)
        audioTracks = try values.decodeIfPresent([AudioTrackChoice].self, forKey: .audioTracks) ?? []
        thumbnailAvailable = try values.decodeIfPresent(Bool.self, forKey: .thumbnailAvailable) ?? false
        thumbnail = try values.decodeIfPresent(URL.self, forKey: .thumbnail)
        subtitles = try values.decodeIfPresent([SubtitleChoice].self, forKey: .subtitles) ?? []
        exactQualities = try values.decodeIfPresent(Bool.self, forKey: .exactQualities) ?? false
        title = try values.decodeIfPresent(String.self, forKey: .title)
        author = try values.decodeIfPresent(String.self, forKey: .author)
        duration = try values.decodeIfPresent(Double.self, forKey: .duration)
        gallery = try values.decodeIfPresent(GalleryInfo.self, forKey: .gallery)
        playlist = try values.decodeIfPresent(PlaylistInfo.self, forKey: .playlist)
    }
    private func matches(_ choice: CodecChoice, kind: MediaKind, quality: Quality) -> Bool {
        choice.kind == kind && (kind == .audio || choice.quality == quality)
    }
    public var mediaKinds: [MediaKind] {
        if let gallery, gallery.count > 0 { return [.images] }
        if playlist != nil { return [.video, .audio] }
        return MediaKind.allCases.filter { kind in choices.contains { $0.kind == kind } }
    }
    public var qualities: [Quality] {
        let values = Set(choices.filter { $0.kind == .video }.map(\.quality))
        return values.sorted {
            if $0 == .best { return $1 != .best }
            if $1 == .best { return false }
            return $0.rawValue > $1.rawValue
        }
    }
    public func resolvingQuality(_ preferred: Quality) -> Quality {
        if qualities.contains(preferred) { return preferred }
        return qualities.first { $0 != .best && $0.rawValue <= preferred.rawValue } ?? .best
    }
    public func videoCodecs(quality: Quality) -> [VideoCodec] {
        VideoCodec.allCases.filter { codec in
            choices.contains {
                matches($0, kind: .video, quality: quality) && $0.videoCodec == codec && $0.audioCodec == .automatic
            }
        }
    }
    public func audioCodecs(kind: MediaKind, quality: Quality, videoCodec: VideoCodec) -> [AudioCodec] {
        AudioCodec.allCases.filter { codec in
            choices.contains {
                matches($0, kind: kind, quality: quality) && $0.audioCodec == codec
                    && (kind == .audio || $0.videoCodec == videoCodec)
            }
        }
    }
    public func supports(kind: MediaKind, quality: Quality, options: DownloadOptions) -> Bool {
        if kind == .images { return gallery?.count ?? 0 > 0 }
        // Each video is adjusted to what it offers when its turn comes.
        if playlist != nil { return true }
        return audioCodecs(kind: kind, quality: quality, videoCodec: options.videoCodec).contains(options.audioCodec)
    }
    /// Tracks for the chosen audio codec, best first; the first is what "Best" downloads.
    public func audioTracks(codec: AudioCodec) -> [AudioTrackChoice] {
        codec == .automatic ? audioTracks : audioTracks.filter { $0.codec == codec.rawValue }
    }
    /// Whether to name languages, because the tracks come in more than one.
    public var hasMultipleAudioLanguages: Bool { Set(audioTracks.compactMap(\.language)).count > 1 }
    public func selectedAudioTrack(_ options: DownloadOptions) -> AudioTrackChoice? {
        let tracks = audioTracks(codec: options.audioCodec)
        return options.audioTrack.flatMap { id in tracks.first { $0.id == id } }
    }
    /// The track a download with these options saves: the chosen one, otherwise the best for the codec.
    public func effectiveAudioTrack(_ options: DownloadOptions) -> AudioTrackChoice? {
        selectedAudioTrack(options) ?? audioTracks(codec: options.audioCodec).first
    }
    private func choice(_ options: DownloadOptions, kind: MediaKind, quality: Quality) -> CodecChoice? {
        choices.first {
            matches($0, kind: kind, quality: quality) && $0.audioCodec == options.audioCodec
                && (kind == .audio || $0.videoCodec == options.videoCodec)
        }
    }
    /// The format an audio download is converted to, whose size follows from the duration.
    private func conversion(_ options: DownloadOptions, kind: MediaKind) -> AudioFormat? {
        guard kind == .audio else { return nil }
        let codec = effectiveAudioTrack(options)?.codec
        // An MP3 is saved as it is.
        return options.audioFormat.conversion(from: codec).flatMap { $0 == .mp3 && codec == "mp3" ? nil : $0 }
    }
    /// What to ask the website when it only gave a bitrate, which can be far from the size. Nil when there is nothing
    /// to ask.
    public func sizeQuestion(kind: MediaKind, quality: Quality, options: DownloadOptions) -> SizeQuestion? {
        guard conversion(options, kind: kind) == nil, let choice = choice(options, kind: kind, quality: quality)
        else { return nil }
        let track = selectedAudioTrack(options)
        // An audio download is only the track, when one is chosen.
        let isExact = (kind == .audio && track != nil || choice.exactSize) && track?.exactSize != false
        guard !isExact else { return nil }
        return SizeQuestion(
            kind: kind, quality: kind == .audio ? .best : quality,
            videoCodec: kind == .audio ? .automatic : options.videoCodec, audioCodec: options.audioCodec,
            audioTrack: track?.id)
    }
    /// About how large the saved file will be. The ends only differ where nobody can know before converting it.
    public func estimatedSize(kind: MediaKind, quality: Quality, options: DownloadOptions) -> ClosedRange<Int64>? {
        guard let format = conversion(options, kind: kind) else {
            return estimatedDownload(kind: kind, quality: quality, options: options).map { $0...$0 }
        }
        let track = effectiveAudioTrack(options)
        // Where the website doesn't say: Opus is always 48 kHz, and the others mostly this.
        let rate = track.map { $0.sampleRate ?? ($0.codec == "opus" ? 48_000 : 44_100) }
        return duration.flatMap {
            format.estimatedBytes(
                seconds: $0, bitrate: options.mp3Bitrate, sampleRate: rate, channels: track?.channels)
        }
    }
    private func estimatedDownload(kind: MediaKind, quality: Quality, options: DownloadOptions) -> Int64? {
        let standard = choice(options, kind: kind, quality: quality)?.estimatedBytes
        guard let track = selectedAudioTrack(options) else { return standard }
        if kind == .audio { return track.estimatedBytes }
        // Swap the best track's share of the estimate for the chosen one.
        guard let standard, let chosen = track.estimatedBytes,
            let best = audioTracks(codec: options.audioCodec).first?.estimatedBytes
        else { return standard }
        return max(0, standard - best + chosen)
    }
    public func resolving(_ options: DownloadOptions, kind: MediaKind, quality: Quality) -> DownloadOptions {
        var resolved = options
        // Converting starts from the best audio there is.
        if kind == .audio && options.audioFormat != .original { resolved.audioCodec = .automatic }
        if kind == .video && !videoCodecs(quality: quality).contains(resolved.videoCodec) {
            resolved.videoCodec = .automatic
        }
        if !audioCodecs(kind: kind, quality: quality, videoCodec: resolved.videoCodec).contains(resolved.audioCodec) {
            resolved.audioCodec = .automatic
        }
        if !subtitles.contains(where: { $0.id == resolved.subtitleTrack }) { resolved.subtitleTrack = "automatic" }
        if selectedAudioTrack(resolved) == nil { resolved.audioTrack = nil }
        return resolved
    }
    /// The preferred choices adjusted to what this source offers: galleries save as photos, a missing format
    /// falls back to one the source has, video takes the closest quality, and options keep only what exists.
    public func adjusting(_ preferred: DownloadChoices) -> DownloadChoices {
        if gallery != nil {
            return DownloadChoices(kind: .images, quality: preferred.quality, options: preferred.options)
        }
        if playlist != nil {
            return DownloadChoices(
                kind: preferred.kind == .audio ? .audio : .video, quality: preferred.quality,
                options: preferred.options)
        }
        let kinds = mediaKinds
        let kind = kinds.contains(preferred.kind) ? preferred.kind : kinds.first ?? preferred.kind
        let quality = kind == .video ? resolvingQuality(preferred.quality) : preferred.quality
        return DownloadChoices(
            kind: kind, quality: quality, options: resolving(preferred.options, kind: kind, quality: quality))
    }
    /// What is left of this for a video to be added to Photos: only the qualities and formats that Photos accepts.
    /// Everything stays when it accepts none of them, because the video can still be saved in Library.
    public func limitedToPhotos(decodesAV1: Bool) -> CodecAvailability {
        let accepted = PhotoLibraryCompatibility.videoCodecs(decodesAV1: decodesAV1)
        let refused = Set(
            qualities.filter { photosRefuses(DownloadOptions(), quality: $0, decodesAV1: decodesAV1) })
        let kept = choices.filter {
            $0.kind != .video
                || ($0.videoCodec == .automatic ? !refused.contains($0.quality) : accepted.contains($0.videoCodec))
        }
        guard kept.count < choices.count, kept.contains(where: { $0.kind == .video }) else { return self }
        return CodecAvailability(
            choices: kept, audioTracks: audioTracks, thumbnailAvailable: thumbnailAvailable, title: title,
            author: author, duration: duration, exactQualities: exactQualities, subtitles: subtitles,
            thumbnail: thumbnail, gallery: gallery, playlist: playlist)
    }
    /// The format Photos accepts that is offered at `quality`, or in the highest quality for the best one.
    private func codecForPhotos(quality: Quality, decodesAV1: Bool) -> VideoCodec? {
        let offered = videoCodecs(quality: quality)
        let accepted = PhotoLibraryCompatibility.videoCodecs(decodesAV1: decodesAV1).filter(offered.contains)
        guard quality == .best, accepted.count > 1 else { return accepted.first }
        // From the highest quality down. The first format is the better one where there are several.
        for quality in qualities where quality != .best {
            let offered = videoCodecs(quality: quality)
            if let codec = accepted.first(where: offered.contains) { return codec }
        }
        return accepted.first
    }
    /// `options` for a video to be added to Photos: automatic formats become ones that Photos accepts, where the link
    /// offers any at this quality.
    public func optionsForPhotos(_ options: DownloadOptions, quality: Quality, decodesAV1: Bool) -> DownloadOptions {
        guard options.videoCodec == .automatic,
            let codec = codecForPhotos(quality: quality, decodesAV1: decodesAV1)
        else { return options }
        var result = options
        result.videoCodec = codec
        // Not every app a video is later sent to plays Opus in an MP4 file.
        if options.audioCodec == .automatic, options.audioTrack == nil,
            audioCodecs(kind: .video, quality: quality, videoCodec: codec).contains(.aac)
        {
            result.audioCodec = .aac
        }
        return resolving(result, kind: .video, quality: quality)
    }
    /// Whether Photos won't take the video these options lead to. Unknown formats get the benefit of the doubt.
    public func photosRefuses(_ options: DownloadOptions, quality: Quality, decodesAV1: Bool) -> Bool {
        let accepted = PhotoLibraryCompatibility.videoCodecs(decodesAV1: decodesAV1)
        let codec = optionsForPhotos(options, quality: quality, decodesAV1: decodesAV1).videoCodec
        guard codec == .automatic else { return !accepted.contains(codec) }
        return videoCodecs(quality: quality).contains { $0 != .automatic && !accepted.contains($0) }
    }
    public func optionsForDownload(_ options: DownloadOptions, kind: MediaKind, quality: Quality) -> DownloadOptions {
        var resolved = resolving(options, kind: kind, quality: quality)
        resolved.embedThumbnail = options.embedThumbnail && thumbnailAvailable
        resolved.embedSubtitles = options.embedSubtitles && kind == .video && !subtitles.isEmpty
        return resolved
    }
}
