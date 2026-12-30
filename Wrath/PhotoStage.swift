import SwiftUI
import WrathCore

/// Opens a gallery's photos and videos full screen with iOS's own zoom, the one the Photos app uses.
///
/// SwiftUI's zoom can only line up whole pages, which shows the photo twice while it moves. UIKit's can be told where
/// on the page the photo is.
@MainActor final class PhotoStage {
    /// The gallery's photos that are on screen, by their place in the gallery.
    private let tiles = NSMapTable<NSNumber, UIImageView>.strongToWeakObjects()
    private weak var opening: Opening?

    /// One photo opened full screen. The last one may still be closing when the next opens.
    @MainActor private final class Opening {
        var index: Int
        weak var page: ZoomView?
        weak var viewer: UIViewController?
        init(index: Int) { self.index = index }
    }

    fileprivate func add(_ tile: UIImageView, at index: Int) { tiles.setObject(tile, forKey: index as NSNumber) }

    /// - Parameters:
    ///   - moved: Called with the photo on screen after a swipe.
    ///   - audioChanged: Called when a video among them starts to use the audio, and when it is done.
    func open(
        _ urls: [URL], at index: Int, moved: @escaping (Int) -> Void, audioChanged: @escaping (Bool) -> Void
    ) {
        // A photo on its way back doesn't hold up the next one.
        guard opening?.viewer.map(\.isBeingDismissed) ?? true, let presenter = UIViewController.topmost else { return }
        let opening = Opening(index: index)
        let viewer = Viewer(
            rootView: PhotoViewer(
                urls: urls, first: index, preview: tile(at: index)?.image,
                pageChanged: {
                    opening.index = $0
                    moved($0)
                },
                pageShown: { opening.page = $0 }, audioChanged: audioChanged,
                close: { opening.viewer?.dismiss(animated: true) }))
        viewer.overrideUserInterfaceStyle = .dark
        viewer.view.backgroundColor = .black
        viewer.view.tintColor = presenter.view.tintColor
        viewer.modalPresentationStyle = .fullScreen
        if #available(iOS 18, *), !UIAccessibility.isReduceMotionEnabled {
            let options = UIViewController.Transition.ZoomOptions()
            options.alignmentRectProvider = { [weak self] context in
                self?.photoFrame(of: opening.page, in: context.zoomedViewController.view, tile: context.sourceView)
            }
            options.interactiveDismissShouldBegin = { context in
                // A zoomed-in photo moves under the finger instead.
                context.willBegin && opening.page?.isZoomed != true
            }
            viewer.preferredTransition = .zoom(options: options) { [weak self] _ in self?.tile(at: opening.index) }
        } else {
            viewer.modalTransitionStyle = .crossDissolve
        }
        opening.viewer = viewer
        self.opening = opening
        FullScreenCover.shared.opened(viewer)
        presenter.present(viewer, animated: true)
    }

    private final class Viewer: UIHostingController<PhotoViewer> {
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            // Something else may just be covering it.
            if isBeingDismissed || presentingViewController == nil { FullScreenCover.shared.closed(self) }
        }
    }

    /// The photo's place in the gallery, unless that has gone from the screen.
    private func tile(at index: Int) -> UIImageView? {
        tiles.object(forKey: index as NSNumber).flatMap { $0.window == nil ? nil : $0 }
    }

    private func photoFrame(of photo: ZoomView?, in page: UIView, tile: UIView) -> CGRect? {
        if let photo, photo.isZoomed { return photo.photoFrame(in: page) }
        // While opening, the page has no photo yet, but it will be shown whole in the middle.
        guard let size = (tile as? UIImageView)?.image?.size, size.width > 0, size.height > 0 else { return nil }
        let bounds = page.bounds
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        return CGRect(
            x: bounds.midX - size.width * scale / 2, y: bounds.midY - size.height * scale / 2,
            width: size.width * scale, height: size.height * scale)
    }

    /// Whether all of a photo shows between the gallery's bars, so the full-screen one can return to it.
    func isInView(_ index: Int) -> Bool {
        guard let tile = tile(at: index) else { return false }
        var parent = tile.superview
        while let view = parent, !(view is UIScrollView) { parent = view.superview }
        guard let scroll = parent as? UIScrollView else { return false }
        return scroll.bounds.inset(by: scroll.adjustedContentInset).contains(tile.convert(tile.bounds, to: scroll))
    }
}

/// A photo or a video's frame in a gallery, which the full-screen viewer grows out of.
struct PhotoTile: View {
    let url: URL
    let maxPixelSize: Int
    let index: Int
    let stage: PhotoStage
    @State private var image: UIImage?

    var body: some View {
        Tile(image: image, index: index, stage: stage).accessibilityHidden(true)
            .task(id: url) { image = await ThumbnailCache.shared.image(for: url, maxPixelSize: maxPixelSize) }
    }

    private struct Tile: UIViewRepresentable {
        let image: UIImage?
        let index: Int
        let stage: PhotoStage

        func makeUIView(context: Context) -> UIImageView {
            let view = UIImageView()
            view.contentMode = .scaleAspectFill
            view.backgroundColor = .tertiarySystemFill
            view.clipsToBounds = true
            view.layer.cornerRadius = 12
            view.layer.cornerCurve = .continuous
            return view
        }

        func updateUIView(_ view: UIImageView, context: Context) {
            view.image = image
            stage.add(view, at: index)
        }

        func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIImageView, context: Context) -> CGSize? {
            proposal.replacingUnspecifiedDimensions()
        }
    }
}

extension UIViewController {
    /// The screen on top in the app's active window.
    static var topmost: UIViewController? {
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
