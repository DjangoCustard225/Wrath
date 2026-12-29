import AVFoundation
import SwiftUI

/// Plays the video that a gallery's viewer is showing.
@Observable @MainActor final class VideoPlayback {
    /// Nil until iOS has looked at the file. It can't play WebM, for example.
    private(set) var isPlayable: Bool?
    private(set) var isPlaying = false
    private(set) var duration = 0.0
    private(set) var time = 0.0
    @ObservationIgnored let player: AVPlayer
    @ObservationIgnored private var clock: Any?
    @ObservationIgnored private var status: NSKeyValueObservation?
    @ObservationIgnored private var isScrubbing = false
    @ObservationIgnored private var resumesAfterScrubbing = false
    @ObservationIgnored private var usedAudio = false
    @ObservationIgnored private let onStop: () -> Void

    /// - Parameter onStop: Called once the audio session is no longer needed, if the video played.
    init(url: URL, onStop: @escaping () -> Void) {
        self.onStop = onStop
        let asset = AVURLAsset(url: url)
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        clock = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 10), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                // While scrubbing, the slider is ahead of the picture.
                if let self, !self.isScrubbing, time.seconds.isFinite { self.time = time.seconds }
            }
        }
        // It also stops by itself, at the end or for a phone call.
        status = player.observe(\.timeControlStatus) { [weak self] _, _ in
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = self.player.timeControlStatus != .paused
            }
        }
        Task {
            let known = try? await asset.load(.isPlayable, .duration)
            duration = known.map { $0.1.seconds.isFinite ? $0.1.seconds : 0 } ?? 0
            isPlayable = known?.0 ?? false
        }
    }

    func toggle() {
        guard isPlayable == true else { return }
        if isPlaying { return player.pause() }
        if !usedAudio {
            usedAudio = true
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        }
        // At the end, play starts over.
        if duration > 0, time >= duration - 0.1 { player.seek(to: .zero) }
        player.play()
    }

    func scrub(to seconds: Double) {
        time = seconds
        let tolerance = CMTime(value: 1, timescale: 10)
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: tolerance,
            toleranceAfter: tolerance)
    }

    /// Holds the picture still while the slider is dragged.
    func scrubbingChanged(_ scrubbing: Bool) {
        isScrubbing = scrubbing
        if scrubbing {
            resumesAfterScrubbing = isPlaying
            player.pause()
        } else if resumesAfterScrubbing {
            player.play()
        }
    }

    func stop() {
        if let clock { player.removeTimeObserver(clock) }
        clock = nil
        status = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        isPlaying = false
        if usedAudio { onStop() }
        usedAudio = false
    }
}

/// Play and pause in the middle of the video.
struct VideoPlayButton: View {
    let playback: VideoPlayback

    var body: some View {
        if playback.isPlayable == false {
            Label("iPhone can’t play this video. You can still share it.", systemImage: "play.slash")
                .font(.subheadline).multilineTextAlignment(.center).padding(.horizontal, 40)
        } else {
            Button(action: playback.toggle) {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 28)).frame(width: 52, height: 52)
                    .contentTransition(.symbolEffect(.replace))
            }
            .wrathGlassButton().buttonBorderShape(.circle)
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
        }
    }
}

struct VideoScrubber: View {
    let playback: VideoPlayback

    var body: some View {
        if playback.duration > 0 {
            HStack(spacing: 12) {
                time(playback.time)
                Slider(
                    value: Binding(get: { playback.time }, set: playback.scrub), in: 0...playback.duration,
                    onEditingChanged: playback.scrubbingChanged
                )
                .tint(.white).accessibilityLabel("Position")
                .accessibilityValue(Self.label(playback.time))
                time(playback.duration)
            }
            .shadow(color: .black.opacity(0.5), radius: 4)
        }
    }

    private func time(_ seconds: Double) -> some View {
        Text(Self.label(seconds)).font(.caption.weight(.medium)).monospacedDigit().accessibilityHidden(true)
    }

    private static func label(_ seconds: Double) -> String {
        seconds < 1 ? "0:00" : MediaLabels.duration(seconds) ?? "0:00"
    }
}
