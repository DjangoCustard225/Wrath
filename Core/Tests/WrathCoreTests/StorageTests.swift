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

    @Test func publishesWithoutOverwriting() throws {
        let first = try LibraryFiles.publish(try staged("a.mp4"), to: documents, title: "Clip")
        let second = try LibraryFiles.publish(try staged("b.mp4"), to: documents, title: "Clip")
        let reserved = try LibraryFiles.publish(
            try staged("c.mp4"), to: documents, title: "Clip", reservedNames: ["CLIP (3).mp4"])
        #expect([first, second, reserved] == ["Clip.mp4", "Clip (2).mp4", "Clip (4).mp4"])
    }

    @Test func refusesEmptyFiles() throws {
        let empty = try staged("empty.mp4", contents: "")
        #expect(throws: LibraryFileError.invalidFile) { try LibraryFiles.publish(empty, to: documents, title: "x") }
    }

    @Test func renamesKeepingTheExtension() async throws {
        let files = LibraryFiles(documents: documents, support: root)
        let name = try LibraryFiles.publish(try staged("a.mp4"), to: documents, title: "Clip")
        #expect(try await files.rename(name, stem: " New: name ") == "New_ name.mp4")
        await #expect(throws: LibraryFileError.invalidName) { try await files.rename("New_ name.mp4", stem: " .. ") }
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

    @Test func deletesOnlyPlainNames() async throws {
        let files = LibraryFiles(documents: documents, support: root)
        let name = try LibraryFiles.publish(try staged("a.mp4"), to: documents, title: "Clip")
        let report = await files.delete([name, "../escape"])
        #expect(report.deleted == [name])
        #expect(report.failures.keys.contains("../escape"))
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
