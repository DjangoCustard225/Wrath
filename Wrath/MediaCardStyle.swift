import SwiftUI

/// The sizes Wrath's own cards and rows share. Before iOS 26 they are those of Apple's lists at the time: small corners,
/// no outlines, and rows in the body font.
enum Look {
    #if WRATH_COMPATIBILITY
        static let margin: CGFloat = 16
        static let card: CGFloat = 10
        static let detailCard: CGFloat = 10
        static let picture: CGFloat = 6
        static let preview: CGFloat = 6
        static let thumbnail: CGFloat = 6
        static let symbol: CGFloat = 8
        static let rowFont = Font.body
        static let rowHeight: CGFloat = 44
        static let rowPadding: CGFloat = 11
        /// Above the first row of a card and below its last.
        static let rowsInset: CGFloat = 0
        static let headerSpacing: CGFloat = 7
        static let noteInset: CGFloat = 16
    #else
        static let margin: CGFloat = 18
        static let card: CGFloat = 22
        static let detailCard: CGFloat = 18
        static let picture: CGFloat = 16
        static let preview: CGFloat = 14
        static let thumbnail: CGFloat = 10
        static let symbol: CGFloat = 14
        static let rowFont = Font.subheadline
        static let rowHeight: CGFloat = 50
        static let rowPadding: CGFloat = 15
        static let rowsInset: CGFloat = 3
        static let headerSpacing: CGFloat = 12
        static let noteInset: CGFloat = 2
    #endif
}

/// The line between two rows of a card with 16 points of padding. Before iOS 26 lines reach the card's edge.
struct RowDivider: View {
    var body: some View {
        #if WRATH_COMPATIBILITY
            Divider().padding(.trailing, -16)
        #else
            Divider()
        #endif
    }
}

extension View {
    /// The title above a card.
    @ViewBuilder func sectionTitle() -> some View {
        #if WRATH_COMPATIBILITY
            self.font(.footnote).textCase(.uppercase).foregroundStyle(.secondary).padding(.horizontal, 16)
                .accessibilityAddTraits(.isHeader)
        #else
            self.font(.headline).padding(.horizontal, 2).accessibilityAddTraits(.isHeader)
        #endif
    }
}

// Card chrome adapted from Quby's AppTheme.darkCard.
// Copyright (c) 2026 Ammar Haseeb. MIT license: Resources/Licenses/Quby.txt.
struct MediaCardStyle: ViewModifier {
    var padding: CGFloat = 12
    var cornerRadius = Look.card
    #if WRATH_COMPATIBILITY
        func body(content: Content) -> some View {
            let shape = RoundedRectangle(cornerRadius: cornerRadius)
            content.padding(padding)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape).contentShape(shape)
        }
    #else
        // In dark mode iOS lightens a sheet's background, so cards there must be lighter still, not darker.
        // SwiftUI may resolve these off the main thread, hence @Sendable.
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
            let shape = RoundedRectangle(cornerRadius: cornerRadius)
            content
                .padding(padding)
                .background(Self.fill, in: shape)
                .overlay { shape.strokeBorder(Self.border, lineWidth: 1) }
                .contentShape(shape)
        }
    #endif
}

/// The title of Wrath's full-width buttons.
struct CapsuleButtonTitle: View {
    let title: String
    var systemImage: String?

    var body: some View {
        // Not a Label: lists space its icon for a settings row.
        HStack(spacing: 8) {
            if let systemImage { Image(systemName: systemImage).accessibilityHidden(true) }
            Text(title)
        }
        .font(.headline).frame(maxWidth: .infinity, minHeight: 28)
    }
}
