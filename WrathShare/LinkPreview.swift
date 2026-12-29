import Foundation
import ImageIO
@preconcurrency import LinkPresentation
import UIKit
import UniformTypeIdentifiers
import WrathCore

/// The title and image a web page offers for link previews, like the ones Messages shows.
struct LinkPreview: Sendable {
    let title: String?
    let imageData: Data?

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 8
        return URLSession(configuration: configuration)
    }()

    /// The website's own answer about the page, which is quicker and more exact than reading the page.
    static func info(about link: URL) async -> PageInfo? {
        guard let address = PageInfo.address(for: link), let answer = await data(at: address) else { return nil }
        return PageInfo(answer: answer, about: link)
    }

    /// The first of `addresses` that has a picture.
    static func image(at addresses: [URL]) async -> UIImage? {
        for address in addresses where !Task.isCancelled {
            if let data = await data(at: address), let image = await image(from: data) { return image }
        }
        return nil
    }

    private static func data(at address: URL) async -> Data? {
        guard let (data, response) = try? await session.data(from: address),
            (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return data
    }

    /// Waits a few seconds at most; a page that doesn't answer shows its address instead.
    @MainActor static func load(for url: URL) async -> LinkPreview {
        await withCheckedContinuation { continuation in
            fetch(url) { continuation.resume(returning: $0) }
        }
    }

    /// A small image for the share sheet, which has little memory to spare.
    @concurrent static func image(from data: Data) async -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1080,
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
            // A page with only an icon shows no picture, as an icon that large would be a blur.
            guard let images = metadata?.imageProvider else {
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
