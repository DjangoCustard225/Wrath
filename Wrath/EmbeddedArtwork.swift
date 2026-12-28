import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import WrathCore

/// Downloads a source thumbnail and writes it as a JPEG for FFmpeg to embed.
enum EmbeddedArtwork {
    /// The website no longer has the picture, so asking again won't help. Social sites' picture links expire.
    struct Gone: LocalizedError {
        var errorDescription: String? { "The thumbnail is no longer available." }
    }

    static func prepare(url: URL?, destination: URL) async throws -> URL {
        guard let url, ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
            throw EngineFailure(
                message: "This source did not provide a thumbnail. Turn off Embed thumbnail to continue.")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (data, response) = try await URLSession.shared.data(for: request)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode
        if let status, [403, 404, 410].contains(status) { throw Gone() }
        guard status == 200, !data.isEmpty, data.count <= 8 * 1024 * 1024,
            let image = CGImageSourceCreateWithData(data as CFData, nil)?.thumbnail(maxPixelSize: maxPixelSize)
        else {
            throw EngineFailure(message: "Could not load the thumbnail. Retry or turn off Embed thumbnail.")
        }
        return try write(image, to: destination)
    }

    /// Saves a frame of a saved video as its thumbnail, for when the website's own picture is gone.
    static func frame(of video: URL, destination: URL) async throws -> URL {
        let asset = AVURLAsset(url: video)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        // Many videos open on a black or empty frame.
        let time = try await CMTimeMultiplyByRatio(asset.load(.duration), multiplier: 1, divisor: 10)
        return try write(await generator.image(at: time).image, to: destination)
    }

    private static let maxPixelSize = 1200

    private static func write(_ image: CGImage, to destination: URL) throws -> URL {
        guard
            let output = CGImageDestinationCreateWithURL(
                destination as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw EngineFailure(message: "Could not prepare the embedded thumbnail.") }
        CGImageDestinationAddImage(output, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(output) else {
            throw EngineFailure(message: "Could not prepare the embedded thumbnail.")
        }
        return destination
    }
}
