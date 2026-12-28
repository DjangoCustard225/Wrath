import SwiftUI
import WrathActivityShared
import WrathCore

@main struct WrathApp: App {
    @State private var store = DownloadStore()
    @State private var lock = AppLockServices.controller
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            WrathRoot(store: store).tint(.orange).environment(lock)
                // Sheets inherit this too. The lock screen has its own window, so it sets its own.
                .scrollIndicators(.hidden)
                .background(AppPrivacyShield(lock: lock, enabled: lock.isEnabled, locked: !lock.isUnlocked))
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { lock.lock() }
        }
    }
}

private enum AppTab { case downloads, library, settings }

struct WrathRoot: View {
    @Bindable var store: DownloadStore
    @Environment(AppLockController.self) private var lock
    @Environment(\.scenePhase) private var phase
    @State private var tab = AppTab.downloads
    @State private var presentation = AppSheetPresentation()
    @State private var handoff = LinkHandoff.shared
    @State private var progressItem: JobItem?
    @State private var reconnectURL: URL?
    @State private var reconnectRevision: UUID?
    /// The Live Activity was tapped while Wrath was locked; show progress once it unlocks.
    @State private var progressAfterUnlock = false
    var body: some View {
        TabView(selection: $tab) {
            DownloadsView(
                store: store, add: { presentation.present(.addLink) },
                showProgress: showProgress
            )
            .tabItem { Label("Downloads", systemImage: "arrow.down.circle") }.tag(AppTab.downloads)
            LibraryView(store: store)
                .tabItem { Label("Library", systemImage: "play.rectangle.on.rectangle") }.tag(AppTab.library)
            SettingsView(store: store)
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(AppTab.settings)
        }
        .wrathMinimizeTabs()
        .wrathSoftScrollEdges()
        .sheet(
            item: Binding(get: { presentation.sheet }, set: { if $0 == nil { presentation.dismiss() } }),
            onDismiss: sheetDismissed
        ) { sheet in
            switch sheet {
            case .addLink: addLinkSheet(link: "")
            case .prefilledLink(let shared): addLinkSheet(link: shared.url.absoluteString, preset: shared.preset)
            case .download(let id):
                if let item = progressItem, item.id == id {
                    DownloadProgressSheet(
                        item: item, cancel: { store.cancel(item) }, togglePause: { store.toggleDownloadPause(item) },
                        openWindow: store.hasProgressWindow ? { store.openProgressWindow() } : nil)
                }
            case .login(let site):
                SocialLoginView(site: site)
            }
        }
        .onChange(of: activeDownloadID, initial: true) { _, id in activeDownloadChanged(id) }
        // After the first screen is up, so launching never waits for Python.
        .task { await Task.detached(priority: .utility) { await MediaEngine.shared.prewarm() }.value }
        // Up Next waits while Wrath is in the background, and after a relaunch.
        .onChange(of: phase, initial: true) { _, phase in
            if phase == .active { store.startNextIfReady() } else { store.prepareForBackground() }
        }
        .onOpenURL { url in
            if url == DownloadActivityAttributes.progressURL {
                showActiveProgress()
            } else {
                _ = handoff.receive(url)
            }
        }
        .overlay(alignment: .top) { ToastOverlay(message: $store.toast) }
        .onChange(of: handoff.pending, initial: true) { openHandedOffLink() }
        .onChange(of: store.linkWithSeveralVideos) { chooseVideos() }
        .onChange(of: lock.isEnabled) { _, enabled in
            if enabled { store.redactSystemProgress() }
        }
        .onChange(of: lock.isUnlocked) { _, unlocked in
            guard unlocked else { return }
            activeDownloadChanged(activeDownloadID)
            if progressAfterUnlock { showActiveProgress() }
            openHandedOffLink()
            chooseVideos()
        }
        .alert(
            "Wrath",
            isPresented: Binding(
                get: {
                    lock.isUnlocked && store.message != nil && presentation.sheet == nil && !presentation.isDismissing
                },
                set: {
                    if !$0 {
                        store.message = nil
                        store.failedSocialLink = nil
                    }
                })
        ) {
            if let url = store.failedSocialLink, let site = SocialPlatform.forURL(url) {
                Button("Connect \(site.name)") {
                    reconnectURL = url
                    reconnectRevision = SocialAccessStore.shared.revision
                    store.message = nil
                    presentation.present(.login(site))
                }
            }
            Button("OK") {
                store.message = nil
                store.failedSocialLink = nil
            }
        } message: {
            Text(store.message ?? "")
        }
    }

    private func addLinkSheet(link: String, preset: SharePreset = .none) -> some View {
        AddLinkSheet(store: store, link: link, preset: preset) {
            tab = .downloads
            activeDownloadChanged(activeDownloadID)
        }
    }

    private var activeDownloadID: UUID? { store.activeItem?.id }

    private func showProgress(_ id: UUID) {
        guard lock.isUnlocked else { return }
        guard let item = store.items.first(where: { $0.id == id && $0.job.state.isActive }) else { return }
        progressItem = item
        presentation.present(.download(id))
    }

    /// Shows the running download, as when its Live Activity is tapped.
    private func showActiveProgress() {
        progressAfterUnlock = !lock.isUnlocked
        guard lock.isUnlocked, let id = activeDownloadID else { return }
        tab = .downloads
        showProgress(id)
    }

    private func activeDownloadChanged(_ id: UUID?) {
        let item = id.flatMap { id in store.items.first { $0.id == id } }
        if let item { progressItem = item }
        if lock.isUnlocked || id == nil {
            presentation.downloadChanged(id, presenting: item?.startedFromUpNext != true)
        }
    }

    private func sheetDismissed() {
        let changed = reconnectRevision != nil && SocialAccessStore.shared.revision != reconnectRevision
        let link = reconnectURL
        reconnectURL = nil
        reconnectRevision = nil
        presentation.didDismiss()
        switch presentation.sheet {
        case .download: break
        default: progressItem = nil
        }
        if changed, let link, presentation.sheet == nil {
            store.failedSocialLink = nil
            presentLink(SharedLink(url: link))
        }
    }

    /// Opens a link from Shortcuts, the share sheet or the clipboard once Wrath is unlocked.
    private func openHandedOffLink() {
        guard lock.isUnlocked, let link = handoff.take() else { return }
        presentLink(link)
    }

    /// Download Now was used on a link that turned out to hold several videos.
    private func chooseVideos() {
        guard lock.isUnlocked, let url = store.linkWithSeveralVideos else { return }
        store.linkWithSeveralVideos = nil
        presentLink(SharedLink(url: url))
    }

    /// Download Now starts the download straight away, or adds it to Up Next; other links open the
    /// add-link screen on their options.
    private func presentLink(_ link: SharedLink) {
        tab = .downloads
        if link.preset.startNow && !YouTubeLink.isCollection(link.url) {
            store.add(link.url, kind: link.preset.kind, quality: link.preset.quality)
        } else {
            presentation.present(.prefilledLink(link))
        }
    }
}

/// A brief confirmation at the top of the screen that hides itself.
private struct ToastOverlay: View {
    @Binding var message: String?

    var body: some View {
        ZStack {
            if let message {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(2))
                        self.message = nil
                    }
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        // Animates the toast in and out, whatever set the message.
        .animation(.smooth, value: message)
    }
}
