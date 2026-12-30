import Foundation
import Testing

@testable import WrathCore

@Suite struct WebsiteCookiesTests {
    private let now = Date(timeIntervalSince1970: 1_000)

    private func cookie(
        domain: String = ".reddit.com", name: String = "session", value: String = "abc", expires: Date? = nil,
        httpOnly: Bool = false
    ) -> BrowserCookie {
        BrowserCookie(
            domain: domain, path: "/", name: name, value: value, expires: expires, secure: true, httpOnly: httpOnly)
    }

    @Test func exportsOnlyFirstPartyCookies() throws {
        let cookies = try WebsiteCookies(
            browserCookies: [
                cookie(httpOnly: true),
                cookie(domain: ".google.com", name: "SID"),
                cookie(name: "old", expires: Date(timeIntervalSince1970: 10)),
            ], site: .reddit, now: now)
        #expect(cookies.count == 1)
        #expect(
            cookies.contents == "# Netscape HTTP Cookie File\n#HttpOnly_.reddit.com\tTRUE\t/\tTRUE\t0\tsession\tabc\n")
    }

    @Test func skipsValuesThatCannotBeExportedSafely() throws {
        let cookies = try WebsiteCookies(
            browserCookies: [cookie(), cookie(name: "bad", value: "a;b")], site: .reddit, now: now)
        #expect(cookies.count == 1)
    }

    @Test func requiresAtLeastOneCookie() {
        #expect(throws: WebsiteCookiesError.noCookies) {
            try WebsiteCookies(browserCookies: [cookie(domain: ".google.com")], site: .reddit, now: now)
        }
    }

    @Test func dropsCookiesThatHaveExpired() throws {
        let cookies = try WebsiteCookies(
            browserCookies: [
                cookie(name: "past", expires: now), cookie(name: "later", expires: now.addingTimeInterval(60.5)),
            ], site: .reddit, now: now)
        #expect(cookies.count == 1 && cookies.contents.hasSuffix("\t1060\tlater\tabc\n"))
    }

    @Test func importsOnlyThisWebsiteFromACookiesFile() throws {
        let file = """
            # Netscape HTTP Cookie File\r
            #HttpOnly_.vimeo.com\tTRUE\t/\tTRUE\t2000.5\tsession\tabc\r
            player.vimeo.com\tFALSE\t/\tFALSE\t0\tplain\t\r
            vimeo.com\tTRUE\t/\tTRUE\t0\tnodot\tx\r
            .bank.test\tTRUE\t/\tTRUE\t0\tsecret\tdo-not-keep\r
            """
        let site = try #require(Website(id: "vimeo.com"))
        let cookies = try WebsiteCookies(browserCookies: BrowserCookie.reading(file), site: site, now: now)
        #expect(
            cookies.contents == """
                # Netscape HTTP Cookie File
                #HttpOnly_.vimeo.com\tTRUE\t/\tTRUE\t2000\tsession\tabc
                player.vimeo.com\tFALSE\t/\tFALSE\t0\tplain\t
                .vimeo.com\tTRUE\t/\tTRUE\t0\tnodot\tx

                """)
        #expect(throws: WebsiteCookiesError.notACookieFile) { try BrowserCookie.reading("[{\"name\": \"json\"}]") }
    }

    @Test func opensSignInsSavedByEarlierBuilds() throws {
        let saved = Data(##"{"contents": "# Netscape HTTP Cookie File\n", "count": 2}"##.utf8)
        let cookies = try JSONDecoder().decode(WebsiteCookies.self, from: saved)
        #expect(cookies.count == 2 && cookies.userAgent == nil)
    }

    @Test func refusesASessionTooLargeToSend() {
        let large = cookie(value: String(repeating: "a", count: 512 * 1024))
        #expect(throws: WebsiteCookiesError.tooLarge) {
            try WebsiteCookies(browserCookies: [large], site: .reddit, now: now)
        }
    }
}

@Suite struct HTTPUserAgentTests {
    @Test func validatesUserAgents() {
        #expect(HTTPUserAgent.validated("  Mozilla/5.0  ") == "Mozilla/5.0")
        #expect(HTTPUserAgent.validated("") == nil)
        #expect(HTTPUserAgent.validated("a\nb") == nil)
    }
}

@Suite struct LibraryFilesTests {
    private let root: URL
    private let documents: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        documents = root.appendingPathComponent("Documents", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    }

    private func staged(_ name: String, contents: String = "media") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    private var files: LibraryFiles { LibraryFiles(documents: documents, support: root) }
    private var place: SavePlace { SavePlace(directory: documents) }
    private var contents: [String] {
        (FileManager.default.enumerator(atPath: documents.path)?.compactMap { $0 as? String } ?? []).sorted()
    }

    /// A downloaded gallery that is ready to be saved.
    private func stagedGallery(_ names: [String] = ["001.jpg", "002.mp4"]) throws -> (URL, [GalleryFile]) {
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        return (folder, names.map { GalleryFile(filename: $0, bytes: Int64($0.utf8.count)) })
    }

    @Test func publishesWithoutOverwriting() async throws {
        let first = try await files.publish(try staged("a.mp4"), title: "Clip", in: place)
        let second = try await files.publish(try staged("b.mp4", contents: "two"), title: "Clip", in: place)
        let reserved = try await files.publish(
            try staged("c.mp4"), title: "Clip", in: place, saved: [SavedFile(name: "CLIP (3).mp4")])
        #expect([first, second, reserved].map(\.name) == ["Clip.mp4", "Clip (2).mp4", "Clip (4).mp4"])
        #expect(try Data(contentsOf: try #require(first.url(in: place))) == Data("media".utf8))
        // Moved rather than copied.
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("a.mp4").path))
    }

    @Test func refusesEmptyFiles() async throws {
        let empty = try staged("empty.mp4", contents: "")
        await #expect(throws: LibraryFileError.invalidFile) {
            try await files.publish(empty, title: "x", website: "YouTube", in: place)
        }
        #expect(contents.isEmpty)
    }

    @Test func savesAndDeletesAGallery() async throws {
        let (folder, listed) = try stagedGallery()
        let saved = try await files.publish(folder, gallery: listed, title: "Trip 1.5", in: place)
        #expect(saved == SavedFile(name: "Trip 1.5", gallery: ["001.jpg", "002.mp4"]))
        let (again, _) = try stagedGallery()
        #expect(try await files.publish(again, gallery: listed, title: "Trip 1.5", in: place).name == "Trip 1.5 (2)")
        // A file someone added stays, and so does the folder around it.
        try Data("mine".utf8).write(to: documents.appendingPathComponent("Trip 1.5/notes.txt"))
        try await files.delete(saved, in: place)
        try await files.delete(SavedFile(name: "Trip 1.5 (2)", gallery: saved.gallery), in: place)
        #expect(contents == ["Trip 1.5", "Trip 1.5/notes.txt"])
    }

    @Test func refusesAGalleryThatIsNotAsListed() async throws {
        let (folder, listed) = try stagedGallery()
        try Data("extra".utf8).write(to: folder.appendingPathComponent("page.html"))
        await #expect(throws: LibraryFileError.invalidFile) {
            try await files.publish(folder, gallery: listed, title: "Trip", in: place)
        }
        #expect(contents.isEmpty)
    }

    @Test func sortsByWebsite() async throws {
        let one = try await files.publish(try staged("a.mp4"), title: "Clip", website: "YouTube", in: place)
        // The same title may be used in another website's folder, or in none.
        let two = try await files.publish(
            try staged("b.mp4"), title: "Clip", website: "vimeo.com", in: place, saved: [one])
        let three = try await files.publish(
            try staged("c.mp4"), title: "Clip", website: "YouTube", in: place, saved: [one, two])
        #expect(contents == ["YouTube", "YouTube/Clip (2).mp4", "YouTube/Clip.mp4", "vimeo.com", "vimeo.com/Clip.mp4"])
        #expect(try await files.rename(three, stem: "Other", in: place) == "Other.mp4")
        // An empty folder goes with its last download.
        for file in [one, two] { try await files.delete(file, in: place) }
        #expect(contents == ["YouTube", "YouTube/Other.mp4"])
    }

    @Test func keepsAWebsitesDownloadsOutOfAGallery() async throws {
        let (folder, listed) = try stagedGallery()
        let gallery = try await files.publish(folder, gallery: listed, title: "Reddit", in: place)
        let clip = try await files.publish(
            try staged("a.mp4"), title: "Clip", website: "Reddit", in: place, saved: [gallery])
        #expect(clip.subfolder == "Reddit (2)")
        try await files.delete(gallery, in: place)
        #expect(contents == ["Reddit (2)", "Reddit (2)/Clip.mp4"])
    }

    @Test func copiesToAnotherDrive() async throws {
        let source = try staged("a.mp4", contents: String(repeating: "x", count: 9_000_000))
        let destination = documents.appendingPathComponent("a.mp4")
        #expect(try FilePlacement.copy(source, to: destination))
        #expect(try Data(contentsOf: destination).count == 9_000_000)
        #expect(contents == ["a.mp4"] && !FileManager.default.fileExists(atPath: source.path))
        #expect(try !FilePlacement.copy(try staged("a.mp4"), to: destination))
        let (folder, _) = try stagedGallery()
        #expect(try FilePlacement.copy(folder, to: documents.appendingPathComponent("Trip")))
        #expect(contents == ["Trip", "Trip/001.jpg", "Trip/002.mp4", "a.mp4"])
    }

    @Test func aCancelledCopyLeavesNothing() async throws {
        let source = try staged("a.mp4")
        let destination = documents.appendingPathComponent("a.mp4")
        let copying = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try FilePlacement.copy(source, to: destination)
        }
        await #expect(throws: CancellationError.self) { try await copying.value }
        #expect(contents.isEmpty && FileManager.default.fileExists(atPath: source.path))
    }

    @Test func renamesKeepingTheExtension() async throws {
        let file = try await files.publish(try staged("a.mp4"), title: "Clip", in: place)
        #expect(try await files.rename(file, stem: " New: name ", in: place) == "New_ name.mp4")
        let renamed = SavedFile(name: "New_ name.mp4")
        // The title keeps what a file name can't have, unless the file is called something else.
        #expect(LibraryFiles.editableName(of: renamed, title: "New: name") == "New: name")
        #expect(
            LibraryFiles.editableName(of: SavedFile(name: "New_ name (2).mp4"), title: "New: name") == "New_ name (2)")
        #expect(
            LibraryFiles.editableName(of: SavedFile(name: "Trip 1.5", gallery: []), title: "Trip 1.5") == "Trip 1.5")
        await #expect(throws: LibraryFileError.invalidName) {
            try await files.rename(renamed, stem: " .. ", in: place)
        }
        _ = try await files.publish(try staged("b.mp4"), title: "Taken", in: place)
        await #expect(throws: LibraryFileError.collision) {
            try await files.rename(renamed, stem: "Taken", in: place)
        }
        #expect(contents == ["New_ name.mp4", "Taken.mp4"])
    }

    @Test func prunesArtworkForRemovedDownloads() async throws {
        let files = LibraryFiles(documents: documents, support: root)
        let kept = UUID()
        let removed = UUID()
        let folder = root.appendingPathComponent(LibraryFiles.artworkFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for url in [
            LibraryFiles.artworkURL(for: kept, support: root), LibraryFiles.artworkURL(for: removed, support: root),
            folder.appendingPathComponent("stray.txt"),
        ] {
            try Data("jpeg".utf8).write(to: url)
        }
        #expect(await files.storage(thumbnailBytes: 0).savedBytes == 12)
        await files.pruneArtwork(keeping: [kept])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [kept.uuidString + ".jpg"])
    }

    @Test func deletesOnlyWhatItSaved() async throws {
        let file = try await files.publish(try staged("a.mp4"), title: "Clip", in: place)
        _ = try staged("escape.mp4")
        for other in [
            SavedFile(name: "../escape.mp4"), SavedFile(name: ".."), SavedFile(subfolder: "..", name: "escape.mp4"),
            SavedFile(subfolder: "a/../..", name: "escape.mp4"), SavedFile(name: "Clip.mp4", gallery: ["001.jpg"]),
        ] {
            await #expect(throws: LibraryFileError.invalidFile) { try await files.delete(other, in: place) }
        }
        #expect(contents == ["Clip.mp4"] && FileManager.default.fileExists(atPath: root.path + "/escape.mp4"))
        try await files.delete(file, in: place)
        // Already gone, as after deleting it in Files.
        try await files.delete(file, in: place)
        #expect(contents.isEmpty)
    }

    @Test func namesWebsiteFolders() throws {
        func folder(_ link: String) throws -> String {
            DownloadJob(url: try #require(URL(string: link)), kind: .video, quality: .best).websiteFolder
        }
        #expect(try folder("https://youtu.be/jNQXAC9IVRw") == "YouTube")
        #expect(try folder("https://player.example.co.uk/1") == "example.co.uk")
        #expect(try folder("http://www.example.com/1") == "example.com")
    }

    @Test func opensRecordsWithoutAFolder() throws {
        let job = DownloadJob(url: try #require(URL(string: "https://a.test/1")), kind: .video, quality: .best)
        var record = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(job)) as? [String: Any])
        record["folder"] = nil
        record["subfolder"] = nil
        let old = try JSONDecoder().decode(DownloadJob.self, from: JSONSerialization.data(withJSONObject: record))
        #expect(old.folder == nil && old.subfolder == nil)
    }
}

@Suite struct DownloadPauseControlTests {
    @Test func waitsWhilePausedAndResumes() async throws {
        let control = DownloadPauseControl()
        control.setPaused(true)
        let waiter = Task { try await control.wait() }
        try await Task.sleep(for: .milliseconds(20))
        control.setPaused(false)
        try await waiter.value
    }

    @Test func cancellationReleasesAWaiter() async throws {
        let control = DownloadPauseControl()
        control.setPaused(true)
        let waiter = Task { try await control.wait() }
        try await Task.sleep(for: .milliseconds(20))
        waiter.cancel()
        await #expect(throws: CancellationError.self) { try await waiter.value }
    }
}

@MainActor @Suite struct LinkInspectorTests {
    private let url = URL(string: "https://example.com/video")!

    @Test func keepsTheResultForTheSameRequest() async {
        let calls = Counter()
        let inspector = LinkInspector(debounce: .zero) { _ in
            await calls.increment()
            return CodecAvailability(choices: [])
        }
        await inspector.inspect(url)
        await inspector.inspect(url)
        #expect(await calls.value == 1)
        #expect(inspector.availability != nil)
        inspector.revision += 1
        await inspector.inspect(url)
        #expect(await calls.value == 2)
    }

    @Test func reportsErrors() async {
        let inspector = LinkInspector(debounce: .zero) { _ in throw CocoaError(.fileReadNoSuchFile) }
        await inspector.inspect(url)
        #expect(inspector.error != nil)
        #expect(!inspector.loading)
    }

    @Test func skipsTheTypingPauseForCompleteLinks() async {
        let inspector = LinkInspector(debounce: .seconds(5)) { _ in CodecAvailability(choices: []) }
        let started = ContinuousClock.now
        await inspector.inspect(url, immediately: true)
        #expect(inspector.availability != nil)
        #expect(ContinuousClock.now - started < .seconds(1))
    }

    @Test func timesOutSlowInspections() async {
        let inspector = LinkInspector(debounce: .zero, timeout: .milliseconds(30)) { _ in
            try await Task.sleep(for: .seconds(5))
            return CodecAvailability(choices: [])
        }
        await inspector.inspect(url)
        #expect(inspector.error == "Checking this link took too long. Retry to read its available formats.")
    }
}

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}
