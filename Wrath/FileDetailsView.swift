import SwiftUI
import WrathCore

private enum FileSheet: Identifiable {
    case rename
    case preview(URL)
    case share([URL])
    var id: String {
        switch self {
        case .rename: "rename"
        case .preview: "preview"
        case .share: "share"
        }
    }
}

struct FileDetailsView: View {
    let item: JobItem
    @Bindable var store: DownloadStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dismiss) private var dismiss
    @State private var loading = false
    @State private var sheet: FileSheet?
    @Environment(AppLockController.self) private var lock
    @State private var confirmingDelete = false

    private var columns: [GridItem] {
        let wide = horizontalSizeClass == .regular
        return Array(
            repeating: GridItem(.flexible(), spacing: 10),
            count: dynamicTypeSize.isAccessibilitySize ? 1 : wide ? 4 : 2)
    }
    private var container: String { item.fileURL?.pathExtension.uppercased() ?? "—" }
    private var resolution: String {
        guard let info = item.job.savedMediaInfo, let width = info.width, let height = info.height else { return "—" }
        return "\(width) × \(height)"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                DetailCardSection(title: "At a glance") {
                    LazyVGrid(columns: columns, spacing: 10) {
                        DetailMetricCard(
                            title: "Size", value: MediaLabels.bytes(item.job.bytes), symbol: "externaldrive")
                        DetailMetricCard(
                            title: "Duration", value: MediaLabels.duration(item.job.savedMediaInfo?.duration) ?? "—",
                            symbol: "clock")
                        DetailMetricCard(title: "Container", value: container, symbol: "doc")
                        if item.job.kind == .video {
                            DetailMetricCard(
                                title: "Resolution", value: resolution, symbol: "rectangle.expand.vertical")
                        } else {
                            DetailMetricCard(
                                title: "Audio codec",
                                value: item.job.savedMediaInfo?.audioCodec.map(CodecName.label) ?? "—",
                                symbol: "waveform")
                        }
                    }
                }
                if let chapters = item.job.savedMediaInfo?.chapters, !chapters.isEmpty {
                    DetailCardSection(title: "Chapters") {
                        ChapterList(chapters: chapters) { play(from: $0.start) }
                            .disabled(store.libraryBusyIDs.contains(item.id))
                    }
                }
                DetailCardSection(title: "File") {
                    VStack(spacing: 0) {
                        if let filename = item.job.filename {
                            DetailValueRow(title: "Name", value: filename, copyable: true)
                            RowDivider()
                            DetailValueRow(
                                title: "Folder",
                                value: [SaveFolders.shared.name(of: item.job.folder), item.job.subfolder]
                                    .compactMap { $0 }.joined(separator: " › "))
                            RowDivider()
                        }
                        DetailValueRow(title: "Type", value: item.job.kind.rawValue.capitalized)
                        RowDivider()
                        DetailValueRow(
                            title: item.job.completed == nil ? "Added" : "Saved",
                            value: (item.job.completed ?? item.job.created).formatted(
                                date: .abbreviated, time: .shortened))
                    }.padding(.horizontal, 16).modifier(MediaCardStyle(padding: 0, cornerRadius: Look.detailCard))
                }
                mediaDetails
                if let warning = item.job.warning {
                    let missing = DownloadWarnings.summary(warning)
                    VStack(alignment: .leading, spacing: 10) {
                        Label(
                            missing ?? "Notes from the download",
                            systemImage: missing == nil ? "info.circle" : "exclamationmark.triangle"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(missing == nil ? Color.secondary : Color.orange)
                        Text(warning).font(.subheadline).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading).modifier(
                        MediaCardStyle(padding: 16, cornerRadius: Look.detailCard))
                }
                DetailCardSection(title: "Source") {
                    VStack(spacing: 0) {
                        DetailValueRow(title: "Website", value: item.job.sourceURL.siteName ?? "Unknown")
                        RowDivider()
                        DetailValueRow(title: "Link", value: item.job.sourceURL.absoluteString, copyable: true)
                        RowDivider()
                        Link(destination: item.job.sourceURL) {
                            HStack {
                                Text("Open source")
                                Spacer()
                                Image(systemName: "arrow.up.right")
                            }.font(Look.rowFont.weight(.medium)).padding(.vertical, Look.rowPadding).contentShape(
                                Rectangle())
                        }
                    }.padding(.horizontal, 16).modifier(MediaCardStyle(padding: 0, cornerRadius: Look.detailCard))
                }
            }.padding(.horizontal, Look.margin).padding(.top, 16).padding(.bottom, 32)
        }
        .readableColumn()
        .wrathSoftScrollEdges()
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("File details").navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Play", systemImage: "play") { play() }
                    Button("Share", systemImage: "square.and.arrow.up") {
                        if let files = store.reachableFiles(of: [item]) { sheet = .share(files) }
                    }
                    if PhotoLibraryCompatibility.canSave(item.job) {
                        Button("Save to Photos", systemImage: "photo.badge.plus") {
                            Task { await store.saveToPhotos([item]) }
                        }
                    }
                    Button("Rename", systemImage: "pencil") { sheet = .rename }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                } label: {
                    Label("File actions", systemImage: "ellipsis")
                }.disabled(store.libraryBusyIDs.contains(item.id))
                    .confirmationDialog(
                        "Delete this file (\(MediaLabels.bytes(item.job.bytes))) from Wrath?",
                        isPresented: $confirmingDelete,
                        titleVisibility: .visible
                    ) {
                        Button("Delete file", role: .destructive) {
                            Task { if await store.deleteFiles([item.id]).contains(item.id) { dismiss() } }
                        }
                        Button("Cancel", role: .cancel) {}
                    }
            }
        }
        .task { await loadDetails() }
        .sheet(item: $sheet) { presented in
            switch presented {
            case .rename: RenameFileSheet(item: item, store: store)
            case .preview(let url): FilePreview(url: url).holdsAlerts()
            case .share(let urls): ActivityShareSheet(urls: urls)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: item.job.kind == .video ? "video" : "waveform")
                    .font(.title2).foregroundStyle(.orange).frame(width: 50, height: 50)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: Look.symbol))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Saved to Library").font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                    Text(item.job.kind.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !item.job.isTitleInCaption {
                Text(item.job.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let caption = item.job.caption { CaptionText(text: caption) }
        }.frame(maxWidth: .infinity, alignment: .leading).modifier(MediaCardStyle(padding: 20))
    }

    @ViewBuilder private var mediaDetails: some View {
        if let info = item.job.savedMediaInfo {
            let facts = facts(from: info)
            if !facts.isEmpty {
                DetailCardSection(title: "Media") {
                    VStack(spacing: 0) {
                        ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                            if index > 0 { RowDivider() }
                            DetailValueRow(title: fact.title, value: fact.value)
                        }
                    }.padding(.horizontal, 16).modifier(MediaCardStyle(padding: 0, cornerRadius: Look.detailCard))
                }
            }
        } else {
            DetailCardSection(title: "Media") {
                VStack(alignment: .leading, spacing: 12) {
                    if loading {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Reading file details…").font(.subheadline).foregroundStyle(.secondary)
                        }
                    } else {
                        Text("Additional media details are unavailable.").font(.subheadline).foregroundStyle(.secondary)
                        Button("Read details again", systemImage: "arrow.clockwise") { Task { await loadDetails() } }
                            .wrathGlassButton()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).modifier(
                    MediaCardStyle(padding: 16, cornerRadius: Look.detailCard))
            }
        }
    }

    private func facts(from info: SavedMediaInfo) -> [(title: String, value: String)] {
        var facts: [(title: String, value: String)] = []
        if let video = info.videoCodec { facts.append(("Video codec", CodecName.label(video))) }
        // An audio file's codec is at the top already.
        if item.job.kind == .video, let audio = info.audioCodec {
            facts.append(("Audio codec", CodecName.label(audio)))
        }
        if let sponsorBlock { facts.append(("SponsorBlock", sponsorBlock)) }
        if info.subtitles.count > 1 {
            for (index, subtitle) in info.subtitles.enumerated() {
                facts.append(("Subtitle \(index + 1)", subtitleLabel(subtitle)))
            }
        } else if let subtitle = info.subtitles.first {
            facts.append(("Subtitles", subtitleLabel(subtitle)))
        } else if item.job.kind == .video {
            facts.append(("Subtitles", "None embedded"))
        }
        return facts
    }

    /// What SponsorBlock changed, for downloads saved with it on.
    private var sponsorBlock: String? {
        let mode = item.job.effectiveOptions.sponsorMode
        guard mode != .off, let found = item.job.sponsorSegmentsFound else { return nil }
        let action = mode == .chapters ? "marked" : "removed"
        switch found {
        case 0: return "No segments found"
        case 1: return "1 segment \(action)"
        default: return "\(found) segments \(action)"
        }
    }

    private func play(from start: Double = 0) {
        if let problem = store.problemOpening(item) {
            store.message = problem
            return
        }
        Task {
            if await !store.play(item, from: start, staysInApp: lock.isEnabled), let url = item.fileURL {
                sheet = .preview(url)
            }
        }
    }
    private func loadDetails() async {
        guard !loading else { return }
        loading = true
        await store.loadFileDetails(item)
        loading = false
    }
    private func subtitleLabel(_ info: SavedSubtitleInfo) -> String {
        if let name = info.name, !name.isEmpty, name != "SubtitleHandler" { return name }
        if let language = info.language { return Locale.current.localizedString(forLanguageCode: language) ?? language }
        return "Unspecified language"
    }
}

struct RenameFileSheet: View {
    let item: JobItem
    @Bindable var store: DownloadStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saving = false
    @State private var error: String?
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("\(item.noun.capitalized) name", text: $name).focused($focused)
                        .textInputAutocapitalization(.sentences).autocorrectionDisabled().submitLabel(.done)
                        .onSubmit(save)
                } footer: {
                    Text(
                        item.job.kind == .images
                            ? "The files inside the gallery keep their names." : "The file extension stays the same.")
                }
                if let error { Section { Text(error).font(.subheadline).foregroundStyle(.orange) } }
                if saving {
                    Section {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text("Renaming \(item.noun)…").foregroundStyle(.secondary)
                        }
                    }
                }
            }.navigationTitle("Rename \(item.noun)").navigationBarTitleDisplayMode(.inline)
                .wrathHideBottomEdge(focused)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: save).disabled(
                            saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
        }.scrollIndicators(.hidden).presentationDetents([.medium, .large]).interactiveDismissDisabled(saving)
            .holdsAlerts()
            .onAppear {
                name = item.editableName
                focused = true
            }
    }
    private func save() {
        guard !saving else { return }
        saving = true
        error = nil
        Task {
            if let failure = await store.rename(item, stem: name) {
                error = failure
                saving = false
            } else {
                dismiss()
            }
        }
    }
}
