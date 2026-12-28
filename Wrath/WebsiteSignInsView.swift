import SwiftUI
import UniformTypeIdentifiers
import WrathCore

struct WebsiteSignInsView: View {
    @State private var signIns = SignInStore.shared
    @State private var adding = false
    @State private var address = ""
    @State private var invalidAddress = false
    @State private var added: Website?

    var body: some View {
        Form {
            Section {
                ForEach(signIns.sites) { site in
                    let status = signIns.hasCookies(for: site) ? "Cookies saved" : "No cookies saved"
                    NavigationLink {
                        WebsiteSignInView(site: site, signIns: signIns)
                    } label: {
                        LabeledContent(site.name, value: status)
                    }
                    .accessibilityIdentifier("social-status-\(site.id)")
                    .accessibilityLabel(site.name)
                    .accessibilityValue(status)
                }
                Button("Add Website", systemImage: "plus") {
                    address = ""
                    adding = true
                }
            } footer: {
                Text(
                    "Sign in where a link needs an account. Cookies stay securely on this device and are sent only to their own website; signing in does not guarantee access."
                )
            }
        }
        .navigationTitle("Cookies").navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $added) { WebsiteSignInView(site: $0, signIns: signIns) }
        .alert("Add Website", isPresented: $adding) {
            TextField("example.com", text: $address)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Add", action: add).disabled(address.isEmpty)
        } message: {
            Text("Enter the address of the website to sign in to.")
        }
        .alert("Not a website address", isPresented: $invalidAddress) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Enter an address such as example.com.")
        }
    }

    private func add() {
        added = LinkInput.parse(address).flatMap(Website.init(typed:))
        invalidAddress = added == nil
    }
}

private struct WebsiteSignInView: View {
    let site: Website
    let signIns: SignInStore
    @State private var signingIn = false
    @State private var importing = false
    @State private var removing = false
    @State private var working = false
    @State private var error: String?
    private var connected: Bool { signIns.hasCookies(for: site) }

    var body: some View {
        Form {
            Section {
                LabeledContent(
                    "Saved cookies",
                    value: connected ? "\(signIns.cookieCounts[site, default: 0]) cookies saved" : "No cookies saved")
                Button {
                    signingIn = true
                } label: {
                    Label(
                        connected ? "Sign in again" : "Sign in on website",
                        systemImage: "person.crop.circle.badge.checkmark")
                }
                Button("Import cookies file", systemImage: "square.and.arrow.down") { importing = true }
                if let loadError = signIns.errors[site] {
                    Text(loadError).font(.footnote).foregroundStyle(.secondary)
                }
            } footer: {
                Text(
                    "Sign in on the official website, then tap Save session. Or import a cookies.txt file exported from a browser; only \(site.name) cookies are kept."
                )
            }
            .disabled(working)
            if connected || signIns.errors[site] != nil {
                Section {
                    Button("Disconnect and clear browser login", role: .destructive) { removing = true }
                        .disabled(working)
                        .confirmationDialog(
                            "Delete saved \(site.name) cookies and in-app browser data?",
                            isPresented: $removing, titleVisibility: .visible
                        ) {
                            Button("Disconnect", role: .destructive) {
                                perform {
                                    try signIns.removeCookies(for: site)
                                    await SignInProfile.clear(site)
                                }
                            }.accessibilityIdentifier("confirm-disconnect-social")
                        }
                }
            }
        }
        .navigationTitle(site.name).navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $signingIn) {
            SignInView(site: site)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.text, .data]) { result in
            perform { try await signIns.importCookies(from: result.get(), for: site) }
        }
        .alert(
            "Could not update cookies",
            isPresented: Binding(
                get: { error != nil }, set: { if !$0 { error = nil } }
            )
        ) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func perform(_ change: @escaping @MainActor () async throws -> Void) {
        Task {
            working = true
            defer { working = false }
            do { try await change() } catch { self.error = error.localizedDescription }
        }
    }
}
