import Foundation
import Testing

@testable import WrathCore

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
