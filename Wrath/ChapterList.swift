import SwiftUI
import WrathCore

/// The chapters of a saved file. Tapping one plays from there.
struct ChapterList: View {
    let chapters: [SavedChapter]
    let play: (SavedChapter) -> Void
    @State private var showsAll = false
    private static let few = 6

    var body: some View {
        // Not worth a button for just one more.
        let shortened = !showsAll && chapters.count > Self.few + 1
        LazyVStack(spacing: 0) {
            ForEach(shortened ? 0..<Self.few : chapters.indices, id: \.self) { index in
                if index > 0 { RowDivider() }
                row(chapters[index])
            }
            if shortened {
                RowDivider()
                Button {
                    withAnimation(.snappy) { showsAll = true }
                } label: {
                    Text("Show all \(chapters.count) chapters").font(Look.rowFont.weight(.medium))
                        .frame(maxWidth: .infinity).padding(.vertical, 15).contentShape(Rectangle())
                }
            }
        }
        .padding(.horizontal, 16).modifier(MediaCardStyle(padding: 0, cornerRadius: Look.detailCard))
    }

    private func row(_ chapter: SavedChapter) -> some View {
        Button {
            play(chapter)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                // As wide as the last time, so that the titles line up.
                ZStack(alignment: .trailing) {
                    Text(MediaLabels.time(chapters.last?.start ?? 0)).hidden()
                    Text(MediaLabels.time(chapter.start)).foregroundStyle(.tint)
                }
                .fontWeight(.medium).monospacedDigit().fixedSize()
                Text(chapter.title).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(Look.rowFont).padding(.vertical, min(Look.rowPadding, 13)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(chapter.title), \(MediaLabels.time(chapter.start))")
        .accessibilityHint("Plays from here")
    }
}
