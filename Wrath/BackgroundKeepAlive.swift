import AVFoundation
import UIKit

/// Keeps Wrath running in the background for the silent audio and Picture in Picture modes. It stays on from the
/// first download until Up Next is empty, because iOS won't let audio start again from the background.
@MainActor final class BackgroundKeepAlive {
    private var silence: SilentPlayback?
    private var window: ProgressWindow?
    private var lastFrame: TimeInterval = 0

    var isActive: Bool { silence != nil }

    /// Returns false when `mode` leaves background work to iOS, or audio can't start.
    func start(_ mode: BackgroundMode, setPlaying: @escaping @MainActor @Sendable (Bool) -> Void) -> Bool {
        guard mode.staysAwake else {
            stop()
            return false
        }
        if silence == nil {
            let playback = SilentPlayback()
            do { try playback.start() } catch {
                playback.stop()
                return false
            }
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

    /// Gives the audio session back after a video or audio file played, so other apps' audio can continue.
    func playerClosed() {
        if let silence {
            silence.restart()
        } else {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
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
