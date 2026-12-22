import UIKit
import WrathCore

/// The running download as shown outside Wrath, in the Live Activity and the Picture in Picture window.
struct DownloadGlance {
    let id: UUID
    let progress: BackgroundDownloadProgress
    let state: JobState
    let paused: Bool
    /// The channel or website, or nil while App Lock is on.
    let source: String?
    let picture: UIImage?
    /// The picture as a JPEG small enough for a Live Activity.
    let thumbnail: Data?
    let waiting: Int
}

/// Loads the running download's thumbnail once, in the sizes a glance needs.
@MainActor final class GlanceArtwork {
    private(set) var picture: UIImage?
    private(set) var thumbnail: Data?
    private var url: URL?
    private var loading: Task<Void, Never>?

    func show(_ url: URL?) {
        guard url != self.url else { return }
        loading?.cancel()
        self.url = url
        picture = nil
        thumbnail = nil
        guard let url else { return }
        loading = Task {
            guard let image = await ThumbnailCache.shared.image(for: url, maxPixelSize: 480), !Task.isCancelled
            else { return }
            picture = image
            thumbnail = Self.smallJPEG(image)
        }
    }

    /// A Live Activity's whole state must fit in 4 KB, so this takes the best version under 2 KB.
    private static func smallJPEG(_ image: UIImage) -> Data? {
        for (width, quality) in [(160.0, 0.4), (160, 0.25), (128, 0.25), (96, 0.25), (64, 0.2)] {
            let size = CGSize(width: width, height: width * 9 / 16)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = true
            let data = UIGraphicsImageRenderer(size: size, format: format)
                .jpegData(withCompressionQuality: quality) { _ in
                    image.draw(in: image.filling(CGRect(origin: .zero, size: size)))
                }
            if data.count <= 2_000 { return data }
        }
        return nil
    }
}

extension UIImage {
    /// Where to draw this image so it fills `frame` without stretching.
    func filling(_ frame: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return frame }
        let scale = max(frame.width / size.width, frame.height / size.height)
        let filled = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(
            x: frame.midX - filled.width / 2, y: frame.midY - filled.height / 2, width: filled.width,
            height: filled.height)
    }
}
