import SwiftUI
import WrathBridge
import WrathCore

struct SettingsView: View {
    @Bindable var store: DownloadStore
    @AppStorage(PreferenceKey.notifyWhenFinished) private var notifyWhenFinished = true
    @State private var notificationsDenied = false
    @Environment(\.scenePhase) private var scenePhase
    private var usage: String? {
        store.storage.map { MediaLabels.bytes($0.savedBytes + $0.temporaryBytes + $0.cacheBytes) }
    }
    /// Common heights, plus the current choice if a link set another one.
    private var qualities: [Quality] {
        let heights = Set([2160, 1440, 1080, 720, 480, 360, store.quality.rawValue]).subtracting([0])
        return [Quality.best] + heights.sorted(by: >).compactMap(Quality.init(rawValue:))
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Default format", selection: $store.kind) {
                        ForEach([MediaKind.video, .audio], id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    Picker("Video quality", selection: $store.quality) {
                        ForEach(qualities, id: \.self) { Text($0.label).tag($0) }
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
                        Button("Allow Notifications in Settings", systemImage: "bell.slash") {
                            if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                    }
                } header: {
                    Text("Downloads")
                } footer: {
                    Text("Wrath uses the closest quality each video offers.")
                }
                if BackgroundTaskSetup.needsFix {
                    Section {
                        NavigationLink {
                            BackgroundDownloadFixView()
                        } label: {
                            Label("Background Downloads", systemImage: "exclamationmark.triangle")
                        }
                    } footer: {
                        Text("Downloads stop when you leave Wrath until this is fixed.")
                    }
                }
                Section {
                    NavigationLink {
                        SocialAccessSettingsView()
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
                            if let usage {
                                Text(usage).foregroundStyle(.secondary)
                            } else if store.measuringStorage {
                                ProgressView().controlSize(.small)
                            }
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
                    await refreshNotificationStatus()
                    await store.refreshStorage()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { Task { await refreshNotificationStatus() } }
                }
        }
    }

    private func refreshNotificationStatus() async {
        notificationsDenied = await DownloadNotifier.isDenied()
    }
}

private struct BackgroundDownloadFixView: View {
    @State private var exporting = false
    @State private var exported: URL?
    @State private var failure: String?
    var body: some View {
        Form {
            Section {
                Text(
                    "Your sideloading tool changed Wrath's bundle ID to \(Bundle.main.bundleIdentifier ?? "an unknown ID"), so iOS won't let downloads continue in the background."
                )
            } footer: {
                Text(
                    "Export a fixed copy of this version, then install it with the same sideloading tool, replacing the current app. Your Library and settings are kept."
                )
            }
            Section {
                if let exported {
                    ShareLink(item: exported) { Label("Share Wrath.ipa", systemImage: "square.and.arrow.up") }
                } else {
                    Button {
                        export()
                    } label: {
                        HStack {
                            Text(exporting ? "Exporting…" : "Export Fixed Copy")
                            if exporting {
                                Spacer()
                                ProgressView().controlSize(.small)
                            }
                        }
                    }.disabled(exporting)
                }
            } footer: {
                if let failure { Text(failure).foregroundStyle(.red) }
            }
        }.navigationTitle("Background Downloads").navigationBarTitleDisplayMode(.inline)
    }

    private func export() {
        exporting = true
        failure = nil
        let running = Bundle.main.bundleIdentifier ?? BackgroundTaskIdentity.originalBundleIdentifier
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Fixed App", isDirectory: true)
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try BackgroundTaskSetup.exportFixedApp(running: running, to: directory) }
            }.value
            exporting = false
            switch result {
            case .success(let url): exported = url
            case .failure(let error): failure = "Could not export the app: \(error.localizedDescription)"
            }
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
                Text("Saved files are in Files › Wrath.")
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
                Text("If Wrath is in the background when one finishes, the next starts when you open Wrath.")
            }
            Section("Failed downloads") {
                Text("Downloads that stop early stay on the Downloads screen. Retry continues where they stopped.")
            }
            Section("Share sheet") {
                Text("Share a link to Wrath from any app. Download Now starts at once; More Options opens Wrath.")
            }
            Section("Photo galleries") {
                Text("Paste a post, album, or image link. Up to 200 images; profiles and feeds aren't supported.")
            }
            Section("Background downloads") {
                if #available(iOS 26, *) {
                    Text("iOS may pause background work. Force-closing Wrath stops downloads.")
                } else {
                    Text("Keep Wrath open for long downloads.")
                }
            }
            Section("Saved files") {
                Text("In Library, long-press a download to share, save to Photos, rename, select, or delete it.")
                Text("Saved files are also in Files › Wrath.")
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
