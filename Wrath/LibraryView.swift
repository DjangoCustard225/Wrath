import SwiftUI
import WrathCore

private enum LibrarySheet: Identifiable {
    case preview(URL)
    case rename(JobItem)
    case share([URL])
    var id: String {
        switch self {
        case .preview(let url): "preview-" + url.path
        case .rename(let item): "rename-" + item.id.uuidString
        case .share(let urls): "share-" + urls.map(\.path).joined(separator: "|")
        }
    }
}

/// Sorts the library. Only a change to it needs that, and not every tap in the list.
struct LibraryView: View {
    let store: DownloadStore
    @AppStorage(PreferenceKey.librarySort) private var sort: LibrarySort = .newest

    var body: some View {
        LibraryList(store: store, library: store.library.sorted { sort.precedes($0.job, $1.job) }, sort: $sort)
    }
}

// Without this, opening a sheet or switching tabs would draw every tab again.
extension LibraryView: @MainActor Equatable {
    static func == (first: Self, second: Self) -> Bool { first.store === second.store }
}

private struct LibraryList: View {
    let store: DownloadStore
    let library: [JobItem]
    @Binding var sort: LibrarySort
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppLockController.self) private var lock
    @State private var sheet: LibrarySheet?
    @State private var detail: JobItem?
    /// What to delete. It stays after the question about it is answered, which needs its words until it is gone.
    @State private var deleting: [JobItem] = []
    @State private var confirmingDelete = false
    @State private var selection: Set<UUID> = []
    @State private var selecting = false

    private var selectedItems: [JobItem] { library.filter { selection.contains($0.id) } }
    private var deletionTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LibraryListScrollView {
                    ForEach(library) { item in
                        row(for: item)
                            .disabled(store.libraryBusyIDs.contains(item.id))
                            .contextMenu { if !selecting { fileActions(for: item) } }
                            .modifier(LibraryCardScrollEffect())
                            .transition(.asymmetric(insertion: .opacity, removal: deletionTransition))
                    }
                }
                if library.isEmpty {
                    ContentUnavailableView(
                        "No saved files", systemImage: "play.rectangle",
                        description: Text("Downloaded videos, audio, and photo galleries will appear here.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemGroupedBackground))
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.32), value: library.map(\.id))
            .navigationTitle(selecting ? selectionTitle : "Library")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(isPresented: Binding(get: { detail != nil }, set: { if !$0 { detail = nil } })) {
                if let detail {
                    if detail.job.kind == .images {
                        GalleryDetailsView(item: detail, store: store)
                    } else {
                        FileDetailsView(item: detail, store: store)
                    }
                }
            }
            .toolbar { toolbar }
            .toolbar(selecting ? .hidden : .automatic, for: .tabBar)
            .onChange(of: library.map(\.id)) { _, ids in selection.formIntersection(ids) }
        }.sheet(item: $sheet) { presented in
            switch presented {
            case .preview(let url): FilePreview(url: url).holdsAlerts()
            case .rename(let item): RenameFileSheet(item: item, store: store)
            case .share(let urls): ActivityShareSheet(urls: urls)
            }
        }
    }

    private func row(for item: JobItem) -> some View {
        let selected = selecting ? selection.contains(item.id) : nil
        return Button {
            if selecting { toggle(item) } else { preview(item) }
        } label: {
            LibraryCard(item: item, selected: selected)
        }.buttonStyle(.plain)
            .accessibilityAddTraits(selected == true ? .isSelected : [])
            // On the card itself, so an iPad's popover points at what it deletes.
            .confirmationDialog(
                deletionTitle, isPresented: isConfirming(!selecting && deleting.first?.id == item.id),
                titleVisibility: .visible
            ) { deletionActions }
    }

    private func startSelecting(with item: JobItem) {
        withAnimation {
            selection = [item.id]
            selecting = true
        }
    }

    private func stopSelecting() {
        selecting = false
        selection = []
    }

    private func toggle(_ item: JobItem) {
        if selection.remove(item.id) == nil { selection.insert(item.id) }
    }

    @ViewBuilder private var deletionActions: some View {
        Button("Delete \(deletionNoun)", role: .destructive) {
            let ids = Set(deleting.map(\.id))
            Task {
                let removed = await store.deleteFiles(ids)
                selection.subtract(removed)
                if selecting, selection.isEmpty { withAnimation { stopSelecting() } }
            }
        }
        Button("Cancel", role: .cancel) {}
    }

    private func delete(_ items: [JobItem]) {
        deleting = items
        confirmingDelete = true
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if selecting {
            ToolbarItem(placement: .topBarLeading) {
                Button("Done") { withAnimation { stopSelecting() } }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if selecting {
                let all = Set(library.map(\.id))
                Button(selection == all ? "Deselect all" : "Select all") {
                    selection = selection == all ? [] : all
                }
            } else {
                Menu {
                    Section("Sort by") {
                        Picker("Sort by", selection: $sort) {
                            ForEach(LibrarySort.allCases, id: \.self) { Text($0.label).tag($0) }
                        }.pickerStyle(.inline)
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
            }
        }
        if selecting {
            ToolbarItemGroup(placement: .bottomBar) {
                let items = selectedItems
                Button("Share", systemImage: "square.and.arrow.up") { share(items) }.disabled(items.isEmpty)
                Spacer()
                Button("Save to Photos", systemImage: "photo.badge.plus") {
                    Task { await store.saveToPhotos(items) }
                }.disabled(!items.contains { PhotoLibraryCompatibility.canSave($0.job) })
                Spacer()
                Button("Delete", systemImage: "trash", role: .destructive) { delete(items) }
                    .disabled(items.isEmpty).tint(.red)
                    .confirmationDialog(
                        deletionTitle, isPresented: isConfirming(true), titleVisibility: .visible
                    ) { deletionActions }
            }
        }
    }

    private var selectionTitle: String {
        selection.isEmpty ? "Select items" : "\(selection.count) selected"
    }

    private func isConfirming(_ here: Bool) -> Binding<Bool> {
        Binding(get: { here && confirmingDelete }, set: { if !$0 { confirmingDelete = false } })
    }

    private var deletionNoun: String { deleting.count == 1 ? deleting[0].noun : "\(deleting.count) items" }

    private var deletionTitle: String {
        let size = MediaLabels.bytes(deleting.reduce(0) { $0 + $1.job.bytes })
        return "Delete \(deleting.count == 1 ? "this " : "")\(deletionNoun) (\(size)) from Wrath?"
    }

    private func share(_ items: [JobItem]) {
        if let files = store.reachableFiles(of: items) { sheet = .share(files) }
    }

    private func preview(_ item: JobItem) {
        if let problem = store.problemOpening(item) {
            store.message = problem
            return
        }
        guard item.job.kind != .images else {
            detail = item
            return
        }
        Task {
            if await !store.play(item, staysInApp: lock.isEnabled), let url = item.fileURL { sheet = .preview(url) }
        }
    }

    @ViewBuilder private func fileActions(for item: JobItem) -> some View {
        Button("Select", systemImage: "checkmark.circle") { startSelecting(with: item) }
        Button("Details", systemImage: "info.circle") { detail = item }
        Button("Rename", systemImage: "pencil") { sheet = .rename(item) }
        Button("Share", systemImage: "square.and.arrow.up") { share([item]) }
        if PhotoLibraryCompatibility.canSave(item.job) {
            Button("Save to Photos", systemImage: "photo.badge.plus") { Task { await store.saveToPhotos([item]) } }
        }
        Button("Delete", systemImage: "trash", role: .destructive) { delete([item]) }
    }
}

struct LibraryCard: View {
    var item: JobItem
    /// Whether the card is selected, or nil outside selection.
    var selected: Bool?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var isInGrid: Bool { horizontalSizeClass == .regular }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MediaArtwork(url: item.libraryArtwork, kind: item.job.kind, maxPixelSize: 1200)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: Look.picture))
                .overlay(alignment: .topTrailing) {
                    if let selected {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title2.weight(.semibold))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, selected ? Color.orange : Color.black.opacity(0.25))
                            .shadow(color: .black.opacity(0.3), radius: 3)
                            .padding(10)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
            VStack(alignment: .leading, spacing: 5) {
                // Cards side by side line up when each has room for two lines.
                Text(item.job.title).font(.headline).lineLimit(isInGrid ? 2 : 3, reservesSpace: isInGrid)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(details).font(.caption).foregroundStyle(.secondary)
                if let missing = DownloadWarnings.summary(item.job.warning) {
                    Label(missing, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
        }.foregroundStyle(.primary)
            .modifier(MediaCardStyle())
            .accessibilityElement(children: .combine)
    }

    /// "Video · 4:12 · 85 MB", or "12 photos, 1 video · 30 MB" for a gallery.
    private var details: String {
        let job = item.job
        let size = MediaLabels.bytes(job.bytes)
        if job.kind == .images { return MediaLabels.gallery(job.galleryFiles ?? []) + " · " + size }
        let duration = MediaLabels.duration(job.savedMediaInfo?.duration)
        return [job.kind.rawValue.capitalized, duration, size].compactMap { $0 }.joined(separator: " · ")
    }
}
