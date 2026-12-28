import AVFoundation
import WrathCore

/// Plays silence on a loop. iOS doesn't suspend an app while it plays audio, and this mixes with whatever else
/// is playing instead of stopping it.
@MainActor final class SilentPlayback {
    private var player: AVAudioPlayer?
    private var observers: [any NSObjectProtocol] = []

    func start() throws {
        try play()
        let center = NotificationCenter.default
        // Calls and Siri stop playback, and a media services reset invalidates the player.
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) {
                @Sendable [weak self] notification in
                let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard type == AVAudioSession.InterruptionType.ended.rawValue else { return }
                MainActor.assumeIsolated { self?.resume() }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) {
                @Sendable [weak self] _ in
                MainActor.assumeIsolated {
                    self?.player = nil
                    self?.resume()
                }
            },
        ]
    }

    /// Plays again if something else, such as a video preview, took over the audio session.
    func resume() {
        guard player?.isPlaying != true else { return }
        restart()
    }

    /// Plays again with this audio's own session settings.
    func restart() { try? play() }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func play() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: .mixWithOthers)
        try session.setActive(true)
        let player = try self.player ?? AVAudioPlayer(data: Self.silence, fileTypeHint: AVFileType.wav.rawValue)
        player.numberOfLoops = -1
        guard player.play() else { throw EngineFailure(message: "Silent audio could not start.") }
        self.player = player
    }

    /// One second of 16-bit mono silence as a WAV file.
    private static let silence: Data = {
        let rate: UInt32 = 8_000
        let size = rate * 2
        func bytes<Value: FixedWidthInteger>(_ value: Value) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        var file = Data("RIFF".utf8) + bytes(36 + size) + Data("WAVEfmt ".utf8)
        file += bytes(UInt32(16)) + bytes(UInt16(1)) + bytes(UInt16(1))
        file += bytes(rate) + bytes(size) + bytes(UInt16(2)) + bytes(UInt16(16))
        file += Data("data".utf8) + bytes(size) + Data(count: Int(size))
        return file
    }()
}
