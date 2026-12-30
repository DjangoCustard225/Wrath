import Foundation
import Testing

@testable import WrathCore

@Suite struct PlaylistTests {
    private let page = URL(string: "https://site.test/list")!
    private let youTube = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!

    private func jobs(_ videos: [PlaylistVideo], options: DownloadOptions = DownloadOptions()) -> [DownloadJob] {
        let choices = DownloadChoices(kind: .video, quality: .fullHD, options: options)
        return DownloadJob.jobs(for: videos, of: "Lectures", at: page, choices: choices)
    }

    @Test func readsTheListTheWorkerSends() throws {
        let reply = """
            {"choices": [], "title": "Lectures", "duration": null, "thumbnailAvailable": true, "playlist": {"videos": [
              {"item": 2, "url": "https://site.test/world-on-fire", "title": null, "author": "", "duration": null,
               "thumbnail": null}], "unavailable": 1, "more": false}}
            """
        let availability = try JSONDecoder().decode(CodecAvailability.self, from: Data(reply.utf8))
        #expect(availability.playlist?.videos.first?.name == "world on fire")
        #expect(availability.playlist?.unavailable == 1)
        #expect(availability.mediaKinds == [.video, .audio])
        // The chosen format applies to every video, so nothing about it is adjusted here.
        var options = DownloadOptions()
        options.videoCodec = .av1
        let preferred = DownloadChoices(kind: .audio, quality: .fullHD, options: options)
        #expect(availability.adjusting(preferred) == preferred)
        #expect(availability.supports(kind: .video, quality: .fullHD, options: options))
    }

    @Test func sharesAPlaylistOnceItIsDone() {
        var all = jobs([PlaylistVideo(item: 1, url: page), PlaylistVideo(item: 2, url: page)])
        let single = DownloadJob(url: youTube, kind: .video, quality: .best)
        all[0].state = .completed
        for state in [JobState.queued, .resolving, .downloading, .processing] {
            all[1].state = state
            #expect(DownloadJob.readyToShare([all[0], single], among: all).map(\.id) == [single.id])
        }
        // Its last video may have failed or been removed.
        all[1].state = .failed
        #expect(DownloadJob.readyToShare([all[0]], among: all).map(\.id) == [all[0].id])
        #expect(DownloadJob.readyToShare([all[0]], among: [all[0]]).map(\.id) == [all[0].id])
    }

    @Test func namesVideosTheSiteDoesNot() {
        #expect(PlaylistVideo(item: 1, url: youTube, title: "Intro").name == "Intro")
        #expect(PlaylistVideo(item: 3, url: URL(string: "https://vimeo.com/79761619")).name == "Video 3")
        #expect(PlaylistVideo(item: 4, url: nil, title: "").name == "Video 4")
    }

    @Test func keepsEachVideosPlaceAndLink() {
        let added = jobs([
            PlaylistVideo(item: 2, url: youTube, title: "A"), PlaylistVideo(item: 5, url: nil, title: "B"),
        ])
        #expect(added.map(\.sourceURL) == [youTube, page])
        #expect(added.map(\.playlist?.label) == ["1 of 2 · Lectures", "2 of 2 · Lectures"])
        #expect(added.map(\.playlist?.item) == [nil, 5])
        #expect(Set(added.map(\.playlist?.batch)).count == 1)
        #expect(added[1].source != jobs([PlaylistVideo(item: 6, url: nil)])[0].source)
    }

    @Test func knowsADownloadThatIsAlreadyWaiting() {
        let first = DownloadJob(url: youTube, kind: .video, quality: .fullHD)
        let id = YouTubeLink.videoID(youTube)!
        let mobile = URL(string: "https://m.youtube.com/watch?v=\(id)&t=5")!
        #expect(DownloadJob(url: mobile, kind: .video, quality: .fullHD).output == first.output)
        #expect(DownloadJob(url: mobile, kind: .video, quality: .best).output != first.output)
        #expect(DownloadJob(url: mobile, kind: .video, quality: .best).source == first.source)
        #expect(DownloadJob(url: youTube, kind: .audio, quality: .fullHD).source != first.source)
        // An audio file has no quality to differ in.
        let audio = DownloadJob(url: youTube, kind: .audio, quality: .best)
        #expect(DownloadJob(url: youTube, kind: .audio, quality: .fullHD).output == audio.output)
        var options = DownloadOptions()
        options.audioFormat = .mp3
        #expect(DownloadJob(url: youTube, kind: .audio, quality: .best, options: options).output != audio.output)
    }

    @Test func leavesOutRepeatsInALargePlaylist() {
        func video(_ number: Int, at item: Int) -> PlaylistVideo {
            let id = String(repeating: "0", count: 11 - String(number).count) + String(number)
            return PlaylistVideo(item: item, url: URL(string: "https://www.youtube.com/watch?v=\(id)"))
        }
        let waiting = jobs((1...500).map { video($0, at: $0) })
        // The first 500 wait already, and the last is the same video as number 501.
        let added = jobs((1...600).map { video($0 == 600 ? 501 : $0, at: $0) })
        let clock = ContinuousClock()
        var new: [DownloadJob] = []
        // Comparing each with each took most of a second.
        #expect(clock.measure { new = DownloadJob.withoutRepeats(added, besides: waiting) } < .milliseconds(500))
        #expect(new.map(\.playlist?.number) == Array(501...599))
    }

    @Test func offersTheCurrentQualityAmongTheCommonOnes() {
        #expect(Quality.common().map(\.rawValue) == [0, 2160, 1440, 1080, 720, 480, 360])
        #expect(Quality.common(including: .fullHD) == Quality.common())
        #expect(Quality.common(including: Quality(rawValue: 240)!).last?.rawValue == 240)
    }

    @Test func checksOnlyVideosItCannotPredict() {
        #expect(!jobs([PlaylistVideo(item: 1, url: youTube)])[0].needsCheck)
        #expect(jobs([PlaylistVideo(item: 1, url: page)])[0].needsCheck)
        var codec = DownloadOptions()
        codec.videoCodec = .av1
        #expect(jobs([PlaylistVideo(item: 1, url: youTube)], options: codec)[0].needsCheck)
        #expect(DownloadJob(url: youTube, kind: .video, quality: .best).needsCheck)
    }

    @Test func savedRecordsWithoutAPlaylistStillOpen() throws {
        let job = DownloadJob(url: youTube, kind: .video, quality: .best)
        var record = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        #expect(record["playlist"] == nil)
        record["playlist"] = nil
        let data = try JSONSerialization.data(withJSONObject: record)
        #expect(try JSONDecoder().decode(DownloadJob.self, from: data).playlist == nil)
    }

    @Test func onePlaylistNoticeSaysHowManyFailed() {
        let place = PlaylistPlace(batch: UUID(), title: "Lectures", number: 3, count: 3)
        let finished = DownloadNotice(playlist: place, failures: 1, hideDetails: false)
        #expect(finished.title == "Playlist finished" && finished.body == "Lectures · 1 video failed")
        #expect(DownloadNotice(playlist: place, failures: 3, hideDetails: false).title == "Playlist failed")
        #expect(!DownloadNotice(playlist: place, failures: 0, hideDetails: true).body.contains("Lectures"))
    }
}
