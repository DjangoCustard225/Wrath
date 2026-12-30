import CryptoKit
import SwiftUI
import WebKit
import WrathCore

/// One persistent WebKit profile per website. Cookies in these profiles
/// are never read from Safari or from other installed applications.
@MainActor enum SignInProfile {
    /// Persisted profile identifiers. Changing one discards that site's saved browser session.
    private static func identifier(for site: Website) -> UUID {
        switch site {
        case .instagram: return fixed(1)
        case .reddit: return fixed(5)
        default:
            let digest = SHA256.hash(data: Data("app.wrath.website.\(site.id)".utf8))
            return digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        }
    }

    // AB550001-1000-4000-8000-0000000000NN
    private static func fixed(_ suffix: UInt8) -> UUID {
        UUID(uuid: (0xAB, 0x55, 0x00, 0x01, 0x10, 0x00, 0x40, 0x00, 0x80, 0x00, 0, 0, 0, 0, 0, suffix))
    }

    static func store(for site: Website) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: identifier(for: site))
    }

    static func clear(_ site: Website) async {
        let store = store(for: site)
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

/// Holds the sign-in web view. The representable creates it once, rather than every time SwiftUI
/// rebuilds the sheet's view.
@MainActor private final class LoginBrowser {
    var webView: WKWebView?
}

/// Visible, user-controlled sign-in browser. Only native WebKit cookie APIs are
/// used: no password/DOM scraping, traffic interception, or third-party logins.
@MainActor struct SignInView: View {
    let site: Website
    @State private var browser = LoginBrowser()
    @State private var currentHost: String?
    @State private var loading = true
    @State private var browserError: String?
    @State private var saving = false
    @State private var error: String?
    @State private var success = false
    @Environment(\.dismiss) private var dismiss

    init(site: Website) {
        self.site = site
        _currentHost = State(initialValue: site.loginURL.host())
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Sign in to \(site.name) on its website, then tap Save session.")
                        .font(.subheadline)
                    HStack(spacing: 5) {
                        Image(systemName: "lock.shield")
                        Text(currentHost ?? site.loginURL.host ?? "Website")
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        // Up here so that the page below doesn't move with every load.
                        ProgressView().controlSize(.mini).opacity(loading ? 1 : 0).accessibilityHidden(!loading)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    if site == .youTube {
                        Text(
                            "YouTube may restrict accounts used for downloading, so consider a spare one. If Google refuses to sign in here, import a cookies file in Settings › Cookies."
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    if let currentHost, !site.owns(currentHost) {
                        Text("You are on an external sign-in domain. Check the address before entering credentials.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 12)
                if let browserError {
                    VStack(spacing: 8) {
                        Text(browserError).font(.subheadline).foregroundStyle(.secondary)
                        Button("Reload sign-in") {
                            self.browserError = nil
                            loading = true
                            browser.webView?.load(URLRequest(url: site.loginURL))
                        }
                    }
                    .frame(maxWidth: .infinity).padding(16)
                }
                SignInWebView(
                    site: site, browser: browser, loading: $loading, host: $currentHost, failure: $browserError
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Button {
                    Task { await saveSession() }
                } label: {
                    if saving {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 28)
                    } else {
                        Label("Save session", systemImage: "checkmark.shield")
                            .frame(maxWidth: .infinity, minHeight: 28)
                    }
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .controlSize(.large).disabled(saving || loading || browserError != nil)
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Sign in to \(site.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
            }
        }
        .matchesTabs()
        .alert(
            success ? "Cookies saved" : "Could not save session",
            isPresented: Binding(
                get: { success || error != nil },
                set: {
                    if !$0 {
                        success = false
                        error = nil
                    }
                }
            )
        ) {
            Button(success ? "Done" : "OK") {
                if success { dismiss() } else { error = nil }
            }
        } message: {
            Text(
                success
                    ? "Wrath saved these \(site.name) cookies. Saving cookies does not confirm that sign-in succeeded; checking your link again does."
                    : (error ?? ""))
        }
    }

    private func saveSession() async {
        guard !saving, let webView = browser.webView else { return }
        saving = true
        defer { saving = false }
        // CookieStore includes HttpOnly cookies, unlike JavaScript document.cookie.
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let userAgent = (try? await webView.evaluateJavaScript("navigator.userAgent")) as? String
        do {
            try SignInStore.shared.save(cookies, for: site, userAgent: userAgent)
            success = true
        } catch let failure as WebsiteCookiesError {
            error = failure.localizedDescription + " Finish signing in on the website, then try again."
        } catch {
            self.error = error.localizedDescription
        }
    }
}

@MainActor private struct SignInWebView: UIViewRepresentable {
    let site: Website
    let browser: LoginBrowser
    @Binding var loading: Bool
    @Binding var host: String?
    @Binding var failure: String?

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = SignInProfile.store(for: site)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.allowsBackForwardNavigationGestures = true
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        browser.webView = webView
        webView.load(URLRequest(url: site.loginURL))
        return webView
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: SignInWebView
        init(_ parent: SignInWebView) { self.parent = parent }
        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            parent.loading = true
            parent.failure = nil
            parent.host = webView.url?.host
        }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            parent.loading = false
            parent.host = webView.url?.host
        }
        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            parent.host = webView.url?.host
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            showFailure(error, in: webView)
        }
        func webView(
            _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
        ) {
            showFailure(error, in: webView)
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            parent.loading = false
            parent.failure = "The sign-in page stopped responding. Reload it to continue."
        }
        private func showFailure(_ error: Error, in webView: WKWebView) {
            parent.loading = webView.isLoading
            let failure = error as NSError
            // Redirects and replaced popup navigations routinely cancel a load, and so does a page that tries to open
            // the website's own app. The page before it stays.
            let isCancelled = failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled
            let isInterrupted = failure.domain == "WebKitErrorDomain" && failure.code == 102
            guard !isCancelled, !isInterrupted else { return }
            parent.loading = false
            parent.failure = "The sign-in page could not load. Check your connection and reload it."
        }
        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            // Prevent unknown/custom schemes from leaving the embedded sign-in.
            guard let url = action.request.url,
                url.scheme?.lowercased() == "https" || url.scheme == "about"
            else {
                decisionHandler(.cancel)
                return
            }
            if action.targetFrame == nil {
                // OAuth flows often open a new tab. Keep it in the same visible
                // login browser instead of silently losing the redirect.
                webView.load(action.request)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
