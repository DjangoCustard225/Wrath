import ImageIO
import SwiftUI
import WrathCore

private enum GallerySheet: Identifiable {
    case rename
    case share([URL])
    var id: String {
        switch self {
        case .rename: "rename"
        case .share: "share"
        }
    }
}

struct GalleryDetailsView: View {
    let item: JobItem
    @Bindable var store: DownloadStore
    @Environment(\.dismiss) private var dismiss
    @State private var sheet: GallerySheet?
    @State private var stage = PhotoStage()
    /// The photo last shown full screen.
    @State private var shownPhoto: Int?
    @State private var confirmingDelete = false
    @State private var saving = false
    @State private var ratios: [Double] = []
    @State private var width: CGFloat = 0
    @ScaledMetric(relativeTo: .subheadline) private var actionHeight = 22.0
    private let gap: CGFloat = 6

    var body: some View {
        let urls = item.galleryURLs
        ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    header
                    photoGrid(urls)
                }
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
                .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 24)
            }
            // After swiping on to a photo further down, there's a place for it to return to.
            .onChange(of: shownPhoto) { _, photo in
                guard let photo, !stage.isInView(photo) else { return }
                let row = PhotoRows.arrange(ratios, width: width).first { $0.contains(photo) }
                if let row { scroller.scrollTo(row.lowerBound, anchor: .center) }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .wrathSoftScrollEdges()
        .navigationTitle(MediaLabels.gallery(item.job.galleryFiles ?? [])).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename", systemImage: "pencil") { sheet = .rename }
                    Divider()
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                } label: {
                    Label("Gallery actions", systemImage: "ellipsis")
                }.disabled(store.libraryBusyIDs.contains(item.id))
                    .confirmationDialog(
                        "Delete this gallery (\(MediaLabels.bytes(item.job.bytes))) from Wrath?",
                        isPresented: $confirmingDelete,
                        titleVisibility: .visible
                    ) {
                        Button("Delete gallery", role: .destructive) {
                            Task { if await store.deleteFiles([item.id]).contains(item.id) { dismiss() } }
                        }
                        Button("Cancel", role: .cancel) {}
                    }
            }
        }
        .task(id: urls) { ratios = await PhotoShapes.ratios(of: urls) }
        .sheet(item: $sheet) { presented in
            switch presented {
            case .rename: RenameFileSheet(item: item, store: store)
            case .share(let urls): ActivityShareSheet(urls: urls)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !item.job.isTitleInCaption {
                Text(item.job.title).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled).accessibilityAddTraits(.isHeader)
            }
            if let caption = item.job.caption { CaptionText(text: caption).padding(.bottom, 2) }
            details.font(.subheadline).foregroundStyle(.secondary).tint(.secondary)
            if let warning = item.job.warning, let summary = DownloadWarnings.summary(warning) {
                let lacksSome = DownloadWarnings.lacksAttachments(warning)
                Label(
                    lacksSome ? "Some attachments in this post weren’t saved." : summary, systemImage: "info.circle"
                )
                .font(.footnote).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actions }
                VStack(spacing: 10) { actions }
            }
            .wrathGlassButton().buttonBorderShape(.capsule).controlSize(.large).tint(.primary).frame(maxWidth: 440)
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 20)
    }

    /// Who posted it, its size, and a link to the post, as one line that wraps as a sentence would.
    private var details: Text {
        let facts = [item.job.author, MediaLabels.bytes(item.job.bytes)].filter { !$0.isEmpty }
        guard let site = item.job.sourceURL.siteName else { return Text(facts.joined(separator: " · ")) }
        var link = AttributedString(site)
        link.link = item.job.sourceURL
        link.underlineStyle = .single
        return Text("\(facts.joined(separator: " · ")) · \(Text(link))")
    }

    @ViewBuilder private var actions: some View {
        if PhotoLibraryCompatibility.canSave(item.job) {
            Button {
                saving = true
                Task {
                    await store.saveToPhotos([item])
                    saving = false
                }
            } label: {
                actionLabel("Save to Photos", systemImage: "photo.badge.plus")
            }.disabled(saving || store.libraryBusyIDs.contains(item.id))
        }
        Button {
            if let files = store.reachableFiles(of: [item]) { sheet = .share(files) }
        } label: {
            actionLabel("Share", systemImage: "square.and.arrow.up")
        }
    }

    private func actionLabel(_ title: String, systemImage: String) -> some View {
        // Not a Label: it lines the text up with each icon, so the two buttons' texts sat at different heights.
        HStack(spacing: 7) {
            Image(systemName: systemImage).accessibilityHidden(true)
            // Never cut short: the buttons share the width by need, or stack when it isn't enough.
            Text(title).lineLimit(1).fixedSize()
        }
        .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity).frame(height: actionHeight)
    }

    @ViewBuilder private func photoGrid(_ urls: [URL]) -> some View {
        // The shapes are read again when the photos change; until then, they don't belong together.
        if ratios.count == urls.count {
            let rows = PhotoRows.arrange(ratios, width: width)
            ForEach(rows, id: \.lowerBound) { row in
                let height = (width - gap * CGFloat(row.count - 1)) / ratios[row].reduce(0, +)
                HStack(spacing: gap) {
                    ForEach(row, id: \.self) { index in
                        photo(urls[index], number: index + 1, of: urls.count, large: row.count == 1)
                            .frame(width: height * ratios[index], height: height)
                    }
                }.padding(.bottom, gap)
            }
        }
    }

    private func photo(_ url: URL, number: Int, of count: Int, large: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        let noun = GalleryFile.isVideo(url.lastPathComponent) ? "video" : "photo"
        return Button {
            stage.open(
                item.galleryURLs, at: number - 1, moved: { shownPhoto = $0 }, playbackEnded: store.playbackEnded)
        } label: {
            PhotoTile(url: url, maxPixelSize: large ? 1200 : 800, index: number - 1, stage: stage)
                .overlay(alignment: .bottomTrailing) { if noun == "video" { VideoBadge(url: url) } }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .contentShape(.contextMenuPreview, shape)
        .accessibilityLabel("\(noun.capitalized) \(number) of \(count)")
        .contextMenu {
            ShareLink(item: url) { Label("Share \(noun)", systemImage: "square.and.arrow.up") }
            if PhotoLibraryCompatibility.resource(forFilename: url.lastPathComponent) != nil {
                Button("Save to Photos", systemImage: "photo.badge.plus") {
                    Task { await store.saveToPhotos(urls: [url]) }
                }
            }
        }
    }
}

/// Marks a tile as a video, and says how long it is.
private struct VideoBadge: View {
    let url: URL
    @State private var duration: Double?

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "play.fill").font(.caption2)
            if let duration = MediaLabels.duration(duration) { Text(duration).monospacedDigit() }
        }
        .font(.caption.weight(.semibold)).foregroundStyle(.white)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(.black.opacity(0.5), in: Capsule()).padding(8)
        .accessibilityHidden(true)
        .task(id: url) { duration = await VideoFile.duration(of: url) }
    }
}

/// Reads how wide photos and videos are for their height, without decoding them.
private enum PhotoShapes {
    @concurrent static func ratios(of urls: [URL]) async -> [Double] {
        await withTaskGroup(of: (Int, Double).self) { group in
            for (index, url) in urls.enumerated() {
                group.addTask {
                    guard GalleryFile.isVideo(url.lastPathComponent) else { return (index, ratio(of: url)) }
                    let size = await VideoFile.size(of: url) ?? .zero
                    return (index, PhotoRows.ratio(width: size.width, height: size.height))
                }
            }
            var ratios = [Double](repeating: 1, count: urls.count)
            for await (index, ratio) in group { ratios[index] = ratio }
            return ratios
        }
    }

    private static func ratio(of url: URL) -> Double {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Double,
            let height = properties[kCGImagePropertyPixelHeight] as? Double
        else { return PhotoRows.ratio(width: 0, height: 0) }
        // Orientations from 5 on are turned on their side.
        let turned = (properties[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        return PhotoRows.ratio(width: turned ? height : width, height: turned ? width : height)
    }
}
