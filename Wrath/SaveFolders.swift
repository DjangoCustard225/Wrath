import Foundation
import Observation
import WrathCore

/// The folder that new downloads are saved in, and the ones outside Wrath that earlier downloads are in.
@Observable @MainActor final class SaveFolders {
    static let shared = SaveFolders()

    /// A folder chosen in Files. Its bookmark leads there even after it is moved or renamed.
    struct Folder: Codable, Identifiable, Sendable {
        let id: UUID
        var name: String
        var bookmark: Data
    }

    private(set) var folders: [Folder] { didSet { save(folders) } }
    /// The folder for new downloads, or nil for Wrath's own.
    var chosenID: UUID? {
        didSet { UserDefaults.standard.set(chosenID?.uuidString, forKey: PreferenceKey.saveFolder) }
    }
    var sortsByWebsite: Bool {
        didSet { UserDefaults.standard.set(sortsByWebsite, forKey: PreferenceKey.sortsByWebsite) }
    }
    /// Where the folders are now. One is missing while it can't be reached, such as on a drive that isn't connected.
    private var locations: [UUID: URL] = [:]
    @ObservationIgnored private var locating: Task<Void, Never>?

    private static let own = SavePlace(directory: AppDirectories.documents)

    private init() {
        let defaults = UserDefaults.standard
        folders =
            defaults.data(forKey: PreferenceKey.saveFolders).flatMap {
                try? JSONDecoder().decode([Folder].self, from: $0)
            } ?? []
        chosenID = defaults.string(forKey: PreferenceKey.saveFolder).flatMap(UUID.init)
        sortsByWebsite = defaults.bool(forKey: PreferenceKey.sortsByWebsite)
        locate()
    }

    var chosen: Folder? { folders.first { $0.id == chosenID } }

    /// Where the downloads in a folder are, or nil while it can't be reached.
    func place(_ id: UUID?) -> SavePlace? {
        guard let id else { return Self.own }
        return locations[id].map { SavePlace(directory: $0, isShared: true) }
    }

    func name(of id: UUID?) -> String {
        guard let id else { return "Wrath" }
        return folders.first { $0.id == id }?.name ?? "its folder"
    }

    // MARK: - Choosing

    /// Remembers a folder picked in Files and saves new downloads there.
    func choose(_ url: URL) async throws {
        if url.standardizedFileURL.resolvingSymlinksInPath()
            == AppDirectories.documents.standardizedFileURL.resolvingSymlinksInPath()
        {
            chosenID = nil
            return
        }
        await locating?.value
        let bookmark = try await Self.bookmark(url)
        let folder = Folder(id: UUID(), name: url.lastPathComponent, bookmark: bookmark)
        guard let found = await Self.locate(folder) else { throw CocoaError(.fileReadNoPermission) }
        // Picking a folder again keeps the downloads that are in it together.
        if let known = folders.firstIndex(where: { locations[$0.id]?.path == found.url.path }) {
            folders[known].name = folder.name
            folders[known].bookmark = bookmark
            chosenID = folders[known].id
        } else {
            folders.append(folder)
            locations[folder.id] = found.url
            chosenID = folder.id
        }
    }

    /// Forgets folders that nothing is saved in any more.
    func forget(except used: Set<UUID>) {
        let unused = folders.filter { !used.contains($0.id) && $0.id != chosenID }
        guard !unused.isEmpty else { return }
        folders.removeAll { folder in unused.contains { $0.id == folder.id } }
        for folder in unused { locations.removeValue(forKey: folder.id)?.stopAccessingSecurityScopedResource() }
    }

    // MARK: - Finding the folders

    /// Looks for the folders that weren't found yet. Files' providers can be slow to answer, so not on the main thread.
    func locate() {
        guard locating == nil else { return }
        let missing = folders.filter { locations[$0.id] == nil }
        guard !missing.isEmpty else { return }
        locating = Task {
            for folder in missing {
                guard let found = await Self.locate(folder) else { continue }
                // It may have been found, or forgotten, meanwhile.
                guard locations[folder.id] == nil, let index = folders.firstIndex(where: { $0.id == folder.id })
                else {
                    found.url.stopAccessingSecurityScopedResource()
                    continue
                }
                locations[folder.id] = found.url
                if folders[index].name != found.url.lastPathComponent {
                    folders[index].name = found.url.lastPathComponent
                }
                if let renewed = found.renewed { folders[index].bookmark = renewed }
            }
            locating = nil
        }
    }

    /// The folder for a download that is about to be saved, or nil if it can't be reached.
    func placeForSaving(in id: UUID) async -> SavePlace? {
        locate()
        await locating?.value
        guard let place = place(id) else { return nil }
        if await Self.isReachable(place.directory) { return place }
        // Deleted, or its drive was disconnected.
        locations.removeValue(forKey: id)?.stopAccessingSecurityScopedResource()
        return nil
    }

    private struct Found: Sendable {
        let url: URL
        /// A new bookmark, when iOS says that the old one is out of date.
        let renewed: Data?
    }

    /// Finds a folder and keeps access to it for as long as Wrath runs.
    @concurrent private static func locate(_ folder: Folder) async -> Found? {
        var outdated = false
        guard let url = try? URL(resolvingBookmarkData: folder.bookmark, bookmarkDataIsStale: &outdated) else {
            return nil
        }
        // False for a folder inside Wrath's own, which needs no permission.
        let accessing = url.startAccessingSecurityScopedResource()
        guard isUsable(url) else {
            if accessing { url.stopAccessingSecurityScopedResource() }
            return nil
        }
        return Found(url: url, renewed: outdated ? try? url.bookmarkData() : nil)
    }

    @concurrent private static func isReachable(_ url: URL) async -> Bool { isUsable(url) }

    /// A bookmark follows a deleted folder into Recently Deleted.
    nonisolated private static func isUsable(_ url: URL) -> Bool {
        !url.pathComponents.contains(".Trash") && (try? url.checkResourceIsReachable()) == true
    }

    @concurrent private static func bookmark(_ url: URL) async throws -> Data {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        return try url.bookmarkData()
    }

    private func save(_ folders: [Folder]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(folders), forKey: PreferenceKey.saveFolders)
    }
}
