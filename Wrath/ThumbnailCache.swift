import Foundation
import ImageIO
import UIKit
import WrathCore

/// Small copies of pictures, from the web or from saved photos and videos. Each is read once, however many views ask for it.
actor ThumbnailCache {
    static let shared = ThumbnailCache()
    /// About twenty library cards or a gallery's tiles. iOS empties it when memory runs low.
    private static let memoryLimit = 64 * 1024 * 1024
    private static let fileLimit = 8 * 1024 * 1024

    private enum Original: Sendable {
        case file(URL)
        case data(Data)
    }
    private struct PendingImage {
        let id: UUID
        let task: Task<UIImage?, Never>
        var waiters: Set<UUID>
    }

    // NSCache is safe to use from any thread.
    private nonisolated(unsafe) let images = NSCache<NSString, UIImage>()
    private var session: URLSession
    private let cache: URLCache
    private var generation = 0
    private var pending: [String: PendingImage] = [:]

    init() {
        images.totalCostLimit = Self.memoryLimit
        cache = URLCache(memoryCapacity: 4 * 1024 * 1024, diskCapacity: 32 * 1024 * 1024, diskPath: "WrathThumbnails")
        session = Self.makeSession()
    }

    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        // Cache writes are owned by this actor so an in-flight response cannot
        // repopulate the cache after the user clears it.
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }

    var diskBytes: Int64 { Int64(cache.currentDiskUsage) }

    func clear() {
        generation += 1
        for request in pending.values { request.task.cancel() }
        pending.removeAll()
        session.invalidateAndCancel()
        images.removeAllObjects()
        cache.removeAllCachedResponses()
        session = Self.makeSession()
    }

    private static func pixelSize(_ requested: Int) -> Int { min(1200, max(64, requested)) }
    private static func key(_ url: URL, _ pixelSize: Int) -> String { "\(pixelSize)|\(url.absoluteString)" }

    /// The picture if it is in memory, without waiting.
    nonisolated func cached(_ url: URL, maxPixelSize: Int) -> UIImage? {
        images.object(forKey: Self.key(url, Self.pixelSize(maxPixelSize)) as NSString)
    }

    func image(for url: URL, maxPixelSize: Int) async -> UIImage? {
        guard !Task.isCancelled, url.isFileURL || ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return nil
        }
        let pixelSize = Self.pixelSize(maxPixelSize)
        let key = Self.key(url, pixelSize)
        if let cached = images.object(forKey: key as NSString) { return cached }
        let waiter = UUID()
        let request: PendingImage
        if var current = pending[key] {
            current.waiters.insert(waiter)
            pending[key] = current
            request = current
        } else {
            let requestGeneration = generation
            request = PendingImage(
                id: UUID(),
                task: Task { await loadImage(for: url, pixelSize: pixelSize, key: key, generation: requestGeneration) },
                waiters: [waiter])
            pending[key] = request
        }
        let image = await withTaskCancellationHandler {
            await request.task.value
        } onCancel: {
            Task { await self.release(waiter, for: key, requestID: request.id) }
        }
        release(waiter, for: key, requestID: request.id)
        return Task.isCancelled ? nil : image
    }

    private func release(_ waiter: UUID, for key: String, requestID: UUID) {
        guard var request = pending[key], request.id == requestID else { return }
        request.waiters.remove(waiter)
        if request.waiters.isEmpty {
            request.task.cancel()
            pending[key] = nil
        } else {
            pending[key] = request
        }
    }

    private func loadImage(for url: URL, pixelSize: Int, key: String, generation: Int) async -> UIImage? {
        var original = Original.file(url)
        var fetched: (URLRequest, CachedURLResponse)?
        if !url.isFileURL {
            let request = URLRequest(url: url)
            if let cached = cache.cachedResponse(for: request) {
                original = .data(cached.data)
            } else {
                guard let (data, response) = try? await session.data(for: request),
                    (response as? HTTPURLResponse)?.statusCode == 200, data.count < Self.fileLimit
                else { return nil }
                original = .data(data)
                fetched = (request, CachedURLResponse(response: response, data: data))
            }
        }
        guard let image = await Self.decode(original, pixelSize: pixelSize), generation == self.generation
        else { return nil }
        if let (request, response) = fetched { cache.storeCachedResponse(response, for: request) }
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        images.setObject(image, forKey: key as NSString, cost: cost)
        return image
    }

    /// Runs outside the actor, so pictures that are ready never wait for one that is still being decoded.
    @concurrent private static func decode(_ original: Original, pixelSize: Int) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        if case .file(let url) = original, GalleryFile.isVideo(url.lastPathComponent) {
            return try? await UIImage(cgImage: VideoFile.frame(of: url, maxPixelSize: pixelSize))
        }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let source =
            switch original {
            case .file(let url): CGImageSourceCreateWithURL(url as CFURL, options)
            case .data(let data): CGImageSourceCreateWithData(data as CFData, options)
            }
        return source.flatMap { $0.thumbnail(maxPixelSize: pixelSize) }.map { UIImage(cgImage: $0) }
    }
}

extension CGImageSource {
    /// The first image, turned upright, decoded now rather than when it is drawn, and no larger than needed.
    func thumbnail(maxPixelSize: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(
            self, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary)
    }
}
