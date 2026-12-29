import SwiftUI

/// The text of a saved post, shortened to a few lines until More is tapped.
struct CaptionText: View {
    let text: String
    @State private var showsAll = false
    @State private var isCut = false
    private static let few = 4
    /// Without empty lines, which would only leave gaps in so little space.
    private var preview: String { text.replacingOccurrences(of: "\n\n", with: "\n") }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(showsAll ? text : preview).lineLimit(showsAll ? nil : Self.few).fixedSize(
                horizontal: false, vertical: true
            )
            .textSelection(.enabled)
            .background {
                // All of it only fits in the space of the shortened text if nothing was cut.
                if !showsAll {
                    ViewThatFits(in: .vertical) {
                        Text(preview).hidden().onAppear { isCut = false }
                        Color.clear.onAppear { isCut = true }
                    }.accessibilityHidden(true)
                }
            }
            if isCut || showsAll {
                Button(showsAll ? "Less" : "More") { withAnimation(.snappy) { showsAll.toggle() } }
                    .fontWeight(.medium).foregroundStyle(.tint).contentShape(Rectangle())
                    .accessibilityLabel(showsAll ? "Show less of the caption" : "Show the whole caption")
            }
        }
        .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
    }
}
