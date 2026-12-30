import SwiftUI
import WrathCore

private struct ArtworkRequest: Hashable {
    let url: URL?
    let maxPixelSize: Int
}

struct MediaArtwork: View {
    let url: URL?
    let kind: MediaKind
    let maxPixelSize: Int
    /// Shows the whole picture with its own rounded corners, instead of filling the frame and cropping.
    var wholeCornerRadius: CGFloat?
    @State private var loaded: UIImage?

    /// The loaded picture, or at once the one the cache still has, so coming back to a screen shows no placeholder.
    private var image: UIImage? {
        loaded ?? url.flatMap { ThumbnailCache.shared.cached($0, maxPixelSize: maxPixelSize) }
    }

    var body: some View {
        let image = image
        // The image overlays a flexible rectangle so decoded dimensions never
        // change the row/card layout or overflow a grid column.
        Rectangle().fill(wholeCornerRadius != nil && image != nil ? .clear : Color(uiColor: .tertiarySystemFill))
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: wholeCornerRadius == nil ? .fill : .fit)
                        .clipShape(RoundedRectangle(cornerRadius: wholeCornerRadius ?? 0))
                } else {
                    Image(
                        systemName: kind == .images ? "photo.on.rectangle" : kind == .audio ? "waveform" : "play.fill"
                    ).foregroundStyle(.secondary)
                }
            }.clipped().accessibilityHidden(true)
            .task(id: ArtworkRequest(url: url, maxPixelSize: maxPixelSize)) {
                guard let url else {
                    loaded = nil
                    return
                }
                // Until it is here, the last one stays, which is the same picture when a download saves its own copy.
                let picture = await ThumbnailCache.shared.image(for: url, maxPixelSize: maxPixelSize)
                if !Task.isCancelled { loaded = picture }
            }
            // Only the cache, which has a limit, holds pictures that are out of sight.
            .onDisappear { loaded = nil }
    }
}
