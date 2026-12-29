import Foundation
import Testing

@testable import WrathCore

@Suite struct ShortcutChoiceTests {
    private func offering(_ heights: [Int], audio: Bool = true) -> CodecAvailability {
        CodecAvailability(
            choices: ([0] + heights).compactMap(Quality.init(rawValue:)).map {
                CodecChoice(kind: .video, quality: $0, videoCodec: .automatic, audioCodec: .automatic)
            }
                + (audio
                    ? [CodecChoice(kind: .audio, quality: .best, videoCodec: .automatic, audioCodec: .automatic)] : []))
    }
    private func labels(_ link: CodecAvailability, chosen: Int) -> [String] {
        link.shortcutChoices(for: .video, chosen: .video(Quality(rawValue: chosen)!)).map(\.label)
    }

    @Test func offersTheUsualQualities() {
        #expect(labels(offering([720, 480]), chosen: 720) == ["720p", "480p"])
        #expect(labels(offering([]), chosen: 0) == ["Best"])
        let everything = offering([4320, 2160, 1440, 1080, 720, 480, 360, 240, 144])
        #expect(labels(everything, chosen: 1080) == ["2160p", "1440p", "1080p", "720p", "480p", "360p"])
        #expect(labels(everything, chosen: 240) == ["2160p", "1440p", "1080p", "720p", "480p", "240p"])
        // A site with heights of its own.
        #expect(labels(offering([1920, 1280, 960, 852, 640, 426, 320, 256]), chosen: 1920).count == 6)
    }

    @Test func offersAudioOnlyWhereThereIsSome() {
        let formats = offering([720]).shortcutChoices(for: .audio, chosen: .audio(.original))
        #expect(formats.map(\.label) == ["Original", "MP3", "FLAC", "WAV"])
        #expect(offering([720], audio: false).shortcutChoices(for: .audio, chosen: .audio(.mp3)).isEmpty)
    }

    @Test func remembersAChoiceByItsID() {
        for choice in [ShortcutChoice.video(.fullHD), .video(.best), .audio(.mp3)] {
            #expect(ShortcutChoice(id: choice.id) == choice)
        }
        for id in ["", "video", "video-x", "audio-ogg", "images-1"] { #expect(ShortcutChoice(id: id) == nil) }
    }

    @Test func showsWhatIsChosen() {
        let link = offering([720, 480])
        let preferred = DownloadChoices(kind: .video, quality: .best, options: DownloadOptions())
        #expect(link.shortcutChoice(for: preferred) == .video(Quality(rawValue: 720)!))
        #expect(offering([]).shortcutChoice(for: preferred) == .video(.best))
        for choice in [ShortcutChoice.video(Quality(rawValue: 480)!), .audio(.wav)] {
            #expect(link.shortcutChoice(for: choice.applied(to: preferred)) == choice)
        }
    }
}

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
        func size(_ tracks: [AudioTrackChoice], duration: Double? = 100) -> Int64? {
            availability(tracks, duration: duration).estimatedSize(kind: .audio, quality: .best, options: options)
        }
        #expect(size([opus]) == 900)
        options.audioFormat = .mp3
        #expect(size([opus]) == 4_000_000)
        options.mp3Bitrate = 128
        #expect(size([opus]) == 1_600_000)
        // An MP3 is copied, whatever the bitrate chosen.
        #expect(size([AudioTrackChoice(id: "0", codec: "mp3", bitrate: 128, estimatedBytes: 700)]) == 900)
        options.audioFormat = .wav
        #expect(size([opus]) == 19_200_000)
        #expect(size([]) == 19_200_000)
        #expect(size([AudioTrackChoice(id: "0", codec: "aac", sampleRate: 22050, channels: 1)]) == 4_410_000)
        // A website that doesn't say how long it is leaves only the size of the download.
        #expect(size([opus], duration: nil) == 900)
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
