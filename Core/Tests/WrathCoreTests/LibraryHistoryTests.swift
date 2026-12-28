import Foundation
import Testing

@testable import WrathCore

@Suite struct LibraryHistoryTests {
    private let folder: URL
    private let history: LibraryHistory

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        history = LibraryHistory(file: folder.appendingPathComponent("queue.json"))
    }

    private func job(_ title: String) -> DownloadJob {
        var job = DownloadJob(url: URL(string: "https://example.com/v")!, kind: .video, quality: .best)
        job.title = title
        return job
    }
    private var damaged: [URL] {
        get throws {
            try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("queue-damaged-") }
        }
    }

    @Test func aNewLibraryIsEmptyWithoutAProblem() {
        let restored = history.restore()
        #expect(restored.jobs.isEmpty && restored.problem == nil && restored.canSave)
    }

    @Test func readsWhatItSaved() throws {
        try history.save([job("One"), job("Two")])
        let restored = history.restore()
        #expect(restored.jobs.map(\.title) == ["One", "Two"])
        #expect(restored.problem == nil)
    }

    @Test func whatALinkOfferedIsKeptOnlyUntilItIsDownloaded() throws {
        let offered = CodecAvailability(choices: [], thumbnailAvailable: true)
        let jobs = [JobState.failed, .completed].map { state in
            var job = job("Video")
            job.state = state
            job.codecAvailability = offered
            return job
        }
        try history.save(jobs)
        #expect(history.restore().jobs.map { $0.codecAvailability != nil } == [true, false])
        // Records saved by earlier builds have it.
        try JSONEncoder().encode(jobs).write(to: history.file)
        #expect(history.restore().jobs.map { $0.codecAvailability != nil } == [true, false])
    }

    @Test func leavesOutOnlyTheUnreadableRecordAndKeepsTheOriginalFile() throws {
        try history.save([job("One"), job("Two")])
        var records = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: history.file)) as? [Any])
        records.insert(["title": "Broken"], at: 1)
        let original = try JSONSerialization.data(withJSONObject: records)
        try original.write(to: history.file)

        let restored = history.restore()
        #expect(restored.jobs.map(\.title) == ["One", "Two"])
        #expect(restored.problem != nil && restored.canSave)
        #expect(try damaged.map { try Data(contentsOf: $0) } == [original])
    }

    @Test func anUnreadableFileFallsBackToTheBackupAndIsKept() throws {
        try history.save([job("One")])
        try history.backUp()
        try Data("[{".utf8).write(to: history.file)

        let restored = history.restore()
        #expect(restored.jobs.map(\.title) == ["One"])
        #expect(restored.problem != nil && restored.canSave)
        // Saving afterwards leaves the damaged original alone.
        try history.save(restored.jobs)
        #expect(try damaged.map { try Data(contentsOf: $0) } == [Data("[{".utf8)])
        #expect(history.restore().problem == nil)
    }

    @Test func anUnreadableFileWithoutABackupIsStillKept() throws {
        try Data("not json".utf8).write(to: history.file)
        let restored = history.restore()
        #expect(restored.jobs.isEmpty && restored.problem != nil && restored.canSave)
        #expect(try damaged.count == 1)
    }

    @Test func readsRecordsWithFieldsLaterVersionsDropped() throws {
        var job = DownloadJob(
            url: try #require(URL(string: "https://youtu.be/abcdefghijk")), kind: .video, quality: .fullHD)
        job.options?.sponsorMode = .chapters
        job.codecAvailability = CodecAvailability(choices: [], title: "Saved")
        var record = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        var availability = try #require(record["codecAvailability"] as? [String: Any])
        availability.merge(["formatCount": 12, "maxHeight": 1080, "estimatedBytes": 5000]) { $1 }
        record["codecAvailability"] = availability
        let restored = try JSONDecoder().decode(
            DownloadJob.self, from: JSONSerialization.data(withJSONObject: record))
        #expect(restored.codecAvailability == job.codecAvailability)
        #expect(restored.effectiveOptions.sponsorMode == .chapters)
    }
}
