import Foundation
import WrathCore

/// Where Wrath keeps its files. Saved downloads live in Documents, which Files shows as "Wrath".
enum AppDirectories {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Wrath", isDirectory: true)
    /// Per-download working folders, emptied on every launch.
    static let working = support.appendingPathComponent(LibraryFiles.workingFolder, isDirectory: true)
    private static let discardedPrefix = "discarded-"
    static let extractorCache = support.appendingPathComponent(LibraryFiles.extractorCacheFolder, isDirectory: true)
    /// The library's records.
    static let history = support.appendingPathComponent("queue.json")

    /// A new place to move the previous run's working folder to, until it is deleted.
    static func discardedWorking() -> URL {
        support.appendingPathComponent(discardedPrefix + UUID().uuidString, isDirectory: true)
    }

    /// Deletes working folders set aside by earlier launches.
    static func removeDiscardedWorking() {
        let files = FileManager.default
        let names = (try? files.contentsOfDirectory(atPath: support.path)) ?? []
        for name in names where name.hasPrefix(discardedPrefix) {
            try? files.removeItem(at: support.appendingPathComponent(name))
        }
    }

    static func artwork(for id: UUID) -> URL { LibraryFiles.artworkURL(for: id, support: support) }

    /// A saved file or gallery folder in Documents, refusing names that could point elsewhere.
    static func saved(_ name: String?, isDirectory: Bool = false) -> URL? {
        guard let name, !name.isEmpty, name != ".", name != "..", name == (name as NSString).lastPathComponent
        else { return nil }
        return documents.appendingPathComponent(name, isDirectory: isDirectory)
    }
}
