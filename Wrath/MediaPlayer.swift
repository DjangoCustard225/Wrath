import AVKit
import WrathCore

/// Plays saved videos and audio in Apple's full-screen player, with its speed, AirPlay, subtitle and
/// Picture in Picture controls.
@MainActor final class MediaPlayer: NSObject {
    static let shared = MediaPlayer()
    /// Kept while the player is open, including in Picture in Picture, when nothing else holds on to it.
    private var controller: AVPlayerViewController?
    private var changed: ((Bool) -> Void)?
    private var inWindow = false
    /// Closes the player when the media ends.
    private var ending: Task<Void, Never>?

    /// Returns false when iOS can't play the file, such as most Matroska and WebM files.
    /// - Parameters:
    ///   - start: Where to start, in seconds.
    ///   - staysInApp: Keeps the media out of Picture in Picture, which App Lock couldn't cover.
    ///   - changed: Called when the player opens and when it closes.
    func play(
        _ item: JobItem, from start: Double, staysInApp: Bool, changed: @escaping (Bool) -> Void
    ) async -> Bool {
        guard let url = item.fileURL else { return false }
        let asset = AVURLAsset(url: url)
        async let saved = Self.savedArtwork(of: item)
        let isPlayable = (try? await asset.load(.isPlayable)) == true
        let artwork = await saved
        guard isPlayable else { return false }
        guard Self.presenter != nil else { return true }
        close()
        await AudioSession.prepare(for: item.job.kind == .video ? .moviePlayback : .default)
        // A second tap may have opened it meanwhile.
        guard let presenter = Self.presenter else { return true }

        let playerItem = AVPlayerItem(asset: asset)
        playerItem.externalMetadata = Self.metadata(for: item.job, artwork: artwork)
        let player = AVPlayer(playerItem: playerItem)
        if start > 0 {
            // Exactly there. Otherwise it can start seconds early, in the chapter before.
            let time = CMTime(seconds: start, preferredTimescale: 600)
            player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { _ in }
        }
        let controller = AVPlayerViewController()
        controller.player = player
        controller.delegate = self
        controller.allowsPictureInPicturePlayback = item.job.kind == .video && !staysInApp
        if item.job.kind == .audio, let artwork, let overlay = controller.contentOverlayView {
            Self.show(artwork.image, in: overlay)
        }
        self.controller = controller
        if artwork == nil { addArtwork(of: item, to: playerItem, in: controller) }
        self.changed = changed
        changed(true)
        present(controller, from: presenter) { player.play() }
        ending = Task { [weak self] in
            let ends = NotificationCenter.default.notifications(
                named: AVPlayerItem.didPlayToEndTimeNotification, object: playerItem
            ).map { _ in }
            for await _ in ends {
                // Long enough to take in the last frame, or to skip back.
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                self?.closeAtEnd()
            }
        }
        return true
    }

    /// Closes as the player's own button does, unless it is playing again or one of its menus is open.
    private func closeAtEnd() {
        guard let controller, let player = controller.player, let item = player.currentItem,
            player.timeControlStatus == .paused, item.duration.seconds - player.currentTime().seconds < 0.5,
            controller.presentedViewController == nil
        else { return }
        if inWindow {
            close()
        } else {
            FullScreenCover.shared.close(animated: UIApplication.shared.applicationState == .active)
        }
    }

    private func present(
        _ controller: AVPlayerViewController, from presenter: UIViewController, completion: @escaping () -> Void
    ) {
        FullScreenCover.shared.opened(controller) { [weak self] in
            // It goes on playing in Picture in Picture.
            guard let self, !inWindow, controller === self.controller else { return }
            close()
        }
        presenter.present(controller, animated: true, completion: completion)
    }

    private func close() {
        guard let controller else { return }
        ending?.cancel()
        ending = nil
        controller.player?.pause()
        controller.player = nil
        self.controller = nil
        inWindow = false
        changed?(false)
        changed = nil
    }

    /// The screen to open the player over, unless that is a player already.
    private static var presenter: UIViewController? {
        UIViewController.topmost.flatMap { $0 is AVPlayerViewController ? nil : $0 }
    }

    /// A picture for the player, and the JPEG that iOS shows on the Lock Screen.
    private struct Artwork: Sendable {
        let image: UIImage
        let jpeg: Data?

        @concurrent static func encoding(_ image: UIImage) async -> Artwork {
            Artwork(image: image, jpeg: image.jpegData(compressionQuality: 0.9))
        }
    }

    private static let artworkSize = 1200

    /// The picture if it is on this device. Playing never waits for the internet.
    private static func savedArtwork(of item: JobItem) async -> Artwork? {
        guard let url = item.libraryArtwork else { return nil }
        let image =
            url.isFileURL
            ? await ThumbnailCache.shared.image(for: url, maxPixelSize: artworkSize)
            : ThumbnailCache.shared.cached(url, maxPixelSize: artworkSize)
        guard let image else { return nil }
        return await .encoding(image)
    }

    /// Adds the website's picture to media that is already playing, once it arrives.
    private func addArtwork(of item: JobItem, to playerItem: AVPlayerItem, in controller: AVPlayerViewController) {
        guard let url = item.libraryArtwork, !url.isFileURL else { return }
        Task { [weak self, weak controller] in
            guard let image = await ThumbnailCache.shared.image(for: url, maxPixelSize: Self.artworkSize) else {
                return
            }
            let artwork = await Artwork.encoding(image)
            guard let self, let controller, controller === self.controller else { return }
            playerItem.externalMetadata = Self.metadata(for: item.job, artwork: artwork)
            if item.job.kind == .audio, let overlay = controller.contentOverlayView {
                Self.show(artwork.image, in: overlay)
            }
        }
    }

    private static func metadata(for job: DownloadJob, artwork: Artwork?) -> [AVMetadataItem] {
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
        if let data = artwork?.jpeg {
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
}

// The player calls these on the main thread, though the protocol doesn't say so.
extension MediaPlayer: @preconcurrency AVPlayerViewControllerDelegate {
    func playerViewController(
        _ controller: AVPlayerViewController,
        willEndFullScreenPresentationWithAnimationCoordinator coordinator: any UIViewControllerTransitionCoordinator
    ) {
        coordinator.animate(alongsideTransition: nil) { context in
            // Letting go of a swipe halfway keeps the player open.
            if !context.isCancelled { FullScreenCover.shared.closed(controller) }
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
        guard controller.presentingViewController == nil, let presenter = UIViewController.topmost else {
            completionHandler(controller.presentingViewController != nil)
            return
        }
        present(controller, from: presenter) { completionHandler(true) }
    }

    func playerViewControllerDidStopPictureInPicture(_ controller: AVPlayerViewController) {
        inWindow = false
        // Closed from the small window, rather than returned to Wrath.
        if controller.presentingViewController == nil { close() }
    }
}
