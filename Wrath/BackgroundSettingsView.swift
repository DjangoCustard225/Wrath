import SwiftUI
import WrathCore

/// Chooses how downloads keep running after you leave Wrath.
struct BackgroundSettingsView: View {
    @AppStorage(PreferenceKey.backgroundMode) private var mode = BackgroundMode.initial

    var body: some View {
        Form {
            Section {
                Picker("When you leave Wrath", selection: $mode) {
                    ForEach(BackgroundMode.available) { mode in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(mode.title)
                            Text(mode.summary).font(.footnote).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                        .tag(mode)
                    }
                }
                .pickerStyle(.inline).labelsHidden()
            } header: {
                Text("When you leave Wrath")
            } footer: {
                Text(
                    "Silent audio and Picture in Picture use more battery, only while something downloads. A change applies to the next download. Force-closing Wrath always stops downloads."
                )
            }
            if mode == .standard && BackgroundTaskSetup.needsFix {
                if BackgroundMode.isInLiveContainer {
                    Section {
                        Text("Standard doesn’t work in LiveContainer. Choose Silent audio instead.")
                    }
                } else {
                    BackgroundTaskFixSections()
                }
            }
        }
        .navigationTitle("Background Downloads").navigationBarTitleDisplayMode(.inline)
    }
}

private struct BackgroundTaskFixSections: View {
    @State private var exporting = false
    @State private var exported: URL?
    @State private var failure: String?
    @ViewBuilder var body: some View {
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
