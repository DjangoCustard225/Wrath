import Foundation

#if canImport(Darwin)
    import Darwin
#endif

/// A folder that downloads are saved in.
public struct SavePlace: Equatable, Sendable {
    public let directory: URL
    /// Outside Wrath, such as in iCloud Drive, where others must be told about changes.
    public let isShared: Bool

    public init(directory: URL, isShared: Bool = false) {
        self.directory = directory
        self.isShared = isShared
    }

    /// The folder in here for one website's downloads. Nil for a name that could lead elsewhere.
    public func subfolder(_ name: String?) -> SavePlace? {
        guard let name else { return self }
        guard SavedFile.isPlain(name) else { return nil }
        return SavePlace(directory: directory.appendingPathComponent(name, isDirectory: true), isShared: isShared)
    }
}

/// The name of a finished download, and of the website's folder that it is in, if any.
public struct SavedFile: Hashable, Sendable {
    public let subfolder: String?
    public let name: String
    /// A gallery's files, which are in a folder of their own.
    public let gallery: [String]?

    public init(subfolder: String? = nil, name: String, gallery: [String]? = nil) {
        self.subfolder = subfolder
        self.name = name
        self.gallery = gallery
    }

    /// Whether `name` stays in its folder, rather than leading to another.
    static func isPlain(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && name == (name as NSString).lastPathComponent
    }

    /// Where it is, refusing names that could point elsewhere.
    public func url(in place: SavePlace) -> URL? {
        guard Self.isPlain(name) else { return nil }
        return place.subfolder(subfolder)?.directory.appendingPathComponent(name, isDirectory: gallery != nil)
    }
}

extension DownloadJob {
    public var savedFile: SavedFile? {
        filename.map {
            SavedFile(
                subfolder: subfolder, name: $0,
                gallery: kind == .images ? (galleryFiles ?? []).filter(\.isValid).map(\.filename) : nil)
        }
    }

    /// What to call the folder for its website's downloads: "YouTube", or "example.com" for one Wrath has no name for.
    public var websiteFolder: String {
        let name = Website(for: sourceURL)?.name ?? sourceURL.siteName ?? ""
        let cleaned = LinkInput.cleanName(name, limit: 100)
        return cleaned.isEmpty ? "Other" : cleaned
    }
}

/// Moves finished downloads into place. Nothing here ever replaces a file.
enum FilePlacement {
    /// Moves `staged` to `destination`. Returns false, and leaves it, when that name is taken.
    static func move(_ staged: URL, to destination: URL, isShared: Bool) throws -> Bool {
        try coordinating(destination, options: [], isShared: isShared) { try moveUncoordinated(staged, to: $0) }
    }

    private static func moveUncoordinated(_ staged: URL, to destination: URL) throws -> Bool {
        #if canImport(Darwin)
            // Unlike ordinary rename(), this can't replace even an empty folder that appeared a moment ago.
            if renamex_np(staged.path, destination.path, UInt32(RENAME_EXCL)) == 0 { return true }
            switch errno {
            case EEXIST, ENOTEMPTY: return false
            // Another drive, or one that has no exclusive rename.
            case EXDEV, ENOTSUP, EINVAL, EPERM, EACCES: return try copy(staged, to: destination)
            default: throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        #else
            return try rename(staged, to: destination)
        #endif
    }

    private static func rename(_ source: URL, to destination: URL) throws -> Bool {
        guard !isTaken(destination) else { return false }
        do { try FileManager.default.moveItem(at: source, to: destination) } catch let error as CocoaError
            where error.code == .fileWriteFileExists
        { return false }
        return true
    }

    /// Whether anything has this name, including a link that leads nowhere.
    static func isTaken(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    /// Copies `staged` to another drive under a hidden name, so nobody finds half a file, then gives it its own.
    /// Stops soon after the download is cancelled.
    static func copy(_ staged: URL, to destination: URL) throws -> Bool {
        guard !isTaken(destination) else { return false }
        let manager = FileManager.default
        let partial = destination.deletingLastPathComponent().appendingPathComponent(".wrath-" + UUID().uuidString)
        defer { try? manager.removeItem(at: partial) }
        if try staged.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
            try manager.createDirectory(at: partial, withIntermediateDirectories: false)
            for name in try manager.contentsOfDirectory(atPath: staged.path) {
                try copyContents(of: staged.appendingPathComponent(name), to: partial.appendingPathComponent(name))
            }
        } else {
            try copyContents(of: staged, to: partial)
        }
        guard try rename(partial, to: destination) else { return false }
        try? manager.removeItem(at: staged)
        return true
    }

    private static func copyContents(of source: URL, to destination: URL) throws {
        try Data().write(to: destination, options: .withoutOverwriting)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        while let data = try input.read(upToCount: 4 * 1024 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            try output.write(contentsOf: data)
        }
        // A drive may be unplugged right after.
        try output.synchronize()
    }

    /// Removes `folder` if nothing is left in it.
    static func removeIfEmpty(_ folder: URL) { rmdir(folder.path) }

    // MARK: - Taking turns with iCloud and other apps

    #if canImport(Darwin)
        typealias Options = NSFileCoordinator.WritingOptions
    #else
        struct Options: OptionSet {
            let rawValue: Int
            static let forDeleting = Options(rawValue: 1)
        }
    #endif

    static func coordinating<Result>(
        _ url: URL, options: Options, isShared: Bool, _ change: (URL) throws -> Result
    ) throws -> Result {
        #if canImport(Darwin)
            guard isShared else { return try change(url) }
            var failure: NSError?
            var result: Swift.Result<Result, any Error>?
            NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &failure) { url in
                result = Swift.Result { try change(url) }
            }
            if let failure { throw failure }
            guard let result else { throw LibraryFileError.invalidFile }
            return try result.get()
        #else
            return try change(url)
        #endif
    }

    /// Renames a finished download. Returns false when the new name is taken.
    static func rename(_ source: URL, to destination: URL, isShared: Bool) throws -> Bool {
        #if canImport(Darwin)
            guard isShared else { return try moveUncoordinated(source, to: destination) }
            let coordinator = NSFileCoordinator()
            var failure: NSError?
            var result: Swift.Result<Bool, any Error>?
            coordinator.coordinate(
                writingItemAt: source, options: .forMoving, writingItemAt: destination, options: [], error: &failure
            ) { source, destination in
                result = Swift.Result {
                    let moved = try moveUncoordinated(source, to: destination)
                    if moved { coordinator.item(at: source, didMoveTo: destination) }
                    return moved
                }
            }
            if let failure { throw failure }
            guard let result else { throw LibraryFileError.invalidFile }
            return try result.get()
        #else
            return try moveUncoordinated(source, to: destination)
        #endif
    }
}
