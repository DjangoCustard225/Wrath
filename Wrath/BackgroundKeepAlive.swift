import UIKit

/// Keeps Wrath running in the background for the silent audio and Picture in Picture modes. It stays on from the
/// first download until Up Next is empty, because iOS won't let audio start again from the background.
@MainActor final class BackgroundKeepAlive {
    private var silence: SilentPlayback?
    private var window: ProgressWindow?
    private var lastFrame: TimeInterval = 0
    /// Whether a saved video or audio file is open.
    private var isPlayingMedia = false { didSet { silence?.sharesAudio = isPlayingMedia } }

    var isActive: Bool { silence != nil }

    /// Returns false when `mode` leaves background work to iOS, or audio can't start.
    func start(_ mode: BackgroundMode, setPlaying: @escaping @MainActor @Sendable (Bool) -> Void) async -> Bool {
        guard mode.staysAwake else {
            stop()
            return false
        }
        if silence == nil {
            let playback = SilentPlayback()
            playback.sharesAudio = isPlayingMedia
            do { try await playback.start() } catch {
                playback.stop()
                return false
            }
            playback.sharesAudio = isPlayingMedia
            silence = playback
        }
        if mode != .pictureInPicture {
            window?.close()
            window = nil
        } else if window == nil {
            window = ProgressWindow(setPlaying: setPlaying)
        }
        return true
    }

    /// Call when leaving the foreground, in case a video preview took over the audio session.
    func resume() { silence?.resume() }

    /// Call when a saved video or audio file opens, and when it closes, so that other apps' audio can continue.
    func mediaChanged(isOpen: Bool) {
        isPlayingMedia = isOpen
        guard !isOpen else { return }
        if let silence { silence.restart() } else { AudioSession.release() }
    }

    /// - Parameter now: Rather than when the next picture is due.
    func show(_ glance: DownloadGlance, now isDue: Bool) {
        guard let window else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // Until iOS opens the window, it only needs a picture to open with.
        guard isDue || now - lastFrame >= (window.isOpen ? 1 : 5) else { return }
        lastFrame = now
        window.show(glance)
    }

    func stop() {
        guard let silence else { return }
        // The final notification and Live Activity update still need a moment after the audio ends.
        var task = UIBackgroundTaskIdentifier.invalid
        let end = { @MainActor in
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(withName: "Finish downloads") { end() }
        Task {
            try? await Task.sleep(for: .seconds(3))
            end()
        }
        window?.close()
        window = nil
        silence.stop()
        self.silence = nil
        lastFrame = 0
    }
}
