import Foundation
import Testing

@testable import WrathCore

@Suite struct PhotosFormatTests {
    private let fourK = Quality(rawValue: 2160)!
    /// What YouTube offers: H.264 up to 1080p, VP9 and AV1 above.
    private var youTube: CodecAvailability {
        func choices(_ quality: Quality, _ codecs: [VideoCodec]) -> [CodecChoice] {
            codecs.flatMap { video in
                AudioCodec.allCases.map {
                    CodecChoice(kind: .video, quality: quality, videoCodec: video, audioCodec: $0)
                }
            }
        }
        return CodecAvailability(
            choices: choices(.fullHD, [.automatic, .h264, .vp9, .av1]) + choices(fourK, [.automatic, .vp9, .av1]))
    }

    @Test func choosesFormatsPhotosAccepts() {
        let automatic = DownloadOptions()
        let older = youTube.optionsForPhotos(automatic, quality: .fullHD, decodesAV1: false)
        #expect((older.videoCodec, older.audioCodec) == (.h264, .aac))
        #expect(youTube.optionsForPhotos(automatic, quality: .fullHD, decodesAV1: true).videoCodec == .av1)
        #expect(!youTube.photosRefuses(automatic, quality: .fullHD, decodesAV1: false))
        // Nothing at 4K fits an older phone, so the best is kept and the user is told.
        #expect(youTube.optionsForPhotos(automatic, quality: fourK, decodesAV1: false) == automatic)
        #expect(youTube.photosRefuses(automatic, quality: fourK, decodesAV1: false))
        #expect(!youTube.photosRefuses(automatic, quality: fourK, decodesAV1: true))
    }

    @Test func keepsWhatTheUserChose() {
        var chosen = DownloadOptions()
        chosen.videoCodec = .vp9
        #expect(youTube.optionsForPhotos(chosen, quality: .fullHD, decodesAV1: true) == chosen)
        #expect(youTube.photosRefuses(chosen, quality: .fullHD, decodesAV1: true))
        chosen.videoCodec = .automatic
        chosen.audioCodec = .opus
        #expect(youTube.optionsForPhotos(chosen, quality: .fullHD, decodesAV1: false).audioCodec == .opus)
    }

    @Test func offersOnlyWhatPhotosAccepts() {
        let older = youTube.limitedToPhotos(decodesAV1: false)
        #expect(older.qualities == [.fullHD])
        #expect(older.videoCodecs(quality: .fullHD) == [.automatic, .h264])
        // 4K and VP9 were chosen before, so the closest choices that Photos accepts replace them.
        var options = DownloadOptions()
        options.videoCodec = .vp9
        let chosen = older.adjusting(DownloadChoices(kind: .video, quality: fourK, options: options))
        #expect((chosen.quality, chosen.options.videoCodec) == (.fullHD, .automatic))
        let newer = youTube.limitedToPhotos(decodesAV1: true)
        #expect(newer.qualities == [fourK, .fullHD])
        #expect(newer.videoCodecs(quality: fourK) == [.automatic, .av1])
    }

    @Test func offersEverythingWhenPhotosAcceptsNothing() {
        let webM = CodecAvailability(
            choices: [VideoCodec.automatic, .vp9].map {
                CodecChoice(kind: .video, quality: .fullHD, videoCodec: $0, audioCodec: .automatic)
            } + [CodecChoice(kind: .audio, quality: .best, videoCodec: .automatic, audioCodec: .automatic)])
        #expect(webM.limitedToPhotos(decodesAV1: true) == webM)
        #expect(webM.photosRefuses(DownloadOptions(), quality: .fullHD, decodesAV1: true))
    }

    @Test func prefersTheHighestQualityForTheBestOne() {
        func choices(_ quality: Quality, _ codecs: [VideoCodec]) -> [CodecChoice] {
            codecs.map { CodecChoice(kind: .video, quality: quality, videoCodec: $0, audioCodec: .automatic) }
        }
        let site = CodecAvailability(
            choices: choices(.best, [.automatic, .h264, .av1]) + choices(.fullHD, [.automatic, .h264])
                + choices(.hd, [.automatic, .h264, .av1]))
        #expect(site.optionsForPhotos(DownloadOptions(), quality: .best, decodesAV1: true).videoCodec == .h264)
        #expect(site.optionsForPhotos(DownloadOptions(), quality: .hd, decodesAV1: true).videoCodec == .av1)
    }

    @Test func trustsSitesThatNameNoFormat() {
        let unknown = CodecAvailability(
            choices: [CodecChoice(kind: .video, quality: .best, videoCodec: .automatic, audioCodec: .automatic)])
        #expect(!unknown.photosRefuses(DownloadOptions(), quality: .best, decodesAV1: false))
        #expect(unknown.optionsForPhotos(DownloadOptions(), quality: .best, decodesAV1: false) == DownloadOptions())
    }
}

@Suite struct AudioFormatTests {
    private let opus = AudioTrackChoice(id: "251", codec: "opus", sampleRate: 48000, channels: 2, estimatedBytes: 900)
    private func availability(_ tracks: [AudioTrackChoice], duration: Double? = 100) -> CodecAvailability {
        CodecAvailability(
            choices: [
                CodecChoice(
                    kind: .audio, quality: .best, videoCodec: .automatic, audioCodec: .automatic, estimatedBytes: 900),
                CodecChoice(
                    kind: .audio, quality: .best, videoCodec: .automatic, audioCodec: .aac, estimatedBytes: 800),
            ], audioTracks: tracks, duration: duration)
    }

    @Test func keepsWhatNeedsNoConversion() {
        for codec in ["aac", "alac", "opus", nil] { #expect(AudioFormat.original.conversion(from: codec) == nil) }
        #expect(AudioFormat.original.conversion(from: "mp3") == .mp3)
        #expect(AudioFormat.original.conversion(from: "pcm_s16le") == .wav)
        #expect(AudioFormat.original.conversion(from: "flac") == .flac)
        #expect(AudioFormat.original.conversion(from: "vorbis") == .flac)
        for format in [AudioFormat.mp3, .flac, .wav] { #expect(format.conversion(from: "aac") == format) }
    }

    @Test func estimatesConvertedSizes() {
        var options = DownloadOptions()
        func sizes(_ tracks: [AudioTrackChoice], duration: Double? = 100) -> ClosedRange<Int64>? {
            availability(tracks, duration: duration).estimatedSize(kind: .audio, quality: .best, options: options)
        }
        func size(_ tracks: [AudioTrackChoice], duration: Double? = 100) -> Int64? {
            sizes(tracks, duration: duration)?.lowerBound
        }
        #expect(size([opus]) == 900)
        options.audioFormat = .mp3
        #expect(size([opus]) == 4_000_000)
        options.mp3Bitrate = 128
        #expect(size([opus]) == 1_600_000)
        // An MP3 is copied, whatever the bitrate chosen.
        #expect(size([AudioTrackChoice(id: "0", codec: "mp3", bitrate: 128, estimatedBytes: 700)]) == 900)
        // How far FLAC shrinks depends on the sound.
        options.audioFormat = .flac
        #expect(sizes([opus]) == 4_800_000...14_400_000)
        // The original of a codec without a file of its own is converted too.
        options.audioFormat = .original
        #expect(size([AudioTrackChoice(id: "0", codec: "vorbis", channels: 2, estimatedBytes: 700)]) ?? 0 > 900)
        options.audioFormat = .wav
        #expect(size([opus]) == 19_200_000)
        #expect(size([]) == 19_200_000)
        #expect(size([AudioTrackChoice(id: "0", codec: "aac")]) == 17_640_000)
        #expect(size([AudioTrackChoice(id: "0", codec: "aac", sampleRate: 22050, channels: 1)]) == 4_410_000)
        // Nothing to go by when the website doesn't say how long it is.
        #expect(size([opus], duration: nil) == nil)
    }

    @Test func convertsFromTheBestCodec() {
        var options = DownloadOptions()
        options.audioCodec = .aac
        let source = availability([opus])
        #expect(source.resolving(options, kind: .audio, quality: .best).audioCodec == .aac)
        options.audioFormat = .mp3
        let resolved = source.resolving(options, kind: .audio, quality: .best)
        #expect(resolved.audioCodec == .automatic)
        // Neither the saved codec nor the format is lost by choosing a bitrate.
        var edited = resolved
        edited.mp3Bitrate = 192
        let saved = options.merging(changesFrom: resolved, to: edited)
        #expect(saved.audioCodec == .aac && saved.audioFormat == .mp3 && saved.mp3Bitrate == 192)
    }

    @Test func readsOptionsSavedBeforeFormats() throws {
        let options = try JSONDecoder().decode(DownloadOptions.self, from: Data(#"{"audioCodec":"opus"}"#.utf8))
        #expect(options.audioFormat == .original && options.mp3Bitrate == 320 && options.audioCodec == .opus)
        var changed = options
        changed.audioFormat = .flac
        changed.mp3Bitrate = 128
        #expect(try JSONDecoder().decode(DownloadOptions.self, from: JSONEncoder().encode(changed)) == changed)
    }
}
