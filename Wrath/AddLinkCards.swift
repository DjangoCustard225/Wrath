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
                .padding(.horizontal, Look.margin).padding(.top, 16).padding(.bottom, 24)
                .wrathScrollsUnderBottomBar()
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .wrathSoftScrollEdges()
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }
}

/// The prominent full-width action pinned to the bottom of an add-link page.
struct BottomBarActionButton: View {
    let title: String
    let systemImage: String
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CapsuleButtonTitle(title: title, systemImage: systemImage)
        }
        .buttonStyle(.borderedProminent).wrathButtonShape().controlSize(.large)
        .disabled(!enabled)
        .frame(maxWidth: 600).frame(maxWidth: .infinity)
        .padding(.horizontal, Look.margin).padding(.vertical, 12)
    }
}

/// The link field with its host, validation status and, where an account may be needed, the website's sign-in.
struct LinkSourceCard: View {
    @Binding var link: String
    let url: URL?
    let checked: Bool
    let signInSite: Website?
    let focus: FocusState<Bool>.Binding
    let submit: () -> Void
    let signIn: (Website) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "link").font(.title2).foregroundStyle(.orange)
                    .frame(width: 50, height: 50)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: Look.symbol))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Media link").font(.headline)
                    Text(url?.siteName ?? "Video, audio, or photos from a link")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Divider()
            TextField("Paste a media link", text: $link, axis: .vertical)
                .font(Look.rowFont).lineLimit(1...5)
                .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never)
                .autocorrectionDisabled().focused(focus).submitLabel(.next).onSubmit(submit)
                .accessibilityLabel("Media link")
            status.font(.caption)
            if let signInSite {
                Divider()
                SignInRow(site: signInSite) { signIn(signInSite) }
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

struct SignInRow: View {
    let site: Website
    let signIn: () -> Void
    @State private var signIns = SignInStore.shared

    private var connected: Bool { signIns.hasCookies(for: site) }

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(site.name + " account").font(.subheadline.weight(.medium))
                Text(connected ? "Cookies saved" : "Sign in if this link requires an account")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button(connected ? "Sign in again" : "Sign in", action: signIn).buttonStyle(.bordered)
        }
    }
}

/// What downloading a post or an album will save.
struct GalleryCard: View {
    let gallery: GalleryInfo

    var body: some View {
        let photos = gallery.count - gallery.videos
        DetailCardSection(title: gallery.videos == 0 ? "Photos" : photos == 0 ? "Videos" : "Photos and videos") {
            VStack(alignment: .leading, spacing: 14) {
                if photos > 0 {
                    LabeledContent("Photos", value: String(photos))
                    Divider()
                }
                if gallery.videos > 0 {
                    LabeledContent("Videos", value: String(gallery.videos))
                    Divider()
                }
                LabeledContent("Quality", value: "Original")
                Divider()
                Text("Saved together as one gallery in Library. Size is available after downloading.")
                    .font(.footnote).foregroundStyle(.secondary)
                if gallery.skippedVideos > 0 {
                    Divider()
                    Text("Some attachments in this post can’t be saved.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }.modifier(MediaCardStyle(padding: 16))
        }
    }
}
