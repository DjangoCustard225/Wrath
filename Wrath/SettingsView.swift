import SwiftUI
import WrathBridge
import WrathCore

struct SettingsView: View {
    @Bindable var store: DownloadStore
    @AppStorage(PreferenceKey.notifyWhenFinished) private var notifyWhenFinished = true
    @AppStorage(PreferenceKey.afterDownload) private var afterDownload = AfterDownload.off
    @AppStorage(PreferenceKey.backgroundMode) private var backgroundMode = BackgroundMode.initial
    @AppStorage(PreferenceKey.parallelPieces) private var parallelPieces = 0
    @State private var notificationsDenied = false
    @State private var photosDenied = false
    @Environment(\.scenePhase) private var scenePhase
    private var backgroundNeedsFix: Bool { backgroundMode == .standard && BackgroundTaskSetup.needsFix }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Default format", selection: $store.kind) {
                        ForEach([MediaKind.video, .audio], id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    Picker("Video quality", selection: $store.quality) {
                        ForEach(Quality.common(including: store.quality), id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("Audio format", selection: $store.options.audioFormat) {
                        ForEach(AudioFormat.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    if store.options.audioFormat == .mp3 {
                        Picker("MP3 bitrate", selection: $store.options.mp3Bitrate) {
                            ForEach(AudioFormat.mp3Bitrates, id: \.self) { Text("\($0) kbps").tag($0) }
                        }
                    }
                } header: {
                    Text("Downloads")
                } footer: {
                    Text(
                        "Wrath uses the closest quality each video offers. Original keeps the website’s own audio, which no conversion improves."
                    )
                }
                Section {
                    NavigationLink {
                        SaveFolderView()
                    } label: {
                        LabeledContent("Save folder", value: SaveFolders.shared.chosen?.name ?? "Wrath")
                    }
                    Picker("After downloading", selection: $afterDownload) {
                        ForEach(AfterDownload.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .onChange(of: afterDownload) { _, choice in
                        guard choice == .photos else { return }
                        Task { photosDenied = await !PhotoLibrarySaver.requestPermission() }
                    }
                    if afterDownload == .photos && photosDenied {
                        Button("Allow Photos in iOS Settings", systemImage: "photo.badge.exclamationmark") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                    Toggle("Notify when finished", isOn: $notifyWhenFinished)
                        .onChange(of: notifyWhenFinished) { _, enabled in
                            guard enabled else { return }
                            Task {
                                await DownloadNotifier.requestPermission()
                                await refreshNotificationStatus()
                            }
                        }
                    if notifyWhenFinished && notificationsDenied {
                        Button("Allow notifications in iOS Settings", systemImage: "bell.slash") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                } footer: {
                    Text(afterDownload.summary)
                }
                Section {
                    Picker("Parallel downloading", selection: $parallelPieces) {
                        Text("Automatic").tag(0)
                        Text("Off").tag(1)
                        Text("4 pieces").tag(4)
                        Text("8 pieces").tag(8)
                    }
                } footer: {
                    Text(
                        "Downloads several pieces of a video at once, which is usually faster. Automatic does this for streamed video. Choose a number to include YouTube, or Off if a site refuses downloads."
                    )
                }
                Section {
                    NavigationLink {
                        BackgroundSettingsView()
                    } label: {
                        Label {
                            // Both don't always fit next to each other, least of all before iOS 26.
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 0) {
                                    Text("Background downloads")
                                    Spacer(minLength: 12)
                                    Text(backgroundMode.title).foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Background downloads")
                                    Text(backgroundMode.title).font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: backgroundNeedsFix ? "exclamationmark.triangle" : "arrow.down.app")
                        }
                    }
                } footer: {
                    if backgroundNeedsFix { Text("Downloads stop when you leave Wrath until this is fixed.") }
                }
                Section {
                    NavigationLink {
                        WebsiteSignInsView()
                    } label: {
                        Label("Cookies", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    NavigationLink {
                        AppLockSettingsView()
                    } label: {
                        Label("App Lock", systemImage: "lock")
                    }
                    NavigationLink {
                        StorageSettingsView(store: store)
                    } label: {
                        HStack {
                            Label("Storage", systemImage: "internaldrive")
                            Spacer()
                            StorageUsage(store: store)
                        }
                    }
                    NavigationLink {
                        AboutSettingsView()
                    } label: {
                        LabeledContent {
                            Text(AppVersion.release).foregroundStyle(.secondary)
                        } label: {
                            Label("About", systemImage: "info.circle")
                        }
                    }
                }
            }.navigationTitle("Settings")
                .task {
                    await refreshPermissions()
                    await store.refreshStorage()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await refreshPermissions() } }
                }
        }
        // Every page of Settings gets this.
        .readableColumn()
    }

    private func refreshPermissions() async {
        photosDenied = PhotoLibrarySaver.isDenied
        await refreshNotificationStatus()
    }

    private func refreshNotificationStatus() async {
        notificationsDenied = await DownloadNotifier.isDenied()
    }
}

// Without this, opening a sheet or switching tabs would draw every tab again.
extension SettingsView: @MainActor Equatable {
    static func == (first: Self, second: Self) -> Bool { first.store === second.store }
}

/// How much space Wrath uses. Apart from the rest of Settings, which needn't wait for it or change with it.
private struct StorageUsage: View {
    let store: DownloadStore

    var body: some View {
        if let storage = store.storage {
            Text(MediaLabels.bytes(storage.savedBytes + storage.temporaryBytes + storage.cacheBytes))
                .foregroundStyle(.secondary)
        } else if store.measuringStorage {
            ProgressView().controlSize(.small)
        }
    }
}

private struct StorageSettingsView: View {
    @Bindable var store: DownloadStore
    @State private var confirmingCacheClear = false
    var body: some View {
        Form {
            Section {
                if let storage = store.storage {
                    LabeledContent("Saved files", value: MediaLabels.bytes(storage.savedBytes))
                    LabeledContent("Cache", value: MediaLabels.bytes(storage.cacheBytes))
                    LabeledContent("Temporary files", value: MediaLabels.bytes(storage.temporaryBytes))
                    if let available = storage.availableBytes {
                        LabeledContent("Available on device", value: MediaLabels.bytes(available))
                    }
                } else {
                    ProgressView("Measuring storage…")
                }
            } footer: {
                Text("Counts Wrath’s own folder, which is Wrath in Files.")
            }
            Section {
                Button {
                    confirmingCacheClear = true
                } label: {
                    HStack {
                        Text(store.clearingCache ? "Clearing cache…" : "Clear cache")
                        if store.clearingCache {
                            Spacer()
                            ProgressView().controlSize(.small)
                        }
                    }
                }.disabled(store.clearingCache)
            } footer: {
                Text("Saved files and active downloads are kept.")
            }
        }.navigationTitle("Storage").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if store.measuringStorage {
                        ProgressView().controlSize(.small).accessibilityLabel("Refreshing storage")
                    } else {
                        Button("Refresh storage", systemImage: "arrow.clockwise") {
                            Task { await store.refreshStorage() }
                        }.disabled(store.clearingCache)
                    }
                }
            }
            .task { await store.refreshStorage() }
            .refreshable { await store.refreshStorage() }
            .confirmationDialog(
                "Clear cached thumbnails and extractor data?", isPresented: $confirmingCacheClear,
                titleVisibility: .visible
            ) {
                Button("Clear cache") { Task { await store.clearCaches() } }
                Button("Cancel", role: .cancel) {}
            }
    }
}

private struct AboutSettingsView: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("Version", value: AppVersion.full)
                LabeledContent(
                    "Build",
                    value: Bundle.main.infoDictionary?["WrathBuildVariant"] as? String == "compatibility"
                        ? "Compatibility · iOS 17+" : "Modern · iOS 26+")
                NavigationLink("Download help") { DownloadHelpView() }
            }
            Section("Components") {
                LabeledContent("yt-dlp", value: AppVersion.component("yt-dlp"))
                LabeledContent("FFmpeg", value: String(cString: wrath_ffmpeg_version()))
                LabeledContent("gallery-dl", value: AppVersion.component("gallery-dl"))
                LabeledContent("LAME", value: String(cString: wrath_lame_version()))
            }
            Section {
                NavigationLink("Open-source licenses") { LicenseView().navigationBarTitleDisplayMode(.inline) }
                Link("SponsorBlock", destination: URL(string: "https://sponsor.ajay.app")!)
            }
        }.navigationTitle("About").navigationBarTitleDisplayMode(.inline)
    }
}

private struct DownloadHelpView: View {
    var body: some View {
        Form {
            Section("Options") {
                Text("Choose quality, audio, and other options after checking a link. Choices match what it offers.")
            }
            Section("Downloads") {
                Text("One download runs at a time. Links you add meanwhile wait in Up Next and start on their own.")
                Text(
                    "If Wrath is in the background when one finishes, the next starts when you open Wrath, or right away with silent audio or Picture in Picture."
                )
            }
            Section("Failed downloads") {
                Text("Downloads that stop early stay on the Downloads screen. Retry continues where they stopped.")
            }
            Section("Share sheet") {
                Text("Share a link to Wrath from any app. Download now starts at once; More options opens Wrath.")
            }
            Section("Photo galleries") {
                Text(
                    "Paste a post, album, or image link to save its photos, and any videos among them. Up to 200 files; profiles and feeds aren’t supported."
                )
            }
            Section("Background downloads") {
                if #available(iOS 26, *) {
                    Text("iOS may pause background work. Force-closing Wrath stops downloads.")
                } else {
                    Text("Keep Wrath open for long downloads.")
                }
                Text(
                    "Choose silent audio or Picture in Picture in Settings › Background downloads to keep going longer."
                )
            }
            Section("Saved files") {
                Text("In Library, long-press a download to share, save to Photos, rename, select, or delete it.")
                Text(
                    "Saved files are also in Files, in Wrath’s folder or the one you choose in Settings › Save folder.")
            }
        }.navigationTitle("Download help").navigationBarTitleDisplayMode(.inline)
    }
}

private enum AppVersion {
    static var release: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }
    static var full: String {
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
        return "\(release) (\(build))"
    }
    /// A bundled component's version, recorded in Info.plist when the app is packaged.
    static func component(_ name: String) -> String {
        (Bundle.main.infoDictionary?["WrathComponentVersions"] as? [String: String])?[name] ?? "—"
    }
}
