import Foundation

/// Websites Wrath can keep a sign-in for. Explicit first-party domains only: a deceptive host such as
/// instagram.com.evil.test must never be allowed to access a saved login session.
public enum SocialPlatform: String, CaseIterable, Identifiable, Sendable {
    case instagram, reddit

    public var id: String { rawValue }
    public var name: String {
        switch self {
        case .instagram: "Instagram"
        case .reddit: "Reddit"
        }
    }
    private var domains: [String] {
        switch self {
        case .instagram: ["instagram.com", "instagr.am"]
        case .reddit: ["reddit.com", "redd.it"]
        }
    }
    public static func forURL(_ url: URL) -> SocialPlatform? {
        guard url.scheme?.lowercased() == "https",
            let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        else { return nil }
        return allCases.first { host.isHost(in: $0.domains) }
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

public enum SocialCookiesError: LocalizedError {
    case tooLarge, noCookies
    public var errorDescription: String? {
        switch self {
        case .tooLarge: "This cookie session is too large. Clear the website session and sign in again."
        case .noCookies: "No unexpired cookies for this website were found. Finish signing in, then save the session."
        }
    }
}

/// A platform-neutral snapshot of a browser cookie. The iOS WebKit adapter creates
/// these records; keeping the export logic here makes it possible to test without WebKit.
public struct SocialBrowserCookie: Sendable {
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
}

/// One website's saved sign-in, as the Netscape cookie text yt-dlp reads.
public struct SocialCookies: Codable, Sendable {
    private static let maximumBytes = 512 * 1024
    public let contents: String
    public let count: Int

    /// Keeps only first-party, unexpired cookies. Preserves HttpOnly, session-cookie and Secure semantics,
    /// and never includes cookies from login-provider redirects or other sites.
    public init(browserCookies: [SocialBrowserCookie], platform: SocialPlatform, now: Date = Date()) throws {
        let rows = browserCookies.compactMap { Self.row(for: $0, platform: platform, now: now) }
        guard !rows.isEmpty else { throw SocialCookiesError.noCookies }
        contents = "# Netscape HTTP Cookie File\n" + rows.joined(separator: "\n") + "\n"
        count = rows.count
        guard contents.utf8.count <= Self.maximumBytes else { throw SocialCookiesError.tooLarge }
    }

    private static func row(for cookie: SocialBrowserCookie, platform: SocialPlatform, now: Date) -> String? {
        let domain = cookie.domain.lowercased()
        // The format is ASCII-delimited. Ignore cookies it can't hold,
        // rather than mangling credentials or saving a partial unsafe record.
        guard platform.owns(domain), !cookie.name.isEmpty,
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
