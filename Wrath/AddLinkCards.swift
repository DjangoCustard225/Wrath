import SwiftUI
import WrathCore

// Layout adapted from Quby’s AddTorrentView.
// Copyright (c) 2026 Ammar Haseeb. MIT license: Resources/Licenses/Quby.txt.

/// A scrolling, width-limited page on the grouped background used by the add-link flow.
struct AddLinkPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .frame(maxWidth: 600).frame(maxWidth: .infinity)
                .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .wrathSoftScrollEdges()
        .scrollDismissesKeyboard(.interactively)
    }
}

/// The prominent full-width action pinned to the bottom of an add-link page.
struct BottomBarActionButton: View {
    let title: String
    let systemImage: String
    /// A short note after the title, such as the download's size.
    var detail: String?
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Label(title, systemImage: systemImage).font(.headline)
                if let detail { Text(detail).font(.subheadline).monospacedDigit() }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 28)
        }
        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
        .disabled(!enabled)
        .frame(maxWidth: 600).frame(maxWidth: .infinity)
        .padding(.horizontal, 18).padding(.vertical, 12)
    }
}

/// The link field with its host, validation status and, for Reddit and Instagram, account access.
struct LinkSourceCard: View {
    @Binding var link: String
    let url: URL?
    let checked: Bool
    let socialSite: SocialPlatform?
    let focus: FocusState<Bool>.Binding
    let submit: () -> Void
    let connect: (SocialPlatform) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "link").font(.title2).foregroundStyle(.orange)
                    .frame(width: 50, height: 50)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Media link").font(.headline)
                    Text(url?.host() ?? "Video, audio, or photos from a link")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Divider()
            TextField("Paste a media link", text: $link, axis: .vertical)
                .font(.subheadline).lineLimit(1...5)
                .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never)
                .autocorrectionDisabled().focused(focus).submitLabel(.next).onSubmit(submit)
                .accessibilityLabel("Media link")
            status.font(.caption)
            if let socialSite {
                Divider()
                SocialAccessRow(site: socialSite) { connect(socialSite) }
            }
        }
        .modifier(MediaCardStyle(padding: 20))
    }

    @ViewBuilder private var status: some View {
        if checked {
            Label("Link checked", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        } else if !link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && url == nil {
            Label {
                Text("Enter a valid link")
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
    }
}

private struct SocialAccessRow: View {
    let site: SocialPlatform
    let connect: () -> Void
    @State private var access = SocialAccessStore.shared

    private var connected: Bool { access.cookieCounts[site, default: 0] > 0 }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(site.name + " access").font(.subheadline.weight(.medium))
                Text(connected ? "Cookies saved" : "Sign in if this link requires an account")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(connected ? "Reconnect" : "Connect", action: connect).buttonStyle(.bordered)
        }
    }
}

/// What a photo gallery download will save.
struct GalleryCard: View {
    let gallery: GalleryInfo

    var body: some View {
        DetailCardSection(title: "Photos") {
            VStack(alignment: .leading, spacing: 14) {
                LabeledContent("Images", value: String(gallery.count))
                Divider()
                LabeledContent("Quality", value: "Original")
                Divider()
                Text("Saved together as one gallery in Library. Size is available after downloading.")
                    .font(.footnote).foregroundStyle(.secondary)
                if gallery.skippedVideos > 0 {
                    Divider()
                    Text("This downloads images only. Video or unsupported linked attachments are not included.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.modifier(MediaCardStyle(padding: 16))
        }
    }
}
