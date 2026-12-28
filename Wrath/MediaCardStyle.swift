import SwiftUI

// Card chrome adapted from Quby's AppTheme.darkCard.
// Copyright (c) 2026 Ammar Haseeb. MIT license: Resources/Licenses/Quby.txt.
struct MediaCardStyle: ViewModifier {
    var padding: CGFloat = 12
    var cornerRadius: CGFloat = 22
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
}

/// The uppercase, tracked title used by Wrath's large capsule buttons.
struct CapsuleButtonTitle: View {
    let title: String
    var systemImage: String?

    var body: some View {
        // Not a Label: lists space its icon for a settings row.
        HStack(spacing: 8) {
            if let systemImage { Image(systemName: systemImage).accessibilityHidden(true) }
            Text(title.uppercased())
        }
        .font(.system(.subheadline, design: .rounded).weight(.semibold))
        .tracking(1.8).frame(maxWidth: .infinity, minHeight: 28)
        // VoiceOver reads uppercase text letter by letter in some languages.
        .accessibilityLabel(title)
    }
}
