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

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
                .navigationTitle("Wrath").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel).tint(.primary) }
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
                .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 24)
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

    /// Download Now takes the lead; the two buttons stay separate, with room between them. A playlist's videos are
    /// chosen in Wrath.
    private func actions(for link: URL) -> some View {
        VStack(spacing: 12) {
            if YouTubeLink.isCollection(link) {
                Button {
                    open(link, preset(startNow: false))
                } label: {
                    Label("Choose Videos in Wrath", systemImage: "checklist")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.borderedProminent)
            } else {
                singleVideoActions(for: link)
            }
        }
        .buttonBorderShape(.capsule).controlSize(.large)
        .padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 8)
    }

    @ViewBuilder private func singleVideoActions(for link: URL) -> some View {
        Button {
            open(link, preset(startNow: true))
        } label: {
            Label("Download Now", systemImage: "arrow.down.circle.fill")
                .font(.headline).frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.borderedProminent)
        Button {
            open(link, preset(startNow: false))
        } label: {
            Text("More Options in Wrath").font(.headline).frame(maxWidth: .infinity, minHeight: 28)
        }
        .secondaryAction()
    }

    private func preset(startNow: Bool) -> SharePreset {
        SharePreset(kind: kind, quality: kind == .video ? Quality(rawValue: quality) : nil, startNow: startNow)
    }
}

// The same look as Wrath's own screens (Compatibility.swift in the app, which the extension can't import).
extension View {
    /// Buttons at the bottom, with the content fading out behind them.
    @ViewBuilder fileprivate func bottomActions<Actions: View>(@ViewBuilder _ actions: () -> Actions) -> some View {
        #if WRATH_COMPATIBILITY
            self.safeAreaInset(edge: .bottom, spacing: 0) { actions().background(.bar) }
        #else
            self.safeAreaBar(edge: .bottom, spacing: 0, content: actions).scrollEdgeEffectStyle(.soft, for: .all)
        #endif
    }

    @ViewBuilder fileprivate func secondaryAction() -> some View {
        #if WRATH_COMPATIBILITY
            self.buttonStyle(.bordered)
        #else
            self.buttonStyle(.glass).tint(.primary)
        #endif
    }
}

/// The page's title and image when it has them, otherwise its address.
private struct LinkPreviewCard: View {
    let link: URL
    @State private var title: String?
    @State private var image: UIImage?
    @State private var loading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if image != nil || loading {
                Rectangle().fill(Color(uiColor: .tertiarySystemFill))
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else {
                            ProgressView()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title ?? host).font(.headline).lineLimit(3)
                Text(address).font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            .padding(.horizontal, 4).padding(.bottom, 4)
        }
        .modifier(ShareCardStyle(padding: 12))
        .accessibilityElement(children: .combine)
        .task(id: link) {
            loading = true
            title = nil
            image = nil
            let preview = await LinkPreview.load(for: link)
            guard !Task.isCancelled else { return }
            title = preview.title
            image = preview.imageData.flatMap(LinkPreview.image(from:))
            loading = false
        }
    }

    private var host: String { ShareAddress.host(link) }
    private var address: String { ShareAddress.display(link) }
}

/// Shared text with several links: pick the one to download.
private struct LinkChoices: View {
    let links: [URL]
    @Binding var selection: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(links.count) links found").font(.headline).padding(.horizontal, 2)
                .accessibilityAddTraits(.isHeader)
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

    private static let qualities = [0, 2160, 1440, 1080, 720, 480]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save as").font(.headline).padding(.horizontal, 2).accessibilityAddTraits(.isHeader)
            VStack(spacing: 16) {
                Picker("Save as", selection: $kind) {
                    Text("Video").tag(MediaKind.video)
                    Text("Audio").tag(MediaKind.audio)
                }
                .pickerStyle(.segmented)
                if kind == .video {
                    Divider()
                    LabeledContent("Quality") {
                        Picker("Quality", selection: $quality) {
                            ForEach(Self.qualities, id: \.self) { value in
                                Text(Quality(rawValue: value)?.label ?? "").tag(value)
                            }
                        }
                        .labelsHidden().pickerStyle(.menu).tint(.secondary)
                    }
                }
            }
            .font(.subheadline)
            .modifier(ShareCardStyle(padding: 16))
            Text("Wrath picks the closest quality the video offers. Photo posts save as photos.")
                .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 2)
        }
    }
}

private enum ShareAddress {
    static func host(_ link: URL) -> String { link.siteName ?? link.absoluteString }

    /// The link without its scheme, for showing rather than opening.
    static func display(_ link: URL) -> String {
        let text = link.absoluteString
        guard let scheme = link.scheme, text.hasPrefix(scheme + "://") else { return text }
        return String(text.dropFirst(scheme.count + 3))
    }
}

/// The card look of Wrath's add-link screen (MediaCardStyle in the app, which the extension can't import).
private struct ShareCardStyle: ViewModifier {
    var padding: CGFloat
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
        let shape = RoundedRectangle(cornerRadius: 22)
        content
            .padding(padding)
            .background(Self.fill, in: shape)
            .overlay { shape.strokeBorder(Self.border, lineWidth: 1) }
    }
}
