import Foundation

/// The library's saved records. Reading never loses them: a damaged file is kept beside the new one, records
/// that can't be read are left out one by one, and a backup from the last good launch stands in for a file that
/// can't be read at all.
public struct LibraryHistory: Sendable {
    public struct Restored: Sendable {
        public var jobs: [DownloadJob] = []
        /// What went wrong, for the user. Nil when every record was read.
        public var problem: String?
        /// False when the damaged file could not be kept, so saving would destroy it.
        public var canSave = true
    }

    private struct Record: Decodable {
        let job: DownloadJob?
        init(from decoder: Decoder) throws { job = try? DownloadJob(from: decoder) }
    }

    public let file: URL
    public let backup: URL

    public init(file: URL) {
        self.file = file
        backup = file.deletingPathExtension().appendingPathExtension("backup.json")
    }

    public func save(_ jobs: [DownloadJob]) throws {
        try JSONEncoder().encode(jobs.map(Self.record)).write(to: file, options: .atomic)
    }

    /// Everything a link offered is only needed to download it. It is most of a record's size, and the whole
    /// file is written with every change.
    private static func record(_ job: DownloadJob) -> DownloadJob {
        var job = job
        if job.state == .completed { job.codecAvailability = nil }
        return job
    }

    /// Copies the current file to the backup. Only call this after `restore` found no problem.
    public func backUp() throws {
        try Data(contentsOf: file).write(to: backup, options: .atomic)
    }

    public func restore() -> Restored {
        let exists = FileManager.default.fileExists(atPath: file.path)
        if exists, let records = Self.records(in: file) {
            let jobs = records.compactMap(\.job).map(Self.record)
            let unreadable = records.count - jobs.count
            guard unreadable > 0 else { return Restored(jobs: jobs) }
            let problem =
                unreadable == 1
                ? "One library entry couldn’t be read, so it was left out. Its file is still in Files › Wrath."
                : "\(unreadable) library entries couldn’t be read, so they were left out. Their files are still in Files › Wrath."
            return Restored(jobs: jobs, problem: problem, canSave: keepDamagedFile())
        }
        let backedUp = Self.records(in: backup)?.compactMap(\.job).map(Self.record)
        guard exists || backedUp != nil else { return Restored() }
        let kept = !exists || keepDamagedFile()
        guard let backedUp else {
            return Restored(
                problem: "The library couldn’t be read. Your saved files are still in Files › Wrath.", canSave: kept)
        }
        return Restored(
            jobs: backedUp,
            problem:
                "The library couldn’t be read, so Wrath restored its last backup. Anything saved since then is still in Files › Wrath.",
            canSave: kept)
    }

    private static func records(in file: URL) -> [Record]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode([Record].self, from: data)
    }

    /// Renames the damaged file, which works even when its contents can't be read.
    private func keepDamagedFile() -> Bool {
        let name = file.deletingPathExtension().lastPathComponent + "-damaged-" + UUID().uuidString + ".json"
        let kept = file.deletingLastPathComponent().appendingPathComponent(name)
        return (try? FileManager.default.moveItem(at: file, to: kept)) != nil
    }
}
