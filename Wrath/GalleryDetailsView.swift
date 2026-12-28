import ImageIO
import SwiftUI
import WrathCore

private enum GallerySheet: Identifiable {
    case rename, share
    var id: Self { self }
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
                    header(photoCount: urls.count)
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
        .navigationTitle("Gallery").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Rename gallery", systemImage: "pencil") { sheet = .rename }
                    Divider()
                    Button("Delete gallery", systemImage: "trash", role: .destructive) { confirmingDelete = true }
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
            case .rename: RenameFileSheet(item: item, store: store).scrollIndicators(.hidden)
            case .share: ActivityShareSheet(urls: urls)
            }
        }
    }

    private func header(photoCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.job.title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled).accessibilityAddTraits(.isHeader)
            Text(summary(photoCount: photoCount)).font(.subheadline).foregroundStyle(.secondary)
            if let host = item.job.sourceURL.host() {
                Link(destination: item.job.sourceURL) {
                    HStack(spacing: 4) {
                        Text(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
                        Image(systemName: "arrow.up.right").imageScale(.small).accessibilityHidden(true)
                    }.font(.subheadline.weight(.medium)).contentShape(Rectangle())
                }.accessibilityHint("Opens the original post")
            }
            if let warning = DownloadWarnings.visible(item.job.warning, for: item.job.kind) {
                Label(warning, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actions }
                VStack(spacing: 10) { actions }
            }
            .wrathGlassButton().buttonBorderShape(.capsule).controlSize(.large).frame(maxWidth: 440)
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 20)
    }

    private func summary(photoCount: Int) -> String {
        [item.job.author, photoCount == 1 ? "1 photo" : "\(photoCount) photos", MediaLabels.bytes(item.job.bytes)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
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
            sheet = .share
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
        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).frame(height: actionHeight)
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
        return Button {
            stage.open(item.galleryURLs, at: number - 1) { shownPhoto = $0 }
        } label: {
            PhotoTile(url: url, maxPixelSize: large ? 1200 : 800, index: number - 1, stage: stage).contentShape(shape)
        }
        .buttonStyle(.plain)
        .contentShape(.contextMenuPreview, shape)
        .accessibilityLabel("Photo \(number) of \(count)")
        .contextMenu {
            ShareLink(item: url) { Label("Share photo", systemImage: "square.and.arrow.up") }
            if PhotoLibraryCompatibility.resource(forFilename: url.lastPathComponent) != nil {
                Button("Save to Photos", systemImage: "photo.badge.plus") {
                    Task { await store.saveToPhotos(urls: [url]) }
                }
            }
        }
    }
}

/// Reads how wide photos are for their height, without decoding them.
private enum PhotoShapes {
    static func ratios(of urls: [URL]) async -> [Double] {
        await Task.detached(priority: .userInitiated) { urls.map(ratio) }.value
    }

    @Sendable private static func ratio(of url: URL) -> Double {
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
