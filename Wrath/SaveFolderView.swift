import SwiftUI
import UniformTypeIdentifiers

/// Settings › Save folder.
struct SaveFolderView: View {
    @Bindable private var saving = SaveFolders.shared
    @State private var choosing = false
    @State private var problem: String?
    /// Which part of Files each folder is in.
    @State private var places: [UUID: String] = [:]

    var body: some View {
        Form {
            Section {
                row(nil, name: "Wrath", detail: "In Files, on this \(UIDevice.current.localizedModel)")
                ForEach(saving.folders) { folder in
                    row(
                        folder.id, name: folder.name,
                        detail: saving.place(folder.id).map { _ in places[folder.id] ?? "In Files" })
                }
                Button("Choose folder…", systemImage: "folder.badge.plus") { choosing = true }
            } footer: {
                Text(footer)
            }
            Section {
                Toggle("Sort by website", isOn: $saving.sortsByWebsite)
            } footer: {
                Text("Puts each website’s downloads in a folder of their own, such as YouTube or Reddit.")
            }
        }
        .navigationTitle("Save folder").navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            Task {
                do { try await saving.choose(result.get()) } catch {
                    problem = "Wrath couldn’t use this folder. \(error.localizedDescription)"
                }
            }
        }
        .alert(
            "Save folder", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
        ) {
            Button("OK") {}
        } message: {
            Text(problem ?? "")
        }
        // A drive may have been connected since.
        .onAppear { saving.locate() }
        .task(id: directories) {
            for (id, directory) in directories { places[id] = await directory.whereabouts() }
        }
    }

    /// Where the folders are that can be reached.
    private var directories: [UUID: URL] {
        saving.folders.reduce(into: [:]) { $0[$1.id] = saving.place($1.id)?.directory }
    }

    private var footer: String {
        if let chosen = saving.chosen, saving.place(chosen.id) == nil {
            return "“\(chosen.name)” can’t be reached right now. Until it can, downloads are saved in Wrath’s folder."
        }
        return "New downloads go to the folder you choose. Earlier ones stay where they are. Library shows them all."
    }

    private func row(_ id: UUID?, name: String, detail: String?) -> some View {
        let isChosen = saving.chosen?.id == id
        return Button {
            saving.chosenID = id
        } label: {
            HStack(spacing: 14) {
                Image(systemName: "folder.fill").font(.title3).foregroundStyle(.orange).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).foregroundStyle(Color.primary)
                    Text(detail ?? "Can’t be reached").font(.caption).foregroundStyle(Color.secondary)
                }
                Spacer()
                if isChosen { Image(systemName: "checkmark").fontWeight(.semibold) }
            }
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine).accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

extension URL {
    /// Which part of Files a folder is in, as Files names it. A drive can be slow to say.
    @concurrent fileprivate func whereabouts() async -> String {
        if path.contains("/Mobile Documents/") { return "iCloud Drive" }
        let values = try? resourceValues(forKeys: [.volumeIsInternalKey, .volumeLocalizedNameKey])
        if values?.volumeIsInternal == false, let drive = values?.volumeLocalizedName { return drive }
        return "In Files"
    }
}
