import AVFoundation

/// What a saved video looks like, without playing it.
enum VideoFile {
    /// A frame from early on. Many videos open on a black or empty one.
    static func frame(of url: URL, maxPixelSize: Int) async throws -> CGImage {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        let time = try await CMTimeMultiplyByRatio(asset.load(.duration), multiplier: 1, divisor: 10)
        return try await generator.image(at: time).image
    }

    /// Its size on screen, turned upright.
    static func size(of url: URL) async -> CGSize? {
        guard let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first,
            let (size, transform) = try? await track.load(.naturalSize, .preferredTransform)
        else { return nil }
        let turned = CGRect(origin: .zero, size: size).applying(transform)
        return turned.size
    }

    static func duration(of url: URL) async -> Double? {
        try? await AVURLAsset(url: url).load(.duration).seconds
    }
}
