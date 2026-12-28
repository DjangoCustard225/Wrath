import SwiftUI
import WrathCore

/// A gallery's photos, full screen: swipe between them, pinch or double-tap to zoom, tap to hide the
/// controls, and swipe down to close.
struct PhotoViewer: View {
    let urls: [URL]
    @Binding var current: Int?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var controlsHidden = false
    /// How far down the photo has been pulled to close the viewer.
    @State private var pull: CGFloat = 0
    @State private var saving = false
    @State private var toast: String?
    @State private var failure: String?

    private var index: Int { min(max(0, current ?? 0), max(0, urls.count - 1)) }
    private var showsControls: Bool { (!controlsHidden || voiceOver) && pull == 0 }
    private var pulled: CGFloat { min(1, max(0, pull) / 300) }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 20) {
                ForEach(urls.indices, id: \.self) { page in
                    PhotoPage(
                        url: urls[page], isCurrent: page == index, isNear: abs(page - index) <= 1,
                        label: "Photo \(page + 1) of \(urls.count)",
                        onTap: { withAnimation(.easeInOut(duration: 0.2)) { controlsHidden.toggle() } },
                        onPull: pull(by:ended:)
                    )
                    .containerRelativeFrame([.horizontal, .vertical])
                }
            }.scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
        .ignoresSafeArea()
        .scaleEffect(1 - pulled * 0.2).offset(y: pull)
        .background(Color.black.opacity(1 - pulled * 0.7).ignoresSafeArea())
        .presentationBackground(.clear)
        // The gesture above replaces the system's, which the photos' own scrolling blocks.
        .interactiveDismissDisabled()
        .accessibilityAction(.escape) { dismiss() }
        .overlay { if showsControls { controls.transition(.opacity) } }
        .overlay(alignment: .top) { ToastOverlay(message: $toast) }
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .preferredColorScheme(.dark)
        .alert(
            "Couldn’t save this photo", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func pull(by distance: CGFloat, ended: PullEnd?) {
        switch ended {
        case nil: withAnimation(.interactiveSpring) { pull = max(0, distance) }
        case .close: dismiss()
        case .stay: withAnimation(.snappy) { pull = 0 }
        }
    }

    private var controls: some View {
        VStack {
            HStack {
                button("Close", systemImage: "xmark") { dismiss() }
                Spacer()
            }
            .overlay {
                if urls.count > 1 {
                    Text("\(index + 1) of \(urls.count)").font(.subheadline.weight(.semibold)).monospacedDigit()
                        .shadow(color: .black.opacity(0.6), radius: 4).accessibilityHidden(true)
                }
            }
            Spacer()
            HStack {
                ShareLink(item: urls[index]) { icon("square.and.arrow.up") }
                    .wrathGlassButton().buttonBorderShape(.circle).accessibilityLabel("Share photo")
                Spacer()
                if PhotoLibraryCompatibility.resource(forFilename: urls[index].lastPathComponent) != nil {
                    button("Save to Photos", systemImage: "photo.badge.plus", action: save).disabled(saving)
                }
            }
        }
        .foregroundStyle(.white).padding(.horizontal, 18).padding(.vertical, 8)
    }

    private func button(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(systemImage) }
            .wrathGlassButton().buttonBorderShape(.circle).accessibilityLabel(title)
    }

    private func icon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 18, weight: .medium)).frame(width: 30, height: 30)
    }

    private func save() {
        let url = urls[index]
        saving = true
        Task {
            do {
                _ = try await PhotoLibrarySaver.save([url])
                toast = "Saved to Photos"
                Haptics.success()
            } catch {
                failure = error.localizedDescription
                Haptics.failure()
            }
            saving = false
        }
    }
}

private enum PullEnd { case close, stay }
private typealias PullHandler = (CGFloat, PullEnd?) -> Void

private struct PhotoPage: View {
    let url: URL
    let isCurrent: Bool
    /// Only the photo on screen and its neighbors are held at full size, however large the gallery is.
    let isNear: Bool
    let label: String
    let onTap: () -> Void
    let onPull: PullHandler
    @State private var image: UIImage?

    var body: some View {
        ZoomablePhoto(
            image: image, animated: isCurrent && url.isAnimation ? url : nil, zooms: isCurrent, onTap: onTap,
            onPull: onPull
        )
        .accessibilityElement().accessibilityLabel(label).accessibilityAddTraits(.isImage)
        .task(id: isNear) {
            guard isNear else {
                image = nil
                return
            }
            // The gallery has usually loaded this smaller copy already.
            if image == nil { image = await ThumbnailCache.shared.image(for: url, maxPixelSize: 1200) }
            guard !Task.isCancelled, let full = await FullPhoto.load(url), !Task.isCancelled else { return }
            image = full
        }
    }
}

private enum FullPhoto {
    /// Enough detail to zoom in on, without holding a very large photo's every pixel.
    private static let maxPixelSize = 4096

    static func load(_ url: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard
                let source = CGImageSourceCreateWithURL(
                    url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                let image = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                        kCGImageSourceShouldCacheImmediately: true,
                    ] as CFDictionary)
            else { return nil }
            return UIImage(cgImage: image)
        }.value
    }
}

extension URL {
    fileprivate var isAnimation: Bool { ["gif", "png"].contains(pathExtension.lowercased()) }
}

private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage?
    /// A file to play if it turns out to be animated.
    let animated: URL?
    let zooms: Bool
    let onTap: () -> Void
    let onPull: PullHandler

    func makeUIView(context: Context) -> ZoomView { ZoomView() }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.onTap = onTap
        view.onPull = onPull
        view.show(image)
        view.animate(animated)
        if !zooms { view.zoomScale = 1 }
    }

    static func dismantleUIView(_ view: ZoomView, coordinator: ()) { view.animate(nil) }
}

private final class ZoomView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    /// Tells ImageIO to stop playing an animation.
    private final class Playback {
        let url: URL
        var stopped = false
        init(url: URL) { self.url = url }
    }

    var onTap: () -> Void = {}
    var onPull: PullHandler = { _, _ in }
    private lazy var pull = UIPanGestureRecognizer(target: self, action: #selector(pulled))
    private let photo = UIImageView()
    private var fittedBounds = CGSize.zero
    private var ratio: CGFloat = 0
    private var playback: Playback?

    init() {
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        photo.contentMode = .scaleAspectFit
        photo.accessibilityIgnoresInvertColors = true
        addSubview(photo)
        let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(tapped))
        single.require(toFail: double)
        pull.maximumNumberOfTouches = 1
        pull.delegate = self
        addGestureRecognizer(pull)
        addGestureRecognizer(double)
        addGestureRecognizer(single)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func show(_ image: UIImage?) {
        guard playback == nil || image == nil, photo.image !== image else { return }
        photo.image = image
        guard let size = image?.size, size.width > 0, size.height > 0 else { return }
        // A sharper copy of the same photo mustn't undo the zoom.
        if abs(ratio - size.width / size.height) > 0.01 {
            ratio = size.width / size.height
            fittedBounds = .zero
            setNeedsLayout()
        }
    }

    func animate(_ url: URL?) {
        guard playback?.url != url else { return }
        playback?.stopped = true
        playback = nil
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 1
        else { return }
        let playback = Playback(url: url)
        self.playback = playback
        CGAnimateImageAtURLWithBlock(url as CFURL, nil) { [weak self] _, frame, stop in
            guard let self, !playback.stopped else {
                stop.pointee = true
                return
            }
            photo.image = UIImage(cgImage: frame)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != fittedBounds, ratio > 0, bounds.width > 0, bounds.height > 0 {
            fittedBounds = bounds.size
            zoomScale = 1
            let width = min(bounds.width, bounds.height * ratio)
            let size = CGSize(width: width, height: width / ratio)
            photo.frame = CGRect(origin: .zero, size: size)
            contentSize = size
            // Always enough to fill the screen, which a long screenshot needs to be readable.
            maximumZoomScale = max(4, fillScale * 1.5)
        }
        center()
    }

    /// How far to zoom for the photo to cover the screen.
    private var fillScale: CGFloat {
        let size = photo.bounds.size
        guard size.width > 0, size.height > 0 else { return 1 }
        return max(bounds.width / size.width, bounds.height / size.height)
    }

    private func center() {
        let across = max(0, (bounds.width - contentSize.width) / 2)
        let down = max(0, (bounds.height - contentSize.height) / 2)
        let inset = UIEdgeInsets(top: down, left: across, bottom: down, right: across)
        if contentInset != inset { contentInset = inset }
    }

    func viewForZooming(in _: UIScrollView) -> UIView? { photo }
    func scrollViewDidZoom(_: UIScrollView) { center() }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === pull else { return super.gestureRecognizerShouldBegin(gesture) }
        let speed = pull.velocity(in: self)
        return zoomScale <= 1.01 && speed.y > 0 && speed.y > abs(speed.x) * 1.5
    }

    /// Swiping between photos waits until it's clear that this isn't a pull, which takes one movement.
    func gestureRecognizer(
        _ gesture: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        gesture === pull && other is UIPanGestureRecognizer
    }

    @objc private func pulled() {
        // Measured against the screen, because the photo moves along.
        let distance = pull.translation(in: window).y
        switch pull.state {
        case .began, .changed: onPull(distance, nil)
        case .ended: onPull(distance, distance > 110 || pull.velocity(in: window).y > 900 ? .close : .stay)
        case .cancelled, .failed: onPull(distance, .stay)
        default: break
        }
    }

    @objc private func tapped() { onTap() }

    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
        guard zoomScale <= 1.01 else {
            setZoomScale(1, animated: true)
            return
        }
        let scale = min(maximumZoomScale, max(2, fillScale))
        let point = gesture.location(in: photo)
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(
            to: CGRect(
                x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
            animated: true)
    }
}
