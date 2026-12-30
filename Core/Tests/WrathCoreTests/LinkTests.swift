import Foundation
import Testing

@testable import WrathCore

@Suite struct LinkInputTests {
    @Test func acceptsPlainLinksAndAddsHTTPS() {
        #expect(LinkInput.parse("example.com/video")?.absoluteString == "https://example.com/video")
        #expect(LinkInput.parse("  https://youtu.be/abcdefghijk \n")?.host == "youtu.be")
    }

    @Test func rejectsUnsupportedSchemesAndCredentials() {
        #expect(LinkInput.parse("") == nil)
        #expect(LinkInput.parse("ftp://example.com/file") == nil)
        #expect(LinkInput.parse("https://user:secret@example.com/") == nil)
    }

    @Test func aWordIsNotALink() {
        for text in ["youtube", "hello", "one two", "localhost/video"] {
            #expect(LinkInput.parse(text) == nil && LinkInput.links(in: text).isEmpty, "\(text)")
        }
        // Written out in full, a computer at home can be called by one.
        #expect(LinkInput.parse("http://nas/video.mp4")?.absoluteString == "http://nas/video.mp4")
    }

    @Test func socialSitesAreAlwaysAskedSecurely() {
        #expect(LinkInput.parse("http://www.instagram.com/p/a/")?.absoluteString == "https://www.instagram.com/p/a/")
        #expect(LinkInput.parse("http://example.com/a")?.scheme == "http")
    }

    @Test func extractsASingleSocialLinkFromSharedText() {
        let shared = "Look at this https://www.instagram.com/p/abc123/."
        #expect(LinkInput.parse(shared)?.absoluteString == "https://www.instagram.com/p/abc123/")
        #expect(LinkInput.parse("New video! https://vm.tiktok.com/ZM1/")?.host() == "vm.tiktok.com")
        #expect(LinkInput.parse("Listen to A by B on #SoundCloud https://on.soundcloud.com/x")?.path() == "/x")
        #expect(LinkInput.parse("【标题】 https://b23.tv/abc")?.host() == "b23.tv")
    }

    @Test func ignoresUnrelatedOrAmbiguousLinksInText() {
        #expect(LinkInput.parse("see https://example.com/page please") == nil)
        #expect(LinkInput.parse("https://youtu.be/a and https://youtu.be/b") == nil)
    }

    @Test func findsEveryLinkInSharedText() {
        let text = "Watch https://vimeo.com/1, then (https://youtu.be/dQw4w9WgXcQ). Again: https://vimeo.com/1"
        #expect(
            LinkInput.links(in: text).map(\.absoluteString) == ["https://vimeo.com/1", "https://youtu.be/dQw4w9WgXcQ"])
        #expect(LinkInput.links(in: "vimeo.com/2").map(\.absoluteString) == ["https://vimeo.com/2"])
        #expect(LinkInput.links(in: "no links here").isEmpty)
        #expect(LinkInput.links(in: "https://user:pw@example.com/a and more").isEmpty)
    }

    @Test(arguments: [
        // One video or page under several addresses.
        (["https://www.youtube.com/watch?v=jNQXAC9IVRw", "https://m.youtube.com/watch?v=jNQXAC9IVRw&pp=0gcJ"], [0]),
        (["https://youtu.be/jNQXAC9IVRw?si=a", "https://www.youtube.com/shorts/jNQXAC9IVRw"], [0]),
        (["https://www.facebook.com/watch/?v=1", "http://m.facebook.com/watch?v=1"], [0]),
        (["https://twitter.com/a/status/1", "https://mobile.twitter.com/a/status/1/"], [0]),
        // Shared twice, by different people or from the site's other name.
        (["https://www.instagram.com/reel/A/?igsh=abc==", "https://www.instagram.com/reel/A/"], [0]),
        (["https://twitter.com/a/status/1?s=46&t=x", "https://x.com/a/status/1"], [0]),
        (["https://www.threads.net/@a/post/1?xmt=q", "https://www.threads.com/@a/post/1"], [0]),
        (["https://vimeo.com/1?utm_source=a&fbclid=2", "https://vimeo.com/1"], [0]),
        (["https://example.com/v?id=1&utm_source=a", "https://example.com/v?id=1"], [0]),
        (["https://example.com/v?id=1", "https://example.com/v?id=2"], [0, 1]),
        (
            ["https://www.reddit.com/r/a/comments/1/b/?utm_source=share&rdt=5", "https://reddit.com/r/a/comments/1/b"],
            [0]
        ),
        (["https://www.reddit.com/media?url=a.jpg", "https://www.reddit.com/media?url=b.jpg"], [0, 1]),
        // The one that names the playlist stays, in the first one's place.
        (
            [
                "https://www.youtube.com/watch?v=jNQXAC9IVRw", "https://vimeo.com/1",
                "https://m.youtube.com/watch?v=jNQXAC9IVRw&list=PL123",
            ], [2, 1]
        ),
        // Different pages.
        (["https://youtu.be/jNQXAC9IVRw", "https://youtu.be/dQw4w9WgXcQ"], [0, 1]),
        (["https://www.facebook.com/watch/?v=1", "https://www.facebook.com/watch/?v=2"], [0, 1]),
        (["https://example.com/a", "https://example.org/a", "https://example.com/A"], [0, 1, 2]),
        ([], []),
    ]) func sharedPagesAreListedOnce(texts: [String], kept: [Int]) throws {
        let links = try texts.map { try #require(URL(string: $0)) }
        #expect(LinkInput.withoutRepeats(links) == kept.map { links[$0] })
    }

    @Test func buildsSafeFilenames() {
        #expect(LinkInput.filename(title: "a/b:c?", extension: "mp4") == "a_b_c_.mp4")
        #expect(LinkInput.filename(title: "  ...  ", extension: "mp4") == "Download.mp4")
        #expect(LinkInput.filename(title: "Clip", extension: "exe") == "Clip.mkv")
        let long = LinkInput.filename(title: String(repeating: "é", count: 300), extension: "m4a")
        #expect(long.utf8.count <= 180 + ".m4a".utf8.count)
    }
}

@Suite struct YouTubeLinkTests {
    @Test(arguments: [
        "https://youtu.be/dQw4w9WgXcQ",
        "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
        "https://m.youtube.com/shorts/dQw4w9WgXcQ",
        "https://www.youtube-nocookie.com/embed/dQw4w9WgXcQ",
    ])
    func recognizesVideoLinks(_ link: String) throws {
        #expect(YouTubeLink.videoID(try #require(URL(string: link))) == "dQw4w9WgXcQ")
    }

    @Test(arguments: [
        "https://www.youtube.com/playlist?list=PL123",
        "https://youtube.com.evil.test/watch?v=dQw4w9WgXcQ",
        "https://youtu.be/short",
    ])
    func rejectsOtherLinks(_ link: String) throws {
        #expect(YouTubeLink.videoID(try #require(URL(string: link))) == nil)
    }

    @Test func tellsPlaylistsAndChannelsFromVideos() throws {
        func isCollection(_ link: String) throws -> Bool {
            YouTubeLink.isCollection(try #require(URL(string: link)))
        }
        for link in [
            "https://www.youtube.com/playlist?list=PL123", "https://music.youtube.com/watch?list=PL123",
            "https://m.youtube.com/@creator/videos", "https://www.youtube.com/channel/UC123",
        ] { #expect(try isCollection(link), "\(link)") }
        for link in [
            "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123", "https://vimeo.com/channels/staffpicks",
            "https://www.youtube.com/", "https://www.youtube.com/playlist?list=a%20b",
        ] { #expect(try !isCollection(link), "\(link)") }
    }

    @Test func findsThePlaylistAVideoWasOpenedFrom() throws {
        func playlist(_ link: String) throws -> String? {
            YouTubeLink.playlist(containing: try #require(URL(string: link)))?.absoluteString
        }
        let video = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        #expect(try playlist(video + "&list=PL123&index=4") == "https://www.youtube.com/playlist?list=PL123")
        // Mixes and personal lists have no page of their own.
        #expect(try playlist(video + "&list=RDdQw4w9WgXcQ") == nil)
        #expect(try playlist(video + "&list=WL") == nil)
        #expect(try playlist(video) == nil)
    }
}

@Suite struct WebsiteTests {
    private func site(_ link: String) throws -> Website? { Website(for: try #require(URL(string: link))) }

    @Test func matchesFirstPartyHostsOnly() throws {
        #expect(try site("https://old.reddit.com/r/a") == .reddit)
        #expect(try site("https://instagram.com.evil.test/p/a")?.id == "evil.test")
        #expect(try site("https://twitter.com/a/status/1")?.name == "X")
        #expect(try site("http://www.instagram.com/p/a") == nil)
    }

    @Test(arguments: [
        ("https://player.vimeo.com/video/1", "vimeo.com"), ("https://www.bbc.co.uk/iplayer", "bbc.co.uk"),
        ("https://A.B.example.test./x", "example.test"), ("https://co.uk/", "co.uk"),
    ])
    func findsTheWebsiteOfAnyLink(link: String, id: String) throws {
        guard let found = try site(link) else {
            #expect(id == "co.uk", "Only a bare ending has no website")
            return
        }
        #expect(found.id == id)
        // A saved sign-in finds its website again after a relaunch.
        #expect(Website(id: found.id) == found)
    }

    @Test func refusesAddressesWithoutADomain() throws {
        for link in ["https://192.168.1.4/video", "https://localhost/video", "https://[::1]/video"] {
            #expect(try site(link) == nil, "\(link)")
        }
        #expect(Website(id: "www.vimeo.com") == nil && Website(id: "") == nil)
        #expect(
            Website(typed: try #require(URL(string: "http://nebula.tv")))?.loginURL.absoluteString
                == "https://nebula.tv/")
    }

    @Test func cookieDomainsFollowTheWebsite() {
        #expect(Website.reddit.owns(".reddit.com") && Website.reddit.owns("www.reddit.com"))
        #expect(!Website.reddit.owns(".accounts.google.com"))
    }

    @Test func namesWebsitesWithoutTheirWWW() throws {
        #expect(try #require(URL(string: "https://www.reddit.com/r/x")).siteName == "reddit.com")
        #expect(try #require(URL(string: "https://m.youtube.com/watch")).siteName == "m.youtube.com")
    }
}

struct PageInfoTests {
    private func info(_ answer: String, _ link: String) throws -> PageInfo? {
        PageInfo(answer: Data(answer.utf8), about: try #require(URL(string: link)))
    }

    @Test func asksTheRightWebsite() throws {
        func address(_ link: String) throws -> String? {
            PageInfo.address(for: try #require(URL(string: link)))?.absoluteString
        }
        #expect(
            try address("https://m.youtube.com/watch?v=jNQXAC9IVRw&pp=0gcJ")
                == "https://www.youtube.com/oembed?url=https://www.youtube.com/watch?v%3DjNQXAC9IVRw&format=json")
        #expect(try address("https://youtu.be/jNQXAC9IVRw?si=a")?.contains("v%3DjNQXAC9IVRw&format") == true)
        #expect(
            try address("https://www.instagram.com/p/CUbHfhpswxt/?a=1&b=2")
                == "https://www.instagram.com/api/v1/oembed/?url=https://www.instagram.com/p/CUbHfhpswxt/?a%3D1%26b%3D2&format=json"
        )
        #expect(try address("https://twitter.com/a/status/1")?.hasPrefix("https://publish.x.com/") == true)
        #expect(try address("https://example.com/video") == nil)
        #expect(try address("https://notyoutube.com/watch?v=jNQXAC9IVRw") == nil)
    }

    @Test func readsTitleAuthorAndPicture() throws {
        let video = try #require(
            try info(
                #"{"title":"Me at the zoo","author_name":"jawed","thumbnail_url":"https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg"}"#,
                "https://youtu.be/jNQXAC9IVRw"))
        #expect(video.title == "Me at the zoo" && video.author == "jawed")
        #expect(video.pictures.map(\.lastPathComponent) == ["hq720.jpg", "hqdefault.jpg"])
        let caption = try #require(
            try info(
                #"{"title":"First line\n\n#tag","author_name":"a","thumbnail_url":"http://example.com/a.jpg"}"#,
                "https://www.instagram.com/p/1/"))
        #expect(caption.title == "First line #tag" && caption.pictures.isEmpty)
    }

    @Test func readsAPostOnX() throws {
        let post = try #require(
            try info(
                #"{"author_name":"Interior","html":"<blockquote class=\"t\"><p lang=\"en\">Don&#39;t miss &amp;lt; <a href=\"https://x.com/a\">@Parks</a>.<br>Now <a href=\"http://t.co/Yu\">pic.twitter.com/Yu</a></p>&mdash; Interior</blockquote>"}"#,
                "https://x.com/Interior/status/1"))
        #expect(post.title == "Don't miss &lt; @Parks. Now" && post.author == "Interior")
        let picture = try #require(
            try info(
                #"{"author_name":"A","html":"<p><a href=\"x\">pic.twitter.com/Yu</a></p>"}"#, "https://x.com/a/status/1"
            ))
        #expect(picture.title == nil && picture.author == "A")
    }

    @Test(arguments: ["", "Not Found", "[]", "{}", #"{"title":"  "}"#, #"{"title":5}"#])
    func ignoresAnswersWithoutNames(answer: String) throws {
        #expect(try info(answer, "https://youtu.be/jNQXAC9IVRw") == nil)
    }
}
