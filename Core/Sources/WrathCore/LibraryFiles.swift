import Foundation

public enum LibraryFileError: LocalizedError {
    case invalidName, collision, invalidFile
    public var errorDescription: String? {
        switch self {
        case .invalidName: "Enter a file name."
        case .collision: "A file with this name already exists. Choose another name."
        case .invalidFile: "This saved file is unavailable."
        }
    }
}

public struct StorageSnapshot: Sendable {
    public let savedBytes: Int64
    public let temporaryBytes: Int64
    public let cacheBytes: Int64
    public let availableBytes: Int64?
}

/// Library scans and maintenance run on this actor's executor.
public actor LibraryFiles {
    /// Folders inside Wrath's Application Support directory.
    public static let workingFolder = "Working"
    public static let extractorCacheFolder = "ExtractorCache"
    /// Local copies of saved downloads' thumbnails, which outlive the source's expiring image links.
    public static let artworkFolder = "Artwork"

    private let documents: URL
    private let support: URL
    public init(documents: URL, support: URL) {
        self.documents = documents
        self.support = support
    }

    /// Deletes what yt-dlp remembers between link checks.
    public static func clearExtractorCache(in support: URL) throws {
        let cache = support.appendingPathComponent(extractorCacheFolder, isDirectory: true)
        if FileManager.default.fileExists(atPath: cache.path) { try FileManager.default.removeItem(at: cache) }
    }

    /// Where the library keeps the thumbnail for one saved download.
    public static func artworkURL(for id: UUID, support: URL) -> URL {
        support.appendingPathComponent(artworkFolder, isDirectory: true)
            .appendingPathComponent(id.uuidString + ".jpg")
    }

    /// Removes saved thumbnails for downloads that are no longer in the library.
    public func pruneArtwork(keeping ids: Set<UUID>) {
        let folder = support.appendingPathComponent(Self.artworkFolder, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names {
            let stem = (name as NSString).deletingPathExtension
            if let id = UUID(uuidString: stem), ids.contains(id), name == stem + ".jpg" { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// Moves a finished download into `place`, under its title or the next free variation of it, and into its
    /// website's folder if one is named. Nothing is ever overwritten, and nothing is copied unless the folder is on
    /// another drive.
    /// - Parameters:
    ///   - gallery: The files in `staged`, when that is a gallery's folder.
    ///   - saved: Every download already in `place`. Each keeps its name, even while its file is elsewhere.
    public func publish(
        _ staged: URL, gallery: [GalleryFile]? = nil, title: String, website: String? = nil, in place: SavePlace,
        saved: [SavedFile] = []
    ) throws -> SavedFile {
        if let gallery { try Self.check(staged, holds: gallery) } else { try Self.checkMedia(staged) }
        let subfolder = try website.map { try Self.websiteFolder($0, in: place, saved: saved) }
        guard let folder = place.subfolder(subfolder) else { throw LibraryFileError.invalidName }
        // Media keeps its file extension; a gallery's folder has none.
        let base =
            LinkInput.filename(title: title, extension: gallery == nil ? staged.pathExtension : "mp4") as NSString
        do {
            let name = try Self.claimName(
                base.deletingPathExtension, extension: gallery == nil ? "." + base.pathExtension : "",
                reserved: saved.filter { $0.subfolder == subfolder }.map(\.name)
            ) { name in
                try FilePlacement.move(
                    staged, to: folder.directory.appendingPathComponent(name), isShared: place.isShared)
            }
            return SavedFile(subfolder: subfolder, name: name, gallery: gallery?.map(\.filename))
        } catch {
            if subfolder != nil { FilePlacement.removeIfEmpty(folder.directory) }
            throw error
        }
    }

    /// Finds or creates the folder for a website's downloads. A gallery of the same name isn't it.
    private static func websiteFolder(_ website: String, in place: SavePlace, saved: [SavedFile]) throws -> String {
        try claimName(website, reserved: saved.filter { $0.subfolder == nil }.map(\.name)) { name in
            guard let folder = place.subfolder(name)?.directory else { throw LibraryFileError.invalidName }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) {
                return isDirectory.boolValue
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            return true
        }
    }

    /// Offers `stem`, then "stem (2)" and so on, until `place` takes a name that no one else has.
    private static func claimName(
        _ stem: String, extension ext: String = "", reserved: [String], place: (String) throws -> Bool
    ) rethrows -> String {
        // Match case and canonical Unicode variants conservatively for iOS volumes.
        func key(_ name: String) -> String { name.precomposedStringWithCanonicalMapping.lowercased() }
        let reserved = Set(reserved.map(key))
        var number = 1
        while true {
            let name = (number == 1 ? stem : "\(stem) (\(number))") + ext
            if !reserved.contains(key(name)), try place(name) { return name }
            number += 1
        }
    }

    private static func checkMedia(_ staged: URL) throws {
        let values = try staged.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0 else {
            throw LibraryFileError.invalidFile
        }
    }

    /// Makes sure that a gallery's folder holds exactly `files`.
    private static func check(_ staged: URL, holds files: [GalleryFile]) throws {
        let values = try staged.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true,
            !files.isEmpty, files.count <= 200, files.allSatisfy(\.isValid),
            Set(files.map(\.filename)).count == files.count,
            Set(try FileManager.default.contentsOfDirectory(atPath: staged.path)) == Set(files.map(\.filename))
        else { throw LibraryFileError.invalidFile }
        for file in files {
            let info = try staged.appendingPathComponent(file.filename).resourceValues(
                forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                Int64(info.fileSize ?? 0) == file.bytes
            else { throw LibraryFileError.invalidFile }
        }
    }

    /// Where a saved download is, if it is still the file or the folder that Wrath put there.
    private func existing(_ file: SavedFile, in place: SavePlace) throws -> URL {
        guard let url = file.url(in: place) else { throw LibraryFileError.invalidFile }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey])
        guard file.gallery == nil ? values.isRegularFile == true : values.isDirectory == true,
            values.isSymbolicLink != true
        else { throw LibraryFileError.invalidFile }
        return url
    }

    /// What to offer for renaming: the title, as long as the file is named after it. A title can have characters that
    /// a file name can't.
    public static func editableName(of file: SavedFile, title: String) -> String {
        let stem = file.gallery == nil ? (file.name as NSString).deletingPathExtension : file.name
        return [180, 200].contains { LinkInput.cleanName(title, limit: $0) == stem } ? title : stem
    }

    /// Renames a saved download, which keeps its file extension. Returns its new name.
    public func rename(_ file: SavedFile, stem: String, in place: SavePlace) throws -> String {
        let source = try existing(file, in: place)
        let cleaned = LinkInput.cleanName(stem, limit: 200)
        guard !cleaned.isEmpty else { throw LibraryFileError.invalidName }
        let ext = file.gallery == nil ? (file.name as NSString).pathExtension : ""
        let name = cleaned + (ext.isEmpty ? "" : "." + ext)
        if name == file.name { return name }
        let destination = source.deletingLastPathComponent().appendingPathComponent(name)
        guard try FilePlacement.rename(source, to: destination, isShared: place.isShared) else {
            throw LibraryFileError.collision
        }
        return name
    }

    /// Deletes a saved download, and its website's folder once that is empty. One that is already gone is fine.
    public func delete(_ file: SavedFile, in place: SavePlace) throws {
        guard let url = file.url(in: place) else { throw LibraryFileError.invalidFile }
        try FilePlacement.coordinating(url, options: .forDeleting, isShared: place.isShared) { url in
            guard FilePlacement.isTaken(url) else { return }
            _ = try existing(file, in: place)
            guard let gallery = file.gallery else { return try FileManager.default.removeItem(at: url) }
            // Only what Wrath saved. Anything else in the folder is someone's own.
            for name in gallery where SavedFile.isPlain(name) {
                let picture = url.appendingPathComponent(name)
                if FilePlacement.isTaken(picture) { try FileManager.default.removeItem(at: picture) }
            }
            try? FileManager.default.removeItem(at: url.appendingPathComponent(".DS_Store"))
            FilePlacement.removeIfEmpty(url)
        }
        if file.subfolder != nil { FilePlacement.removeIfEmpty(url.deletingLastPathComponent()) }
    }

    /// Deletes what a cancelled download had just saved.
    public func discard(_ file: SavedFile, in place: SavePlace) { try? delete(file, in: place) }

    private func bytes(in directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        guard
            let files = FileManager.default.enumerator(
                at: directory, includingPropertiesForKeys: keys,
                options: [.skipsPackageDescendants])
        else { return 0 }
        var size: Int64 = 0
        for case let url as URL in files {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                values.isRegularFile == true, values.isSymbolicLink != true
            else { continue }
            size += Int64(values.fileSize ?? 0)
        }
        return size
    }
    public func storage(thumbnailBytes: Int64) -> StorageSnapshot {
        return StorageSnapshot(
            savedBytes: bytes(in: documents) + bytes(in: support.appendingPathComponent(Self.artworkFolder)),
            temporaryBytes: bytes(in: support.appendingPathComponent(Self.workingFolder)),
            cacheBytes: bytes(in: support.appendingPathComponent(Self.extractorCacheFolder)) + thumbnailBytes,
            availableBytes: availableBytes)
    }
    private var availableBytes: Int64? {
        #if canImport(Darwin)
            // As Settings counts it, with what iOS removes by itself when a download needs the room.
            // A URL remembers what it was asked before, so this is a new one.
            let values = try? URL(fileURLWithPath: documents.path).resourceValues(forKeys: [
                .volumeAvailableCapacityForImportantUsageKey
            ])
            if let bytes = values?.volumeAvailableCapacityForImportantUsage, bytes > 0 { return bytes }
        #endif
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: documents.path)
        return (attributes?[.systemFreeSize] as? NSNumber)?.int64Value
    }
}
