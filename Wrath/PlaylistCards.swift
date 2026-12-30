import SwiftUI
import WrathCore

/// Leads from one video to the playlist it was opened from.
struct PlaylistLinkRow: View {
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Image(systemName: "list.and.film").foregroundStyle(.orange).accessibilityHidden(true)
                Text("Choose from the whole playlist").frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .font(Look.rowFont).foregroundStyle(.primary)
            .modifier(MediaCardStyle(padding: 16))
        }
        .buttonStyle(.plain)
    }
}

/// A playlist's videos, with the ones to download ticked. Rows load as they scroll into view, because a channel
/// can have hundreds.
struct PlaylistCard: View {
    let playlist: PlaylistInfo
    /// The places of videos already in the library.
    let saved: Set<Int>
    @Binding var skipped: Set<Int>

    static func count(_ videos: Int) -> String { videos == 1 ? "1 video" : "\(videos) videos" }

    private var note: String? {
        let parts = [
            playlist.unavailable == 0
                ? nil : Self.count(playlist.unavailable) + " can’t be downloaded: private, deleted or live.",
            playlist.more ? "Only the first \(playlist.videos.count) are listed." : nil,
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.count(playlist.videos.count)).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(skipped.isEmpty ? "Deselect all" : "Select all") {
                    skipped = skipped.isEmpty ? Set(playlist.videos.map(\.item)) : []
                }
                .font(.subheadline)
            }
            .padding(.horizontal, 2)
            LazyVStack(spacing: 0) {
                ForEach(playlist.videos) { video in
                    if video.item != playlist.videos.first?.item { Divider() }
                    PlaylistVideoRow(
                        video: video, saved: saved.contains(video.item), selected: !skipped.contains(video.item)
                    ) {
                        skipped.formSymmetricDifference([video.item])
                    }
                }
            }
            .modifier(MediaCardStyle(padding: 0))
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary).padding(.horizontal, Look.noteInset) }
        }
        .sensoryFeedback(.selection, trigger: skipped)
    }
}

private struct PlaylistVideoRow: View {
    let video: PlaylistVideo
    let saved: Bool
    let selected: Bool
    let toggle: () -> Void

    private var details: String {
        [MediaLabels.duration(video.duration), video.author, saved ? "In Library" : nil]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                if video.thumbnail != nil {
                    MediaArtwork(url: video.thumbnail, kind: .video, maxPixelSize: 320, wholeCornerRadius: 8)
                        .frame(width: 80, height: 45).clipShape(RoundedRectangle(cornerRadius: 8))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(video.name).font(.subheadline).lineLimit(2)
                    if !details.isEmpty {
                        Text(details).font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(selected ? Color.orange : Color.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
