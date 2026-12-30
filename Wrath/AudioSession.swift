import AVFoundation

/// Switches the iPhone's audio to and from Wrath. iOS can take a moment for that, which would hold up the screen, so
/// it happens away from the main thread, one switch after another.
enum AudioSession {
    private static let queue = DispatchQueue(label: "Wrath.Audio", qos: .userInitiated)

    /// Gets ready for a saved video or audio file. Other apps' audio stops once it plays.
    static func prepare(for mode: AVAudioSession.Mode) async {
        try? await change { try $0.setCategory(.playback, mode: mode) }
    }

    /// Turns on audio that other apps' audio goes on beside.
    static func mix() async throws {
        try await change {
            try $0.setCategory(.playback, mode: .default, options: .mixWithOthers)
            try $0.setActive(true)
        }
    }

    /// Lets other apps' audio continue.
    static func release() {
        queue.async {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private static func change(_ change: @escaping @Sendable (AVAudioSession) throws -> Void) async throws {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try change(.sharedInstance()) }) }
        }
    }
}
