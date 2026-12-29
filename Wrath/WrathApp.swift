import SwiftUI
import WrathActivityShared
import WrathCore

@main struct WrathApp: App {
    @State private var store = DownloadStore.shared
    @State private var lock = AppLockServices.controller
    @State private var handoff = LinkHandoff.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            WrathRoot(store: store).tint(.orange).environment(lock)
                // Sheets and the lock screen's window don't inherit this, so they set their own.
                .scrollIndicators(.hidden)
                .background(AppPrivacyShield(lock: lock, enabled: lock.isEnabled, locked: !lock.isUnlocked))
        }
        // Here rather than in WrathRoot, because SwiftUI doesn't update a screen that a photo or video covers.
        .onChange(of: phase) { _, phase in
            if phase == .background { lock.lock() }
            if phase == .active { store.becameActive() } else { store.prepareForBackground() }
        }
        .onChange(of: handoff.pending) { _, link in
            if link != nil { FullScreenCover.shared.close() }
        }
    }
}

private enum AppTab { case downloads, library, settings }

struct WrathRoot: View {
    @Bindable var store: DownloadStore
    @Environment(AppLockController.self) private var lock
    @State private var tab = AppTab.downloads
    @State private var presentation = AppSheetPresentation()
    @State private var handoff = LinkHandoff.shared
    @State private var cover = FullScreenCover.shared
    @State private var progressItem: JobItem?
    /// The saved download for Library to open.
    @State private var openingItem: UUID?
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
            LibraryView(store: store, opening: $openingItem)
                .tabItem { Label("Library", systemImage: "play.rectangle.on.rectangle") }.tag(AppTab.library)
            SettingsView(store: store)
                .tabItem { Label("Settings", systemImage: "gearshape") }.tag(AppTab.settings)
        }
        // The empty Downloads screen has nothing to scroll, which is what brings a small tab bar back.
        .wrathMinimizeTabs(tab != .downloads || store.addsToUpNext || !store.failed.isEmpty)
        .wrathSoftScrollEdges()
        .sheet(
            item: Binding(get: { presentation.sheet }, set: { if $0 == nil { presentation.dismiss() } }),
            onDismiss: sheetDismissed
        ) { sheet in
            content(of: sheet).background(AppearanceReporter { presentation.didAppear() })
        }
        .onChange(of: activeDownloadID, initial: true) { _, id in activeDownloadChanged(id) }
        // After the first screen is up, so launching never waits for Python.
        .task { await Task.detached(priority: .utility) { await MediaEngine.shared.prewarm() }.value }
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
        .onChange(of: store.itemToOpen, initial: true) { openSavedItem() }
        .onChange(of: lock.isEnabled) { _, enabled in
            if enabled { store.redactSystemProgress() }
        }
        .onChange(of: lock.isUnlocked) { _, unlocked in
            guard unlocked else { return }
            activeDownloadChanged(activeDownloadID)
            if progressAfterUnlock { showActiveProgress() }
            openHandedOffLink()
            chooseVideos()
            openSavedItem()
        }
        .alert(
            "Wrath",
            isPresented: Binding(
                get: {
                    lock.isUnlocked && store.message != nil && presentation.sheet == nil && !presentation.isDismissing
                        && !cover.isOpen
                },
                set: {
                    if !$0 {
                        store.message = nil
                        store.failedSignInLink = nil
                    }
                })
        ) {
            if let url = store.failedSignInLink, let site = Website(for: url) {
                Button("Sign In to \(site.name)") {
                    reconnectURL = url
                    reconnectRevision = SignInStore.shared.revision
                    store.message = nil
                    presentation.present(.login(site))
                }
            }
            Button("OK") {
                store.message = nil
                store.failedSignInLink = nil
            }
        } message: {
            Text(store.message ?? "")
        }
    }

    @ViewBuilder private func content(of sheet: AppSheet) -> some View {
        switch sheet {
        case .addLink: addLinkSheet(link: "")
        case .prefilledLink(let shared): addLinkSheet(link: shared.url.absoluteString, preset: shared.preset)
        case .download(let id):
            if let item = progressItem, item.id == id {
                DownloadProgressSheet(
                    item: item, cancel: { store.cancel(item) }, togglePause: { store.toggleDownloadPause(item) })
            }
        case .login(let site):
            SignInView(site: site)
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
        cover.close {
            tab = .downloads
            showProgress(id)
        }
    }

    private func activeDownloadChanged(_ id: UUID?) {
        let item = id.flatMap { id in store.items.first { $0.id == id } }
        if let item { progressItem = item }
        if lock.isUnlocked || id == nil {
            presentation.downloadChanged(id, presenting: item?.startedFromUpNext != true)
        }
    }

    private func sheetDismissed() {
        let changed = reconnectRevision != nil && SignInStore.shared.revision != reconnectRevision
        let link = reconnectURL
        reconnectURL = nil
        reconnectRevision = nil
        presentation.didDismiss()
        switch presentation.sheet {
        case .download: break
        default: progressItem = nil
        }
        if changed, let link, presentation.sheet == nil {
            store.failedSignInLink = nil
            presentLink(SharedLink(url: link))
        }
        openSavedItem()
    }

    /// Opens a link from Shortcuts, the share sheet or the clipboard once Wrath is unlocked.
    private func openHandedOffLink() {
        guard lock.isUnlocked, let link = handoff.take() else { return }
        presentLink(link)
    }

    /// Opens the download that the shortcut's result asked for, in Library, once nothing covers it.
    private func openSavedItem() {
        guard lock.isUnlocked, let id = store.itemToOpen else { return }
        // Its sheet has to be gone first, which calls this again.
        guard presentation.sheet == nil, !presentation.isDismissing else { return presentation.closeAll() }
        store.itemToOpen = nil
        cover.close {
            tab = .library
            openingItem = id
        }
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
        cover.close {
            tab = .downloads
            if link.preset.startNow && !YouTubeLink.isCollection(link.url) {
                store.add(link.url, kind: link.preset.kind, quality: link.preset.quality)
            } else {
                presentation.present(.prefilledLink(link))
            }
        }
    }
}

/// Says when a sheet has finished opening. SwiftUI's `onAppear` runs before it starts to.
private struct AppearanceReporter: UIViewControllerRepresentable {
    let appeared: () -> Void

    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.appeared = appeared }

    final class Controller: UIViewController {
        var appeared: () -> Void = {}
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            appeared()
        }
    }
}
