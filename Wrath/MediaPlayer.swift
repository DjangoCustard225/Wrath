import AVKit
import WrathCore

/// Plays saved videos and audio in Apple's full-screen player, with its speed, AirPlay, subtitle and
/// Picture in Picture controls.
@MainActor final class MediaPlayer: NSObject {
    static let shared = MediaPlayer()
    /// Kept while the player is open, including in Picture in Picture, when nothing else holds on to it.
    private var controller: AVPlayerViewController?
    private var onClose: (() -> Void)?
    private var inWindow = false

    /// Returns false when iOS can't play the file, such as most Matroska and WebM files.
    /// - Parameter staysInApp: Keeps the media out of Picture in Picture, which App Lock couldn't cover.
    func play(_ item: JobItem, staysInApp: Bool, onClose: @escaping () -> Void) async -> Bool {
        guard let url = item.fileURL else { return false }
        let asset = AVURLAsset(url: url)
        guard (try? await asset.load(.isPlayable)) == true else { return false }
        let artwork = await Self.artwork(of: item)
        guard let presenter = Self.topController(), !(presenter is AVPlayerViewController) else { return true }
        close()

        let playerItem = AVPlayerItem(asset: asset)
        playerItem.externalMetadata = Self.metadata(for: item.job, artwork: artwork)
        let player = AVPlayer(playerItem: playerItem)
        let controller = AVPlayerViewController()
        controller.player = player
        controller.delegate = self
        controller.allowsPictureInPicturePlayback = item.job.kind == .video && !staysInApp
        if item.job.kind == .audio, let artwork, let overlay = controller.contentOverlayView {
            Self.show(artwork, in: overlay)
        }
        self.controller = controller
        self.onClose = onClose
        try? AVAudioSession.sharedInstance().setCategory(
            .playback, mode: item.job.kind == .video ? .moviePlayback : .default)
        presenter.present(controller, animated: true) { player.play() }
        return true
    }

    private func close() {
        guard let controller else { return }
        controller.player?.pause()
        controller.player = nil
        self.controller = nil
        inWindow = false
        onClose?()
        onClose = nil
    }

    private static func artwork(of item: JobItem) async -> UIImage? {
        guard let url = item.libraryArtwork else { return nil }
        return await ThumbnailCache.shared.image(for: url, maxPixelSize: 1200)
    }

    private static func metadata(for job: DownloadJob, artwork: UIImage?) -> [AVMetadataItem] {
        func entry(_ identifier: AVMetadataIdentifier, _ value: any NSCopying & NSObjectProtocol) -> AVMetadataItem {
            let item = AVMutableMetadataItem()
            item.identifier = identifier
            item.value = value
            item.extendedLanguageTag = "und"
            return item
        }
        var items = [entry(.commonIdentifierTitle, job.title as NSString)]
        if !job.author.isEmpty {
            items.append(entry(.iTunesMetadataTrackSubTitle, job.author as NSString))
            items.append(entry(.commonIdentifierArtist, job.author as NSString))
        }
        if let data = artwork?.jpegData(compressionQuality: 0.9) {
            items.append(entry(.commonIdentifierArtwork, data as NSData))
        }
        return items
    }

    /// Shows an audio file's cover in place of the player's QuickTime logo.
    private static func show(_ artwork: UIImage, in overlay: UIView) {
        overlay.backgroundColor = .black
        let view = UIImageView(image: artwork)
        view.clipsToBounds = true
        view.layer.cornerRadius = 20
        view.layer.cornerCurve = .continuous
        view.translatesAutoresizingMaskIntoConstraints = false
        // The picture's own size mustn't stretch it past the margins.
        for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
            view.setContentCompressionResistancePriority(.defaultLow, for: axis)
            view.setContentHuggingPriority(.defaultLow, for: axis)
        }
        overlay.addSubview(view)
        let ratio = artwork.size.width / max(1, artwork.size.height)
        let width = view.widthAnchor.constraint(equalTo: overlay.widthAnchor, multiplier: 0.84)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            view.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
            view.widthAnchor.constraint(equalTo: view.heightAnchor, multiplier: ratio),
            view.widthAnchor.constraint(lessThanOrEqualTo: overlay.widthAnchor, multiplier: 0.84),
            view.heightAnchor.constraint(lessThanOrEqualTo: overlay.heightAnchor, multiplier: 0.5),
            width,
        ])
    }

    private static func topController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.first { $0.activationState == .foregroundActive }?.windows
            .first { $0.windowLevel == .normal && !$0.isHidden }
        var controller = window?.rootViewController
        while let presented = controller?.presentedViewController, !presented.isBeingDismissed {
            controller = presented
        }
        return controller
    }
}

// The player calls these on the main thread, though the protocol doesn't say so.
extension MediaPlayer: @preconcurrency AVPlayerViewControllerDelegate {
    func playerViewController(
        _ controller: AVPlayerViewController,
        willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator
    ) {
        coordinator.animate(alongsideTransition: nil) { [weak self] context in
            // Letting go of a swipe halfway keeps the player open.
            guard let self, !context.isCancelled, !inWindow, controller === self.controller else { return }
            close()
        }
    }

    func playerViewControllerWillStartPictureInPicture(_: AVPlayerViewController) { inWindow = true }

    func playerViewController(
        _: AVPlayerViewController, failedToStartPictureInPictureWithError _: any Error
    ) {
        inWindow = false
    }

    func playerViewController(
        _ controller: AVPlayerViewController,
        restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
    ) {
        guard controller.presentingViewController == nil, let presenter = Self.topController() else {
            completionHandler(controller.presentingViewController != nil)
            return
        }
        presenter.present(controller, animated: true) { completionHandler(true) }
    }

    func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
        inWindow = false
        // Closed from the small window, rather than returned to Wrath.
        if controller.presentingViewController == nil { close() }
    }
}
