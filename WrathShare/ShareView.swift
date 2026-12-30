import Observation
import SwiftUI
import WrathCore

/// The links found in what was shared, and which one to download.
@Observable @MainActor final class ShareModel {
    /// Nil while the shared items are read.
    private(set) var links: [URL]?
    var selected: URL?

    func show(_ links: [URL]) {
        self.links = links
        selected = links.first
    }
}

/// Mirrors the options page of Wrath's add-link screen: a preview of the link, the format, and the actions
/// pinned to the bottom.
struct ShareView: View {
    @Bindable var model: ShareModel
    let open: (URL, SharePreset) -> Void
    let cancel: () -> Void
    // The extension keeps its own last choice; Wrath's settings live in the app's container.
    @AppStorage("shareKind") private var kind = MediaKind.video
    @AppStorage("shareQuality") private var quality = Quality.fullHD.rawValue
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                .navigationTitle("Wrath").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel).cancelTint() }
                }
        }
        .tint(.orange)
        .scrollIndicators(.hidden)
    }

    @ViewBuilder private var content: some View {
        if let links = model.links, let link = model.selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    LinkPreviewCard(link: link)
                    if links.count > 1 { LinkChoices(links: links, selection: $model.selected) }
                    FormatChoices(kind: $kind, quality: $quality)
                }
                .frame(maxWidth: 600).frame(maxWidth: .infinity)
                .padding(.horizontal, Look.margin).padding(.top, 16).padding(.bottom, 24)
                .scrollsUnderActions()
            }
            .bottomActions { actions(for: link) }
        } else if model.links == nil {
            ProgressView()
        } else {
            ContentUnavailableView(
                "No link found", systemImage: "link.badge.plus",
                description: Text("Share a web link, or text that contains one, to download it with Wrath."))
        }
    }

    /// Download now takes the lead; the two buttons stay separate, with room between them. A playlist's videos are
    /// chosen in Wrath.
    private func actions(for link: URL) -> some View {
        // Next to each other on an iPhone held sideways, which has little height.
        let layout = height == .compact ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 12))
        return layout {
            if YouTubeLink.isCollection(link) {
                Button {
                    open(link, preset(startNow: false))
                } label: {
                    Label("Choose videos in Wrath", systemImage: "checklist")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.borderedProminent)
            } else {
                singleVideoActions(for: link)
            }
        }
        .largeButtonShape().controlSize(.large)
        .frame(maxWidth: 600).frame(maxWidth: .infinity)
        .padding(.horizontal, Look.margin).padding(.top, 12).padding(.bottom, 8)
    }

    @ViewBuilder private func singleVideoActions(for link: URL) -> some View {
        Button {
            open(link, preset(startNow: true))
        } label: {
            Label("Download now", systemImage: "arrow.down.circle.fill")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.borderedProminent)
        Button {
            open(link, preset(startNow: false))
        } label: {
            Text("More options in Wrath").font(.headline).frame(maxWidth: .infinity, minHeight: 28)
        }
        .secondaryAction()
    }

    private func preset(startNow: Bool) -> SharePreset {
        SharePreset(kind: kind, quality: kind == .video ? Quality(rawValue: quality) : nil, startNow: startNow)
    }
}

// The same look as Wrath's own screens (Compatibility.swift in the app, which the extension can't import).
extension View {
    /// Buttons at the bottom, over the content.
    @ViewBuilder fileprivate func bottomActions<Actions: View>(@ViewBuilder _ actions: () -> Actions) -> some View {
        #if WRATH_COMPATIBILITY
            self.modifier(BottomBar(bar: actions()))
        #else
            self.safeAreaBar(edge: .bottom, spacing: 0, content: actions).scrollEdgeEffectStyle(.soft, for: .all)
        #endif
    }

    @ViewBuilder fileprivate func secondaryAction() -> some View {
        #if WRATH_COMPATIBILITY
            self.buttonStyle(.bordered).tint(.gray).foregroundStyle(.primary)
        #else
            self.buttonStyle(.glass).tint(.primary)
        #endif
    }
}

/// The sizes of the app's cards and rows (Look in the app).
private enum Look {
    #if WRATH_COMPATIBILITY
        static let margin: CGFloat = 16
        static let card: CGFloat = 10
        static let preview: CGFloat = 6
        static let rowFont = Font.body
        static let headerSpacing: CGFloat = 7
        static let noteInset: CGFloat = 16
    #else
        static let margin: CGFloat = 18
        static let card: CGFloat = 22
        static let preview: CGFloat = 14
        static let rowFont = Font.subheadline
        static let headerSpacing: CGFloat = 12
        static let noteInset: CGFloat = 2
    #endif
}

extension View {
    @ViewBuilder fileprivate func sectionTitle() -> some View {
        #if WRATH_COMPATIBILITY
            self.font(.footnote).textCase(.uppercase).foregroundStyle(.secondary).padding(.horizontal, 16)
                .accessibilityAddTraits(.isHeader)
        #else
            self.font(.headline).padding(.horizontal, 2).accessibilityAddTraits(.isHeader)
        #endif
    }

    @ViewBuilder fileprivate func cancelTint() -> some View {
        #if WRATH_COMPATIBILITY
            self
        #else
            self.tint(.primary)
        #endif
    }

    @ViewBuilder fileprivate func largeButtonShape() -> some View {
        #if WRATH_COMPATIBILITY
            self.buttonBorderShape(.automatic)
        #else
            self.buttonBorderShape(.capsule)
        #endif
    }

    /// For the content of the scrolling page above `bottomActions`.
    @ViewBuilder fileprivate func scrollsUnderActions() -> some View {
        #if WRATH_COMPATIBILITY
            self.modifier(BottomBarReach())
        #else
            self
        #endif
    }
}

#if WRATH_COMPATIBILITY
    extension EnvironmentValues {
        @Entry fileprivate var contentUnderBottomBar = Binding.constant(false)
    }

    /// Buttons at the bottom of a page, on the background iOS gives its own bars there: a blur with a line above it, while
    /// there is content underneath.
    private struct BottomBar<Bar: View>: ViewModifier {
        let bar: Bar
        @State private var hasContentUnderneath = false

        func body(content: Content) -> some View {
            content
                .environment(\.contentUnderBottomBar, $hasContentUnderneath)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    bar.background {
                        Rectangle().fill(.bar).overlay(alignment: .top) { Divider() }
                            .ignoresSafeArea(edges: .bottom)
                            .opacity(hasContentUnderneath ? 1 : 0)
                            .animation(.easeInOut(duration: 0.15), value: hasContentUnderneath)
                    }
                }
        }
    }

    private struct BottomBarReach: ViewModifier {
        @Environment(\.contentUnderBottomBar) private var isUnderBar

        func body(content: Content) -> some View {
            content.onGeometryChange(for: Bool.self) { page in
                guard let visible = page.bounds(of: .scrollView) else { return false }
                return page.size.height > visible.maxY + 1
            } action: {
                isUnderBar.wrappedValue = $0
            }
        }
    }
#endif

/// The page's title, author and image when it has them, otherwise its address.
private struct LinkPreviewCard: View {
    let link: URL
    @State private var title: String?
    @State private var author: String?
    @State private var image: UIImage?
    @State private var loading = true
    @Environment(\.verticalSizeClass) private var height

    var body: some View {
        let layout =
            height == .compact
            ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
        layout {
            if image != nil || loading {
                PreviewPicture(image: image).frame(maxWidth: height == .compact ? 180 : .infinity)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title ?? host).font(.headline).lineLimit(2)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 4).padding(.vertical, image != nil || loading ? 0 : 4).padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .modifier(ShareCardStyle(padding: 12))
        .accessibilityElement(children: .combine)
        .task(id: link) { await load() }
    }

    private var host: String { ShareAddress.host(link) }
    private var detail: String {
        guard title != nil else { return ShareAddress.display(link) }
        return [author, host].compactMap { $0 }.joined(separator: " · ")
    }

    private func load() async {
        loading = true
        title = nil
        author = nil
        image = nil
        let info = await LinkPreview.info(about: link)
        guard !Task.isCancelled else { return }
        title = info?.title ?? info?.author
        author = info?.title == nil ? nil : info?.author
        var picture = await LinkPreview.image(at: info?.pictures ?? [])
        if picture == nil, !Task.isCancelled {
            let page = await LinkPreview.load(for: link)
            if let data = page.imageData { picture = await LinkPreview.image(from: data) }
            guard !Task.isCancelled else { return }
            title = title ?? page.title
        }
        guard !Task.isCancelled else { return }
        withAnimation(.smooth) {
            image = picture
            loading = false
        }
    }
}

/// The whole picture. A wide one fills the space; a tall or square one stands in front of a blurred copy of itself.
private struct PreviewPicture: View {
    let image: UIImage?

    var body: some View {
        Rectangle().fill(Color(uiColor: .tertiarySystemFill))
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image {
                    let filling = Image(uiImage: image).resizable().scaledToFill()
                    if image.size.width >= image.size.height * 1.3 {
                        filling
                    } else {
                        filling.blur(radius: 24, opaque: true).overlay(.black.opacity(0.3))
                    }
                } else {
                    ProgressView()
                }
            }
            .overlay {
                if let image, image.size.width < image.size.height * 1.3 {
                    Image(uiImage: image).resizable().scaledToFit()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Look.preview))
            .accessibilityHidden(true)
    }
}

/// Shared text with several links: pick the one to download.
private struct LinkChoices: View {
    let links: [URL]
    @Binding var selection: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Look.headerSpacing) {
            Text("\(links.count) links found").sectionTitle()
            VStack(spacing: 0) {
                ForEach(Array(links.enumerated()), id: \.element) { index, link in
                    if index > 0 { Divider() }
                    Button {
                        selection = link
                    } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(ShareAddress.host(link)).font(.subheadline.weight(.medium))
                                Text(ShareAddress.display(link)).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: link == selection ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(link == selection ? Color.orange : Color.secondary)
                        }
                        .padding(.vertical, 12).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(link == selection ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .modifier(ShareCardStyle(padding: 0))
        }
    }
}

/// Video or audio, and the video quality, as on Wrath's options page.
private struct FormatChoices: View {
    @Binding var kind: MediaKind
    @Binding var quality: Int

    private static let videoNote = "Wrath picks the closest quality the video offers."
    private static let audioNote = "Wrath uses the audio format from its settings."

    var body: some View {
        VStack(alignment: .leading, spacing: Look.headerSpacing) {
            Text("Save as").sectionTitle()
            VStack(spacing: 16) {
                Picker("Save as", selection: $kind) {
                    Text("Video").tag(MediaKind.video)
                    Text("Audio").tag(MediaKind.audio)
                }
                .pickerStyle(.segmented)
                if kind == .video {
                    Divider()
                    HStack {
                        // The menu is already called this.
                        Text("Quality").accessibilityHidden(true)
                        Spacer()
                        Picker("Quality", selection: $quality) {
                            ForEach(Quality.common(), id: \.self) { Text($0.label).tag($0.rawValue) }
                        }
                        .labelsHidden().pickerStyle(.menu).tint(.secondary)
                    }
                }
            }
            .font(Look.rowFont)
            .modifier(ShareCardStyle(padding: 16))
            Text((kind == .video ? Self.videoNote : Self.audioNote) + " Photo posts save as photos.")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, Look.noteInset)
        }
    }
}

private enum ShareAddress {
    /// The website, such as "youtube.com" for its mobile version too.
    static func host(_ link: URL) -> String { String(short(link.host() ?? link.absoluteString)) }

    /// The whole link, for showing rather than opening.
    static func display(_ link: URL) -> String { String(short(link.absoluteString)) }

    private static func short(_ address: String) -> Substring {
        address.trimmingPrefix(#/(https?:\/\/)?((www|m|mobile)\.)?/#.ignoresCase())
    }
}

/// The card look of Wrath's add-link screen (MediaCardStyle in the app, which the extension can't import).
private struct ShareCardStyle: ViewModifier {
    var padding: CGFloat
    #if WRATH_COMPATIBILITY
        func body(content: Content) -> some View {
            content.padding(padding)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Look.card))
        }
    #else
        private static let fill = Color(
            uiColor: UIColor { @Sendable traits in
                guard traits.userInterfaceStyle == .dark else { return .white }
                return traits.userInterfaceLevel == .elevated
                    ? .secondarySystemGroupedBackground : UIColor(white: 0.08, alpha: 1)
            })
        private static let border = Color(
            uiColor: UIColor { @Sendable traits in
                guard traits.userInterfaceStyle == .dark else { return UIColor(white: 0, alpha: 0.1) }
                return UIColor(white: 1, alpha: traits.userInterfaceLevel == .elevated ? 0.08 : 0.22)
            })

        func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: Look.card)
            content
                .padding(padding)
                .background(Self.fill, in: shape)
                .overlay { shape.strokeBorder(Self.border, lineWidth: 1) }
        }
    #endif
}
