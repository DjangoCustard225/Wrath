import Foundation
import Observation
import WrathCore

/// The websites Wrath is signed in to. Each one's cookies are a separate Keychain item, used only for its own links.
@Observable @MainActor final class SignInStore {
    static let shared = SignInStore()
    /// Changes with every saved or removed sign-in, so links are checked again.
    private(set) var revision = UUID()
    private(set) var cookieCounts: [Website: Int] = [:]
    private(set) var errors: [Website: String] = [:]

    /// Websites with a sign-in, after the ones always listed.
    var sites: [Website] {
        let others = Set(cookieCounts.keys).union(errors.keys).subtracting(Website.featured)
        return Website.featured + others.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static let service = "app.wrath.downloader.social."
    private static let account = "cookies"

    init() {
        // The Keychain is slow to answer, so this only reads the sign-ins there are.
        let saved = try? KeychainItem.services(account: Self.account).compactMap { service in
            service.hasPrefix(Self.service) ? Website(id: String(service.dropFirst(Self.service.count))) : nil
        }
        for site in Set(saved ?? Website.featured) {
            do { cookieCounts[site] = try cookies(for: site)?.count } catch {
                errors[site] = "Saved cookies could not be read. Disconnect and sign in again."
            }
        }
    }

    func hasCookies(for site: Website) -> Bool { cookieCounts[site, default: 0] > 0 }

    private func storage(for site: Website) -> KeychainItem {
        KeychainItem(service: Self.service + site.id, account: Self.account)
    }

    private func cookies(for site: Website) throws -> WebsiteCookies? {
        try storage(for: site).read().map { try JSONDecoder().decode(WebsiteCookies.self, from: $0) }
    }

    /// Saves a sign-in made in Wrath's own browser, with that browser's identity.
    func save(_ cookies: [HTTPCookie], for site: Website, userAgent: String?) throws {
        let snapshot = cookies.map {
            BrowserCookie(
                domain: $0.domain, path: $0.path, name: $0.name,
                value: $0.value, expires: $0.expiresDate, secure: $0.isSecure,
                httpOnly: $0.isHTTPOnly)
        }
        try save(WebsiteCookies(browserCookies: snapshot, site: site, userAgent: userAgent), for: site)
    }

    /// Saves this website's cookies from a cookies.txt file, leaving out every other site's.
    func importCookies(from file: URL, for site: Website) async throws {
        let text = try await Self.read(file)
        try save(WebsiteCookies(browserCookies: BrowserCookie.reading(text), site: site), for: site)
    }

    /// Reads a file picked in Files, away from the main thread because it may have to download from iCloud.
    @concurrent private static func read(_ file: URL) async throws -> String {
        let scoped = file.startAccessingSecurityScopedResource()
        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
        // A file for a whole browser holds many sites, so it may be larger than one site's cookies.
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= 20 * WebsiteCookies.maximumBytes else { throw WebsiteCookiesError.tooLarge }
        guard let text = String(data: try Data(contentsOf: file), encoding: .utf8) else {
            throw WebsiteCookiesError.notACookieFile
        }
        return text
    }

    private func save(_ cookies: WebsiteCookies, for site: Website) throws {
        try storage(for: site).write(JSONEncoder().encode(cookies))
        forgetEarlierBrowser(for: site)
        cookieCounts[site] = cookies.count
        errors[site] = nil
        revision = UUID()
    }

    /// Drops the browser identity an earlier build kept apart from its cookies, so it's never used with newer ones.
    private func forgetEarlierBrowser(for site: Website) {
        UserDefaults.standard.removeObject(forKey: PreferenceKey.socialBrowserUserAgent(site.id))
    }

    func removeCookies(for site: Website) throws {
        try storage(for: site).remove()
        forgetEarlierBrowser(for: site)
        cookieCounts[site] = nil
        errors[site] = nil
        revision = UUID()
    }

    /// What the worker needs to use this link's sign-in, or nothing when its website has none.
    func snapshot(for url: URL) throws -> [String: any Sendable] {
        guard let site = Website(for: url), let cookies = try cookies(for: site) else { return [:] }
        var result: [String: any Sendable] = ["domains": site.domains, "cookies": cookies.contents]
        // Earlier builds kept the browser's identity in the preferences.
        result["userAgent"] =
            cookies.userAgent
            ?? UserDefaults.standard.string(forKey: PreferenceKey.socialBrowserUserAgent(site.id))
            .flatMap(HTTPUserAgent.validated)
        return result
    }
}
