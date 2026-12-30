import Foundation
import Testing

@testable import WrathCore

@Suite struct AudioTrackTests {
    private let opus = AudioTrackChoice(
        id: "251", codec: "opus", bitrate: 129, sampleRate: 48000, channels: 2, language: "en", estimatedBytes: 3000)
    private let aac = AudioTrackChoice(
        id: "140", codec: "aac", bitrate: 130, sampleRate: 44100, channels: 2, language: "en", estimatedBytes: 3100)
    @Test func `Shows a range only where the size is a guess`() {
        #expect(TransferLabels.estimate(9_000_000...23_000_000) == "9–23 MB")
        #expect(TransferLabels.estimate(900_000...2_700_000) == "0.9–2.7 MB")
        #expect(TransferLabels.estimate(400_000_000...1_200_000_000) == "0.4–1.2 GB")
        #expect(TransferLabels.estimate(42_000_000...42_000_000).hasPrefix("≈ 42"))
    }

    @Test func `Names codecs the same everywhere`() {
        #expect(
            ["aac", "opus", "h264", "av1", "pcm_s16le", "mp3"].map(CodecName.label) == [
                "AAC", "Opus", "H.264", "AV1", "PCM", "MP3",
            ])
        #expect(AudioCodec.opus.label == "Opus")
        #expect(VideoCodec.hevc.label == "HEVC (H.265)")
    }

    @Test func `Only asks for sizes that the website left out`() throws {
        func video(exact: Bool, track: Bool) -> CodecAvailability {
            CodecAvailability(
                choices: [
                    CodecChoice(
                        kind: .video, quality: .best, videoCodec: .automatic, audioCodec: .automatic, exactSize: exact),
                    CodecChoice(
                        kind: .audio, quality: .best, videoCodec: .automatic, audioCodec: .automatic, exactSize: exact),
                ], audioTracks: [AudioTrackChoice(id: "1", codec: "aac", exactSize: track)], duration: 10)
        }
        var options = DownloadOptions()
        #expect(video(exact: true, track: true).sizeQuestion(kind: .video, quality: .best, options: options) == nil)
        let question = video(exact: false, track: false).sizeQuestion(kind: .video, quality: .best, options: options)
        // What doesn't change the size doesn't ask again.
        options.embedThumbnail = true
        #expect(
            video(exact: false, track: false).sizeQuestion(kind: .video, quality: .best, options: options) == question)
        options.audioTrack = "1"
        #expect(video(exact: false, track: true).sizeQuestion(kind: .audio, quality: .best, options: options) == nil)
        #expect(video(exact: true, track: false).sizeQuestion(kind: .video, quality: .best, options: options) != nil)
        // A converted file's size follows from its duration.
        options.audioFormat = .mp3
        #expect(video(exact: false, track: false).sizeQuestion(kind: .audio, quality: .best, options: options) == nil)
        // Saved before Wrath kept track of this.
        let old = #"{"kind":"audio","quality":0,"videoCodec":"automatic","audioCodec":"automatic"}"#
        #expect(try JSONDecoder().decode(CodecChoice.self, from: Data(old.utf8)).exactSize)
    }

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

    @Test func resolvesTheTrackADownloadSaves() {
        var options = DownloadOptions()
        #expect(availability.effectiveAudioTrack(options)?.id == "251")
        options.audioCodec = .aac
        #expect(availability.effectiveAudioTrack(options)?.id == "140")
        options.audioTrack = "139"
        #expect(availability.effectiveAudioTrack(options)?.id == "139")
        #expect(options.asDefaults.audioTrack == nil)
        #expect(options.asDefaults.audioCodec == .aac)
    }

    @Test func keepsSavedSettingsALinkAdjusted() {
        var saved = DownloadOptions()
        saved.videoCodec = .vp9
        var adjusted = saved
        adjusted.videoCodec = .automatic
        var edited = adjusted
        edited.embedThumbnail = true
        let merged = saved.merging(changesFrom: adjusted, to: edited)
        #expect(merged.videoCodec == .vp9)
        #expect(merged.embedThumbnail)
        edited.videoCodec = .h264
        #expect(saved.merging(changesFrom: adjusted, to: edited).videoCodec == .h264)
    }

    @Test func adjustsChoicesToTheSource() {
        var options = DownloadOptions()
        options.audioTrack = "999"
        let audioOnly = CodecAvailability(
            choices: [CodecChoice(kind: .audio, quality: .best, videoCodec: .automatic, audioCodec: .automatic)])
        let adjusted = audioOnly.adjusting(DownloadChoices(kind: .video, quality: .fullHD, options: options))
        #expect(adjusted.kind == .audio)
        #expect(adjusted.quality == .fullHD)
        #expect(adjusted.options.audioTrack == nil)
        let gallery = CodecAvailability(choices: [], gallery: GalleryInfo(count: 3))
        #expect(gallery.adjusting(DownloadChoices(kind: .audio, quality: .best, options: options)).kind == .images)
    }

    @Test func estimatesWithTheChosenTrack() {
        var options = DownloadOptions()
        #expect(availability.estimatedSize(kind: .audio, quality: .best, options: options) == 3000...3000)
        options.audioTrack = "139"
        #expect(availability.estimatedSize(kind: .audio, quality: .best, options: options) == 1000...1000)
        #expect(availability.estimatedSize(kind: .video, quality: .best, options: options) == 48000...48000)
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

    @Test func decodesOlderGalleriesWithoutVideos() throws {
        let data = Data(#"{"choices":[],"gallery":{"count":3,"skippedVideos":1}}"#.utf8)
        let gallery = try JSONDecoder().decode(CodecAvailability.self, from: data).gallery
        #expect(gallery == GalleryInfo(count: 3, skippedVideos: 1))
    }

    @Test func decodesOlderAvailabilityWithoutTracks() throws {
        let data = Data(#"{"choices":[]}"#.utf8)
        #expect(try JSONDecoder().decode(CodecAvailability.self, from: data).audioTracks.isEmpty)
    }
}
