import Foundation
import ImageIO
@preconcurrency import LinkPresentation
import UIKit
import UniformTypeIdentifiers

/// The title and image a web page offers for link previews, like the ones Messages shows.
struct LinkPreview: Sendable {
    let title: String?
    let imageData: Data?

    /// Waits a few seconds at most; a page that doesn't answer shows its address instead.
    @MainActor static func load(for url: URL) async -> LinkPreview {
        await withCheckedContinuation { continuation in
            fetch(url) { continuation.resume(returning: $0) }
        }
    }

    /// A small image for the share sheet, which has little memory to spare.
    static func image(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 900,
                ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }

    @MainActor private static func fetch(_ url: URL, completion: @escaping @Sendable (LinkPreview) -> Void) {
        let provider = Fetcher()
        provider.metadata.timeout = 6
        // LinkPresentation calls back on background queues. @Sendable keeps these closures off the main actor,
        // which Swift 6 would otherwise enforce by stopping the extension.
        provider.metadata.startFetchingMetadata(for: url) { @Sendable metadata, _ in
            withExtendedLifetime(provider) {}
            let title = metadata?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let shownTitle = title?.isEmpty == false ? title : nil
            guard let images = metadata?.imageProvider ?? metadata?.iconProvider else {
                completion(LinkPreview(title: shownTitle, imageData: nil))
                return
            }
            _ = images.loadDataRepresentation(for: .image) { @Sendable data, _ in
                completion(LinkPreview(title: shownTitle, imageData: data))
            }
        }
    }

    /// Keeps the provider alive until it calls back. It is only used by that one request.
    private final class Fetcher: @unchecked Sendable {
        let metadata = LPMetadataProvider()
    }
}
