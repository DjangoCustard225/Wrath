import Foundation

/// What a website says about one of its pages, in the oEmbed format that sites offer for showing previews.
/// It is a small file, and names the video, where the page itself often only names the website or the channel.
public struct PageInfo: Equatable, Sendable {
    public let title: String?
    public let author: String?
    /// Addresses of its picture, best first.
    public let pictures: [URL]

    private static let services = [
        (sites: ["youtube.com", "youtu.be", "youtube-nocookie.com"], address: "https://www.youtube.com/oembed"),
        (sites: ["tiktok.com"], address: "https://www.tiktok.com/oembed"),
        (sites: ["instagram.com"], address: "https://www.instagram.com/api/v1/oembed/"),
        (sites: ["reddit.com"], address: "https://www.reddit.com/oembed"),
        (sites: ["x.com", "twitter.com"], address: "https://publish.x.com/oembed"),
    ]

    /// Where the website of `link` answers questions about it, or nil if it isn't known to.
    public static func address(for link: URL) -> URL? {
        guard let host = link.host()?.lowercased(),
            let service = services.first(where: { host.isHost(in: $0.sites) }),
            var address = URLComponents(string: service.address)
        else { return nil }
        let page = YouTubeLink.videoID(link).map { "https://www.youtube.com/watch?v=" + $0 } ?? link.absoluteString
        address.queryItems = [URLQueryItem(name: "url", value: page), URLQueryItem(name: "format", value: "json")]
        return address.url
    }

    /// Reads the website's answer about `link`, or returns nil if it names nothing.
    public init?(answer: Data, about link: URL) {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let answer = try? decoder.decode(Answer.self, from: answer) else { return nil }
        title = (answer.title ?? answer.html.flatMap(Self.postText)).flatMap(Self.line)
        author = answer.authorName.flatMap(Self.line)
        guard title != nil || author != nil else { return nil }
        var pictures = [answer.thumbnailUrl].compactMap { $0.flatMap(URL.init(string:)) }
        if let video = YouTubeLink.videoID(link), let wide = URL(string: "https://i.ytimg.com/vi/\(video)/hq720.jpg") {
            // Larger and without black bars, but missing for some videos.
            pictures.insert(wide, at: 0)
        }
        self.pictures = pictures.filter { $0.scheme == "https" }
    }

    private struct Answer: Decodable {
        let title: String?
        let authorName: String?
        let thumbnailUrl: String?
        let html: String?
    }

    /// X has no titles, only the post as a piece of web page. Its links to its own pictures say nothing here.
    private static func postText(in html: String) -> String? {
        guard let post = html.firstMatch(of: #/<p[^>]*>(.*?)</p>/#.dotMatchesNewlines())?.1 else { return nil }
        var text = String(post).replacing(#/<br\s*/?>/#, with: " ").replacing(#/<[^>]+>/#, with: "")
        text = text.replacing(#/(https?://t\.co/|pic\.(twitter|x)\.com/)\S+/#, with: "")
        for (code, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
            text = text.replacing(code, with: character)
        }
        return text
    }

    /// `text` on one line of a sensible length, or nil if it has no words.
    private static func line(_ text: String) -> String? {
        let words = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? nil : String(words.prefix(300))
    }
}
