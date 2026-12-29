import AppIntents
import SwiftUI
import WrathCore

// The shortcut's cards, which iOS shows over whatever app is open.

/// The cover on a card. iOS draws a card once, so the picture has to be in memory by then.
struct ShortcutCover: View {
    private static let pixelSize = 480
    let url: URL?
    let kind: MediaKind

    var body: some View {
        if let url, let picture = ThumbnailCache.shared.cached(url, maxPixelSize: Self.pixelSize) {
            // Whole, in its own shape.
            Image(uiImage: picture).resizable().scaledToFit().frame(maxWidth: 100, maxHeight: 60)
                .clipShape(.rect(cornerRadius: 10)).accessibilityHidden(true)
        } else {
            Image(systemName: kind == .images ? "photo.on.rectangle" : kind == .audio ? "waveform" : "play.fill")
                .foregroundStyle(.secondary).frame(width: 60, height: 60)
                .background(.fill.tertiary, in: .rect(cornerRadius: 10)).accessibilityHidden(true)
        }
    }

    static func load(_ url: URL, within limit: Duration) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { _ = await ThumbnailCache.shared.image(for: url, maxPixelSize: pixelSize) }
            group.addTask { try? await Task.sleep(for: limit) }
            await group.next()
            group.cancelAll()
        }
    }
}

private struct ShortcutHeader: View {
    let artwork: URL?
    let kind: MediaKind
    let title: String
    let details: String

    var body: some View {
        HStack(spacing: 14) {
            ShortcutCover(url: artwork, kind: kind)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(2)
                Text(details).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// What the shortcut saved.
struct ShortcutResultCard: View {
    let item: JobItem?

    var body: some View {
        if let item {
            VStack(spacing: 16) {
                ShortcutHeader(
                    artwork: item.libraryArtwork, kind: item.job.kind, title: item.job.title, details: details(item))
                #if !WRATH_COMPATIBILITY
                    buttons(for: item)
                #endif
            }
            .padding()
            .tint(.orange)
        }
    }

    private func details(_ item: JobItem) -> String {
        let job = item.job
        let kind =
            job.kind == .images
            ? MediaLabels.gallery(job.galleryFiles ?? []) : job.kind == .video ? item.downloadQuality : "Audio"
        return [kind, MediaLabels.duration(job.savedMediaInfo?.duration), MediaLabels.bytes(job.bytes)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    #if !WRATH_COMPATIBILITY
        private func buttons(for item: JobItem) -> some View {
            HStack(spacing: 10) {
                Button(intent: OpenDownloadIntent(download: item.id.uuidString)) {
                    ShortcutButtonLabel(title: "Open", symbol: "play.rectangle.on.rectangle")
                }
                // Asking for permission needs Wrath on screen, where Library offers this too.
                if item.isInPhotos {
                    ShortcutButtonLabel(title: "In Photos", symbol: "checkmark").foregroundStyle(.secondary)
                } else if PhotoLibrarySaver.isAllowed, PhotoLibraryCompatibility.canSave(item.job) {
                    Button(intent: AddToPhotosIntent(download: item.id.uuidString)) {
                        ShortcutButtonLabel(title: "Save to Photos", symbol: "photo.badge.plus")
                    }
                }
            }
            .buttonStyle(.plain)
        }
    #endif
}

#if !WRATH_COMPATIBILITY
    private struct ShortcutButtonLabel: View {
        let title: LocalizedStringKey
        let symbol: String

        var body: some View {
            Label(title, systemImage: symbol).font(.subheadline.weight(.semibold)).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(.fill.tertiary, in: .capsule)
                .contentShape(.capsule)
        }
    }

    /// The link's formats and qualities to choose from, above the Download button.
    private struct ShortcutOptionsCard: View {
        let options: ShortcutOptions
        /// Two or four line up under Video and Audio.
        private var columns: [GridItem] {
            let count = options.offered.count
            return Array(repeating: GridItem(.flexible(), spacing: 8), count: count == 4 ? 2 : min(count, 3))
        }

        var body: some View {
            VStack(spacing: 12) {
                ShortcutHeader(
                    artwork: options.availability.thumbnail, kind: options.kind, title: options.title,
                    details: options.details)
                if options.kinds.count > 1 {
                    HStack(spacing: 8) {
                        ForEach(options.kinds, id: \.self) { kind in
                            choice(kind.rawValue, isChosen: kind == options.kind) {
                                Label(kind.rawValue.capitalized, systemImage: kind == .audio ? "waveform" : "film")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                        }
                    }
                }
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(options.offered) { offered in
                        choice(offered.id, isChosen: offered == options.chosen) {
                            VStack(spacing: 1) {
                                Text(offered.label).font(.subheadline.weight(.semibold))
                                if let size = options.size(of: offered) {
                                    Text(size).font(.caption2).opacity(0.75)
                                }
                            }
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 52)
                        }
                    }
                }
            }
            .padding()
        }

        private func choice(_ id: String, isChosen: Bool, @ViewBuilder label: () -> some View) -> some View {
            Button(intent: ChooseDownloadOptionIntent(options: options.id, choice: id)) {
                label()
                    .foregroundStyle(isChosen ? Color.black : Color.primary)
                    .background(
                        isChosen ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.fill.tertiary),
                        in: .rect(cornerRadius: 12)
                    )
                    .contentShape(.rect(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
        }
    }

    /// Shows what to choose from. iOS runs this again after every tap.
    struct DownloadOptionsSnippet: SnippetIntent {
        static var title: LocalizedStringResource { "Download Options" }
        static var isDiscoverable: Bool { false }
        @Parameter(title: "Options") var options: String

        init() {}
        init(options: String) { self.options = options }

        @MainActor func perform() async throws -> some IntentResult & ShowsSnippetView {
            .result(view: ShortcutOptions.asking[options].map { ShortcutOptionsCard(options: $0) })
        }
    }

    /// Shows what was saved.
    struct DownloadResultSnippet: SnippetIntent {
        static var title: LocalizedStringResource { "Finished Download" }
        static var isDiscoverable: Bool { false }
        /// Nil if nothing was saved yet, for example because Wrath opened instead.
        @Parameter(title: "Download") var download: String?

        init() {}
        init(download: UUID?) { self.download = download?.uuidString }

        @MainActor func perform() async throws -> some IntentResult & ShowsSnippetView {
            let item = download.flatMap(DownloadStore.shared.savedItem)
            if let artwork = item?.libraryArtwork { await ShortcutCover.load(artwork, within: .seconds(2)) }
            return .result(view: ShortcutResultCard(item: item))
        }
    }

    struct ChooseDownloadOptionIntent: AppIntent {
        static var title: LocalizedStringResource { "Choose Download Option" }
        static var isDiscoverable: Bool { false }
        @Parameter(title: "Options") var options: String
        /// A media kind, or a `ShortcutChoice`.
        @Parameter(title: "Choice") var choice: String

        init() {}
        init(options: String, choice: String) {
            self.options = options
            self.choice = choice
        }

        @MainActor func perform() async throws -> some IntentResult {
            let options = ShortcutOptions.asking[options]
            if let kind = MediaKind(rawValue: choice) {
                options?.choose(kind)
            } else if let choice = ShortcutChoice(id: choice) {
                options?.choose(choice)
            }
            return .result()
        }
    }

    struct OpenDownloadIntent: AppIntent {
        static var title: LocalizedStringResource { "Open Download" }
        static var isDiscoverable: Bool { false }
        static var supportedModes: IntentModes { .foreground }
        @Parameter(title: "Download") var download: String

        init() {}
        init(download: String) { self.download = download }

        @MainActor func perform() async throws -> some IntentResult {
            DownloadStore.shared.itemToOpen = UUID(uuidString: download)
            return .result()
        }
    }

    struct AddToPhotosIntent: AppIntent {
        static var title: LocalizedStringResource { "Add Download to Photos" }
        static var isDiscoverable: Bool { false }
        @Parameter(title: "Download") var download: String

        init() {}
        init(download: String) { self.download = download }

        @MainActor func perform() async throws -> some IntentResult {
            guard let item = DownloadStore.shared.savedItem(download), !item.isInPhotos else { return .result() }
            do { _ = try await PhotoLibrarySaver.save(item.savedURLs) } catch {
                throw DownloadLinkError.failed(error.localizedDescription)
            }
            item.isInPhotos = true
            return .result()
        }
    }
#endif
