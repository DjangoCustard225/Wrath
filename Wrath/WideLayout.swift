import SwiftUI

extension View {
    /// Keeps a scrolling page's content in a centered column on an iPad or a sideways iPhone, where full-width rows
    /// are hard to read across. The page itself still scrolls from edge to edge.
    func readableColumn() -> some View { modifier(ReadableColumn()) }

    /// Uses more of an iPad's height for a sheet with a lot to choose from.
    @ViewBuilder func tallSheet() -> some View {
        if #available(iOS 18, *) { self.presentationSizing(.page) } else { self }
    }
}

private struct ReadableColumn: ViewModifier {
    private static let widest: CGFloat = 700
    @State private var width: CGFloat = 0

    func body(content: Content) -> some View {
        content
            // Without a value, the system's own margins stay.
            .contentMargins(
                .horizontal, width > Self.widest + 40 ? (width - Self.widest) / 2 : nil, for: .scrollContent
            )
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
    }
}
