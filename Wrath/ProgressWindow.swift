import AVKit
import UIKit
import os

/// The download's progress as a Picture in Picture video. iOS opens it when you leave Wrath, and its play and
/// pause button pauses the download.
@MainActor final class ProgressWindow: NSObject {
    private final class VideoView: UIView {
        override static var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }
        var video: AVSampleBufferDisplayLayer { layer as! AVSampleBufferDisplayLayer }
    }

    private static let size = CGSize(width: 640, height: 240)
    private let view = VideoView(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
    private var controller: AVPictureInPictureController?
    private var foregroundObserver: (any NSObjectProtocol)?
    /// Read by iOS through the delegate, which doesn't promise to call on the main thread.
    private let paused = OSAllocatedUnfairLock(initialState: false)
    private let setPlaying: @MainActor @Sendable (Bool) -> Void

    init(setPlaying: @escaping @MainActor @Sendable (Bool) -> Void) {
        self.setPlaying = setPlaying
        super.init()
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.video.videoGravity = .resizeAspect
        attach()
        let source = AVPictureInPictureController.ContentSource(
            sampleBufferDisplayLayer: view.video, playbackDelegate: self)
        let controller = AVPictureInPictureController(contentSource: source)
        controller.requiresLinearPlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        self.controller = controller
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.controller?.stopPictureInPicture() }
        }
    }

    /// Opens the window now, instead of when you leave Wrath.
    func open() { controller?.startPictureInPicture() }

    func close() {
        if let foregroundObserver { NotificationCenter.default.removeObserver(foregroundObserver) }
        foregroundObserver = nil
        controller?.stopPictureInPicture()
        controller = nil
        view.removeFromSuperview()
    }

    func show(_ glance: DownloadGlance) {
        if view.window == nil { attach() }
        let changed = paused.withLock { value in
            defer { value = glance.paused }
            return value != glance.paused
        }
        if changed { controller?.invalidatePlaybackState() }
        let renderer = view.video.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding { renderer.flush() }
        guard renderer.isReadyForMoreMediaData, let frame = Self.frame(glance) else { return }
        renderer.enqueue(frame)
    }

    /// Picture in Picture needs the video in the app's window. It sits behind everything, out of sight.
    private func attach() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.windowLevel == .normal && !$0.isHidden }
        window?.insertSubview(view, at: 0)
    }

    // MARK: - Drawing

    private static func frame(_ glance: DownloadGlance) -> CMSampleBuffer? {
        var pixels: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary
        CVPixelBufferCreate(
            nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attributes, &pixels)
        guard let pixels else { return nil }
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(pixels), width: Int(size.width), height: Int(size.height),
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // UIKit draws from the top left.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(context)
        draw(glance)
        UIGraphicsPopContext()

        guard let format = try? CMVideoFormatDescription(imageBuffer: pixels) else { return nil }
        let timing = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
            decodeTimeStamp: .invalid)
        let sample = try? CMSampleBuffer(imageBuffer: pixels, formatDescription: format, sampleTiming: timing)
        if let sample,
            let list = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true)
                as? [NSMutableDictionary]
        {
            list.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        return sample
    }

    private static func draw(_ glance: DownloadGlance) {
        let progress = glance.progress
        UIColor(white: 0.08, alpha: 1).setFill()
        UIRectFill(CGRect(origin: .zero, size: size))

        var left = 28.0
        if let picture = glance.picture {
            let frame = CGRect(x: left, y: 28, width: 176, height: 99)
            UIGraphicsGetCurrentContext()?.saveGState()
            UIBezierPath(roundedRect: frame, cornerRadius: 14).addClip()
            picture.draw(in: picture.filling(frame))
            UIGraphicsGetCurrentContext()?.restoreGState()
            left = frame.maxX + 22
        }
        let width = size.width - left - 28
        text(
            progress.title, in: CGRect(x: left, y: 28, width: width, height: 72), size: 28, weight: .semibold, lines: 2)
        let source = glance.waiting > 0 ? "\(glance.waiting) more in Up Next" : glance.source
        text(source ?? "", in: CGRect(x: left, y: 102, width: width, height: 28), size: 21, color: .lightGray)

        let bar = CGRect(x: 28, y: 152, width: size.width - 56, height: 12)
        UIColor.systemOrange.withAlphaComponent(0.25).setFill()
        UIBezierPath(roundedRect: bar, cornerRadius: 6).fill()
        if let fraction = progress.fraction, fraction > 0 {
            (glance.paused ? UIColor.lightGray : .systemOrange).setFill()
            var filled = bar
            filled.size.width = max(bar.height, bar.width * fraction)
            UIBezierPath(roundedRect: filled, cornerRadius: 6).fill()
        }
        text(
            progress.subtitle, in: CGRect(x: 28, y: 180, width: size.width - 56, height: 32), size: 23,
            color: .lightGray)
    }

    private static func text(
        _ string: String, in frame: CGRect, size: CGFloat, weight: UIFont.Weight = .regular,
        color: UIColor = .white, lines: Int = 1
    ) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        (string as NSString).draw(
            with: frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: [
                .font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: weight), .foregroundColor: color,
                .paragraphStyle: style,
            ], context: nil)
    }
}

extension ProgressWindow: AVPictureInPictureSampleBufferPlaybackDelegate {
    nonisolated func pictureInPictureController(_: AVPictureInPictureController, setPlaying playing: Bool) {
        Task { @MainActor in setPlaying(playing) }
    }

    // An endless range shows the window as live, without a scrubber.
    nonisolated func pictureInPictureControllerTimeRangeForPlayback(_: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .negativeInfinity, duration: .positiveInfinity)
    }

    nonisolated func pictureInPictureControllerIsPlaybackPaused(_: AVPictureInPictureController) -> Bool {
        paused.withLock { $0 }
    }

    nonisolated func pictureInPictureController(
        _: AVPictureInPictureController, didTransitionToRenderSize _: CMVideoDimensions
    ) {}

    nonisolated func pictureInPictureController(
        _: AVPictureInPictureController, skipByInterval _: CMTime, completion completionHandler: @escaping () -> Void
    ) { completionHandler() }
}
