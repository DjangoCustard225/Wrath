import AVFoundation
import SwiftUI
import WrathCore

/// A gallery's photos and videos, full screen: swipe between them, pinch or double-tap to zoom, tap to hide the
/// controls, and swipe down to close.
struct PhotoViewer: View {
    let urls: [URL]
    let first: Int
    /// The first photo as the gallery shows it, until the full one is read.
    let preview: UIImage?
    let pageChanged: (Int) -> Void
    let pageShown: (ZoomView) -> Void
    let audioChanged: (Bool) -> Void
    let close: () -> Void
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var current: Int?
    /// The video on screen, if that's what is.
    @State private var playback: VideoPlayback?
    @State private var controlsHidden = false
    @State private var saving = false
    @State private var toast: Toast?
    @State private var failure: String?

    init(
        urls: [URL], first: Int, preview: UIImage?, pageChanged: @escaping (Int) -> Void,
        pageShown: @escaping (ZoomView) -> Void, audioChanged: @escaping (Bool) -> Void, close: @escaping () -> Void
    ) {
        self.urls = urls
        self.first = first
        self.preview = preview
        self.pageChanged = pageChanged
        self.pageShown = pageShown
        self.audioChanged = audioChanged
        self.close = close
        _current = State(initialValue: first)
    }

    private var index: Int { min(max(0, current ?? 0), max(0, urls.count - 1)) }
    private var showsControls: Bool { !controlsHidden || voiceOver }
    private var hidesControlsSoon: Bool { playback?.isPlaying == true && !controlsHidden }
    private var noun: String { Self.isVideo(urls[index]) ? "video" : "photo" }
    private static func isVideo(_ url: URL) -> Bool { GalleryFile.isVideo(url.lastPathComponent) }

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 20) {
                ForEach(urls.indices, id: \.self) { page in
                    PhotoPage(
                        url: urls[page], preview: page == first ? preview : nil, isCurrent: page == index,
                        isNear: abs(page - index) <= 1, player: page == index ? playback?.player : nil,
                        label: "\(Self.isVideo(urls[page]) ? "Video" : "Photo") \(page + 1) of \(urls.count)",
                        pageShown: pageShown,
                        onTap: { withAnimation(.easeInOut(duration: 0.2)) { controlsHidden.toggle() } },
                        onSwipeDown: close
                    )
                    .containerRelativeFrame([.horizontal, .vertical])
                }
            }.scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
        .scrollPosition(id: $current)
        .scrollIndicators(.hidden)
        .ignoresSafeArea()
        .background(Color.black.ignoresSafeArea())
        .accessibilityAction(.escape, close)
        .onChange(of: index) { _, index in
            pageChanged(index)
            openVideo(at: index)
        }
        .onAppear { if playback == nil { openVideo(at: index) } }
        .onDisappear {
            playback?.stop()
            // Something may only have covered it for a while. A stopped video can't play again.
            playback = nil
        }
        // At the end, or when a call interrupts it, there should be something to press.
        .onChange(of: playback?.isPlaying) { _, playing in
            if playing == false { withAnimation(.easeInOut(duration: 0.2)) { controlsHidden = false } }
        }
        // Once it plays, the picture has the screen to itself.
        .task(id: hidesControlsSoon) {
            guard hidesControlsSoon, (try? await Task.sleep(for: .seconds(2.5))) != nil else { return }
            withAnimation(.easeInOut(duration: 0.2)) { controlsHidden = true }
        }
        .overlay {
            if showsControls, let playback {
                // In the middle of the video, rather than of what the bars leave.
                VideoPlayButton(playback: playback).foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea().transition(.opacity)
            }
        }
        .overlay { if showsControls { controls.transition(.opacity) } }
        .overlay(alignment: .top) { ToastOverlay(toast: $toast) }
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .alert(
            "Couldn’t save this \(noun)",
            isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func openVideo(at index: Int) {
        playback?.stop()
        playback = Self.isVideo(urls[index]) ? VideoPlayback(url: urls[index], audioChanged: audioChanged) : nil
        // A video needs its play button.
        if playback != nil { controlsHidden = false }
    }

    private var controls: some View {
        VStack {
            HStack {
                button("Close", systemImage: "xmark") { close() }
                Spacer()
            }
            .overlay {
                if urls.count > 1 {
                    Text("\(index + 1) of \(urls.count)").font(.subheadline.weight(.semibold)).monospacedDigit()
                        .shadow(color: .black.opacity(0.6), radius: 4).accessibilityHidden(true)
                }
            }
            Spacer()
            if let playback { VideoScrubber(playback: playback).padding(.horizontal, 6).padding(.bottom, 10) }
            HStack {
                ShareLink(item: urls[index]) { icon("square.and.arrow.up") }
                    .wrathGlassButton(overMedia: true).buttonBorderShape(.circle).accessibilityLabel("Share \(noun)")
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
            .wrathGlassButton(overMedia: true).buttonBorderShape(.circle).accessibilityLabel(title)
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
                toast = Toast("Saved to Photos")
                Haptics.success()
            } catch {
                failure = error.localizedDescription
                Haptics.failure()
            }
            saving = false
        }
    }
}

private struct PhotoPage: View {
    let url: URL
    let preview: UIImage?
    let isCurrent: Bool
    /// Only the photo on screen and its neighbors are held at full size, however large the gallery is.
    let isNear: Bool
    /// Plays the page, if it is a video and on screen.
    let player: AVPlayer?
    let label: String
    let pageShown: (ZoomView) -> Void
    let onTap: () -> Void
    let onSwipeDown: () -> Void
    @State private var image: UIImage?
    @State private var isAnimation = false
    @State private var isUnreadable = false

    var body: some View {
        ZoomablePhoto(
            image: image ?? preview, animated: isCurrent && isAnimation ? url : nil, player: player,
            isCurrent: isCurrent,
            pageShown: pageShown, onTap: onTap, onSwipeDown: onSwipeDown
        )
        .accessibilityElement().accessibilityLabel(label).accessibilityAddTraits(.isImage)
        .overlay {
            if isUnreadable && image == nil && preview == nil {
                Text("This photo can’t be opened. It may have been moved or deleted in Files.")
                    .font(.subheadline).foregroundStyle(.white.opacity(0.7)).multilineTextAlignment(.center)
                    .padding(.horizontal, 40).allowsHitTesting(false)
            }
        }
        .task(id: isNear) {
            guard isNear else {
                image = nil
                return
            }
            // The gallery has usually loaded this smaller copy already.
            if image == nil { image = await ThumbnailCache.shared.image(for: url, maxPixelSize: 1200) }
            guard !Task.isCancelled else { return }
            let full = await FullPhoto.load(url)
            guard !Task.isCancelled else { return }
            // A video's own button says when it can't be played.
            isUnreadable = full == nil && !GalleryFile.isVideo(url.lastPathComponent)
            guard let full else { return }
            image = full.image
            isAnimation = full.isAnimation
        }
    }
}

private enum FullPhoto {
    /// Enough detail to zoom in on, without holding a very large photo's every pixel.
    private static let maxPixelSize = 4096

    /// The photo, and whether its file is an animation. Nothing is read for a page already swiped past.
    @concurrent static func load(_ url: URL) async -> (image: UIImage, isAnimation: Bool)? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard !Task.isCancelled, let source = CGImageSourceCreateWithURL(url as CFURL, options),
            let image = source.thumbnail(maxPixelSize: maxPixelSize)
        else { return nil }
        // ImageIO plays only these.
        let isAnimation = ["gif", "png"].contains(url.pathExtension.lowercased()) && CGImageSourceGetCount(source) > 1
        return (UIImage(cgImage: image), isAnimation)
    }
}

private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage?
    /// The file to play, if it is an animation.
    let animated: URL?
    let player: AVPlayer?
    /// Whether this is the page on screen.
    let isCurrent: Bool
    let pageShown: (ZoomView) -> Void
    let onTap: () -> Void
    let onSwipeDown: () -> Void

    func makeUIView(context: Context) -> ZoomView { ZoomView() }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.onTap = onTap
        view.onSwipeDown = onSwipeDown
        view.show(image)
        view.animate(animated)
        view.play(player)
        if isCurrent { pageShown(view) } else { view.zoomScale = 1 }
    }

    static func dismantleUIView(_ view: ZoomView, coordinator: ()) {
        view.animate(nil)
        view.play(nil)
    }
}

final class ZoomView: UIScrollView, UIScrollViewDelegate {
    /// Tells ImageIO to stop playing an animation.
    private final class Playback {
        let url: URL
        var stopped = false
        init(url: URL) { self.url = url }
    }

    var onTap: () -> Void = {}
    var onSwipeDown: () -> Void = {}
    private let photo = UIImageView()
    /// Lies over a video's still frame, so it moves and zooms with it.
    private var video: AVPlayerLayer?
    var isZoomed: Bool { zoomScale > 1.01 }
    func photoFrame(in view: UIView) -> CGRect { photo.convert(photo.bounds, to: view) }
    private var fittedBounds = CGSize.zero
    private var ratio: CGFloat = 0
    private var playback: Playback?

    init() {
        super.init(frame: .zero)
        delegate = self
        isScrollEnabled = false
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
        if #unavailable(iOS 18) {
            // Later versions close with a swipe as part of the zoom.
            let swipe = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
            swipe.direction = .down
            addGestureRecognizer(swipe)
        }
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
        guard let url else { return }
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

    func play(_ player: AVPlayer?) {
        guard video?.player !== player else { return }
        video?.player = nil
        video?.removeFromSuperlayer()
        video = nil
        guard let player else { return }
        let layer = AVPlayerLayer(player: player)
        layer.frame = photo.bounds
        photo.layer.addSublayer(layer)
        video = layer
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
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            video?.frame = photo.bounds
            CATransaction.commit()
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
    func scrollViewDidZoom(_: UIScrollView) {
        center()
        // A photo that isn't zoomed in leaves its gestures to the pages and to closing.
        isScrollEnabled = isZoomed
    }

    @objc private func tapped() { onTap() }
    @objc private func swiped() { if !isZoomed { onSwipeDown() } }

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
