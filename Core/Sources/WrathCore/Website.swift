import Foundation

/// A website Wrath can keep a sign-in for. Its domains are matched exactly or as a parent of a subdomain: a deceptive
/// host such as instagram.com.evil.test must never be allowed to use a saved sign-in.
public struct Website: Hashable, Identifiable, Sendable {
    /// Names the saved sign-in, so it must never change: a short name for the first two sites, else the domain.
    public let id: String
    public let name: String
    /// The site's domain first, then others that lead to the same site.
    public let domains: [String]
    /// Where signing in starts.
    public let loginURL: URL

    private init(id: String? = nil, _ name: String, _ domains: [String], login: String = "/") {
        self.id = id ?? domains[0]
        self.name = name
        self.domains = domains
        loginURL = URL(string: "https://" + domains[0] + login)!
    }

    public static let instagram = Website(
        id: "instagram", "Instagram", ["instagram.com", "instagr.am"], login: "/accounts/login/")
    public static let reddit = Website(id: "reddit", "Reddit", ["reddit.com", "redd.it"], login: "/login/")
    public static let youTube = Website("YouTube", ["youtube.com", "youtu.be"], login: "/signin")
    /// Listed in Settings before they have a sign-in, because many of their links need one.
    public static let featured = [instagram, reddit]
    private static let known =
        featured + [
            youTube,
            Website("X", ["x.com", "twitter.com", "t.co"], login: "/i/flow/login"),
            Website("Facebook", ["facebook.com", "fb.com", "fb.watch"], login: "/login/"),
            Website("TikTok", ["tiktok.com"], login: "/login"),
            Website("Vimeo", ["vimeo.com"], login: "/log_in"),
            Website("Patreon", ["patreon.com"], login: "/login"),
            Website("Twitch", ["twitch.tv"], login: "/login"),
        ]

    /// The website of an https link. Sign-ins are never used over an unprotected connection.
    public init?(for url: URL) {
        guard url.scheme?.lowercased() == "https",
            let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
            let domain = Self.domain(of: host)
        else { return nil }
        self = Self.known.first { host.isHost(in: $0.domains) } ?? Website(domain, [domain])
    }

    /// The website at an address someone typed, which may say http.
    public init?(typed url: URL) {
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        parts?.scheme = "https"
        guard let site = parts?.url.flatMap(Website.init(for:)) else { return nil }
        self = site
    }

    /// The website of a saved sign-in.
    public init?(id: String) {
        if let site = Self.known.first(where: { $0.id == id }) {
            self = site
        } else if let url = URL(string: "https://" + id), let site = Website(for: url), site.id == id {
            self = site
        } else {
            return nil
        }
    }

    /// The part of a host that a whole site shares: "vimeo.com" for player.vimeo.com, "bbc.co.uk" for www.bbc.co.uk.
    /// Cookies still go only to the hosts they name, so an unusual ending can't send them to somebody else.
    private static func domain(of host: String) -> String? {
        guard host.utf8.count <= 253,
            host.utf8.allSatisfy({ byte in
                (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 46
            })
        else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, !labels.contains(where: \.isEmpty), let ending = labels.last,
            ending.contains(where: \.isLetter)
        else { return nil }
        let shared: Set<Substring> = ["co", "com", "net", "org", "edu", "gov", "ac", "or", "ne", "go", "gob"]
        let length = ending.count == 2 && shared.contains(labels[labels.count - 2]) ? 3 : 2
        guard labels.count >= length else { return nil }
        return labels.suffix(length).joined(separator: ".")
    }

    /// Whether a web page's host, or a cookie's domain with its leading dot, belongs to this website.
    public func owns(_ domain: String) -> Bool {
        let host = domain.lowercased()
        return (host.hasPrefix(".") ? String(host.dropFirst()) : host).isHost(in: domains)
    }
}

extension String {
    /// Whether this lowercase host is one of `domains` or a subdomain of one.
    func isHost(in domains: [String]) -> Bool {
        domains.contains { self == $0 || hasSuffix("." + $0) }
    }
}

public enum WebsiteCookiesError: LocalizedError {
    case tooLarge, noCookies, notACookieFile
    public var errorDescription: String? {
        switch self {
        case .tooLarge: "This cookie session is too large. Clear the website session and sign in again."
        case .noCookies: "No unexpired cookies for this website were found."
        case .notACookieFile: "This isn’t a cookies.txt file. Export the cookies in Netscape format."
        }
    }
}

/// A platform-neutral snapshot of a browser cookie. The iOS WebKit adapter creates
/// these records; keeping the export logic here makes it possible to test without WebKit.
public struct BrowserCookie: Sendable {
    public let domain: String
    public let path: String
    public let name: String
    public let value: String
    public let expires: Date?
    public let secure: Bool
    public let httpOnly: Bool

    public init(
        domain: String, path: String, name: String, value: String,
        expires: Date?, secure: Bool, httpOnly: Bool
    ) {
        self.domain = domain
        self.path = path
        self.name = name
        self.value = value
        self.expires = expires
        self.secure = secure
        self.httpOnly = httpOnly
    }

    /// The cookies of a cookies.txt file, as browsers' export tools and yt-dlp write them.
    public static func reading(_ text: String) throws -> [BrowserCookie] {
        let marker = "#HttpOnly_"
        let cookies = text.split(whereSeparator: \.isNewline).compactMap { line -> BrowserCookie? in
            let httpOnly = line.hasPrefix(marker)
            guard httpOnly || !line.hasPrefix("#") else { return nil }
            let fields = (httpOnly ? line.dropFirst(marker.count) : line)
                .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            // Some tools write fractions of a second.
            guard fields.count == 7, let expiry = Double(fields[4].isEmpty ? "0" : fields[4]) else { return nil }
            // The second column decides whether subdomains get the cookie; the dot says the same.
            let host = fields[0].hasPrefix(".") ? String(fields[0].dropFirst()) : fields[0]
            return BrowserCookie(
                domain: (fields[1] == "TRUE" ? "." : "") + host, path: fields[2], name: fields[5], value: fields[6],
                expires: expiry > 0 ? Date(timeIntervalSince1970: expiry) : nil, secure: fields[3] == "TRUE",
                httpOnly: httpOnly)
        }
        guard !cookies.isEmpty else { throw WebsiteCookiesError.notACookieFile }
        return cookies
    }
}

/// One website's saved sign-in, as the Netscape cookie text yt-dlp reads.
public struct WebsiteCookies: Codable, Sendable {
    public static let maximumBytes = 512 * 1024
    public let contents: String
    public let count: Int
    /// The browser that signed in. Sign-ins from before this was saved here don't have it.
    public let userAgent: String?

    /// Keeps only first-party, unexpired cookies. Preserves HttpOnly, session-cookie and Secure semantics,
    /// and never includes cookies from login-provider redirects or other sites.
    public init(
        browserCookies: [BrowserCookie], site: Website, userAgent: String? = nil, now: Date = Date()
    ) throws {
        let rows = browserCookies.compactMap { Self.row(for: $0, site: site, now: now) }
        guard !rows.isEmpty else { throw WebsiteCookiesError.noCookies }
        contents = "# Netscape HTTP Cookie File\n" + rows.joined(separator: "\n") + "\n"
        count = rows.count
        self.userAgent = userAgent.flatMap(HTTPUserAgent.validated)
        guard contents.utf8.count <= Self.maximumBytes else { throw WebsiteCookiesError.tooLarge }
    }

    private static func row(for cookie: BrowserCookie, site: Website, now: Date) -> String? {
        let domain = cookie.domain.lowercased()
        // The format is ASCII-delimited. Ignore cookies it can't hold,
        // rather than mangling credentials or saving a partial unsafe record.
        guard site.owns(domain), !cookie.name.isEmpty,
            cookie.name.utf8.allSatisfy({ $0 > 32 && $0 < 127 && $0 != 59 && $0 != 61 }),
            cookie.value.utf8.allSatisfy({ $0 >= 32 && $0 < 127 && $0 != 59 }),
            cookie.path.hasPrefix("/"),
            cookie.path.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }),
            domain.utf8.allSatisfy({ ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 || $0 == 46 })
        else { return nil }
        var expiry: Int64 = 0  // Keeps true browser session cookies as session cookies.
        if let expires = cookie.expires?.timeIntervalSince1970 {
            guard expires.isFinite, expires < Double(Int64.max), expires.rounded(.down) > now.timeIntervalSince1970
            else { return nil }
            expiry = Int64(expires)
        }
        return [
            (cookie.httpOnly ? "#HttpOnly_" : "") + domain, domain.hasPrefix(".") ? "TRUE" : "FALSE", cookie.path,
            cookie.secure ? "TRUE" : "FALSE", String(expiry), cookie.name, cookie.value,
        ].joined(separator: "\t")
    }
}
