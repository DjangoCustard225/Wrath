import Foundation
import WrathCore

/// Where Wrath keeps its files. Saved downloads live in Documents, which Files shows as "Wrath".
enum AppDirectories {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Wrath", isDirectory: true)
    /// Per-download working folders. Only unfinished downloads keep theirs between launches, to continue on Retry.
    static let working = support.appendingPathComponent(LibraryFiles.workingFolder, isDirectory: true)
    private static let discardedPrefix = "discarded-"
    static let extractorCache = support.appendingPathComponent(LibraryFiles.extractorCacheFolder, isDirectory: true)
    /// The library's records.
    static let history = support.appendingPathComponent("queue.json")

    /// Deletes working folders set aside by earlier launches.
    static func removeDiscardedWorking() {
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: support.path)) ?? []
        for name in names where name.hasPrefix(discardedPrefix) {
            try? files.removeItem(at: support.appendingPathComponent(name))
        }
    }

    static func working(for id: UUID) -> URL {
        working.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Sets aside every working folder except those of `ids`. Moving is instant, however large the leftovers;
    /// `removeDiscardedWorking` deletes them later.
    static func discardWorking(keeping ids: Set<UUID>) throws {
        let files = FileManager.default
        try files.createDirectory(at: working, withIntermediateDirectories: true)
        let kept = Set(ids.map(\.uuidString))
        for name in try files.contentsOfDirectory(atPath: working.path) where !kept.contains(name) {
            let discarded = support.appendingPathComponent(discardedPrefix + UUID().uuidString, isDirectory: true)
            try files.moveItem(at: working.appendingPathComponent(name), to: discarded)
        }
    }

    static func artwork(for id: UUID) -> URL { LibraryFiles.artworkURL(for: id, support: support) }
}
