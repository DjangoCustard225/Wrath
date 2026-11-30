import Foundation
import Testing

@testable import WrathCore

@Suite struct AudioTrackTests {
    private let opus = AudioTrackChoice(
        id: "251", codec: "opus", bitrate: 129, sampleRate: 48000, channels: 2, language: "en", estimatedBytes: 3000)
    private let aac = AudioTrackChoice(
        id: "140", codec: "aac", bitrate: 130, sampleRate: 44100, channels: 2, language: "en", estimatedBytes: 3100)
    private let low = AudioTrackChoice(id: "139", codec: "aac", bitrate: 49, sampleRate: 22050, estimatedBytes: 1000)

    private var availability: CodecAvailability {
        CodecAvailability(
            choices: [
                CodecChoice(
                    kind: .audio, quality: .best, videoCodec: .automatic, audioCodec: .automatic,
                    estimatedBytes: 3000),
                CodecChoice(
                    kind: .audio, quality: .best, videoCodec: .automatic, audioCodec: .aac,
                    estimatedBytes: 3100),
                CodecChoice(
                    kind: .video, quality: .best, videoCodec: .automatic, audioCodec: .automatic,
                    estimatedBytes: 50000),
            ], audioTracks: [opus, aac, low])
    }

    @Test func labelsTracksWithTheirRealFormat() {
        #expect(opus.label(showingLanguage: false) == "Opus · 129 kbps")
        #expect(opus.details == "48 kHz · Stereo")
        #expect(low.details == "22.1 kHz")
        #expect(
            AudioTrackChoice(id: "x", codec: "mp3", stableVolume: true).label(showingLanguage: false)
                == "MP3 · Stable volume")
        #expect(!availability.hasMultipleAudioLanguages)
    }

    @Test func filtersTracksByCodec() {
        #expect(availability.audioTracks(codec: .automatic).map(\.id) == ["251", "140", "139"])
        #expect(availability.audioTracks(codec: .aac).map(\.id) == ["140", "139"])
    }

    @Test func estimatesWithTheChosenTrack() {
        var options = DownloadOptions()
        #expect(availability.estimatedSize(kind: .audio, quality: .best, options: options) == 3000)
        options.audioTrack = "139"
        #expect(availability.estimatedSize(kind: .audio, quality: .best, options: options) == 1000)
        #expect(availability.estimatedSize(kind: .video, quality: .best, options: options) == 48000)
    }

    @Test func dropsATrackThatDoesNotMatch() {
        var options = DownloadOptions()
        options.audioTrack = "251"
        options.audioCodec = .aac
        #expect(availability.resolving(options, kind: .audio, quality: .best).audioTrack == nil)
        options.audioTrack = "139"
        #expect(availability.resolving(options, kind: .audio, quality: .best).audioTrack == "139")
        options.audioTrack = "999"
        #expect(availability.resolving(options, kind: .audio, quality: .best).audioTrack == nil)
    }

    @Test func decodesOlderAvailabilityWithoutTracks() throws {
        let data = Data(#"{"choices":[]}"#.utf8)
        #expect(try JSONDecoder().decode(CodecAvailability.self, from: data).audioTracks.isEmpty)
    }
}
