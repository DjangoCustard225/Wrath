import Foundation
import WrathBridge
import WrathCore

/// Cancellation and pause state shared with the C bridge and the Python worker.
final class OperationToken: @unchecked Sendable {
    let pointer: OpaquePointer
    init() {
        guard let pointer = wrath_token_create() else { fatalError("Could not allocate an operation token.") }
        self.pointer = pointer
    }
    var isCancelled: Bool { wrath_is_cancelled(pointer) != 0 }
    func cancel() { wrath_token_cancel(pointer) }
    func setPaused(_ paused: Bool) { wrath_token_set_paused(pointer, paused ? 1 : 0) }
    deinit { wrath_token_free(pointer) }
}

/// Takes ownership of a JSON string returned by the C bridge, frees it, and decodes it.
private func decodeBridgeReply<Reply: Decodable>(_ raw: UnsafeMutablePointer<CChar>, as _: Reply.Type) throws -> Reply {
    defer { wrath_free(raw) }
    return try JSONDecoder().decode(Reply.self, from: Data(String(cString: raw).utf8))
}

struct DownloadEvent: Decodable, Sendable {
    let type: String
    let plan: MediaPlan?
    let index: Int?
    let bytes: Int64?
    let total: Int64?
    let estimated: Bool?
    let speed: Double?
    let eta: Double?
    let fraction: Double?
    let fileIndex: Int?
    let fileCount: Int?
    let isVideo: Bool?
}

/// What a finished file says about itself.
struct MediaTags: Sendable {
    let title: String
    let artist: String
    let chapters: [MediaChapter]

    init(_ plan: MediaPlan) {
        title = plan.title
        artist = plan.author
        chapters = plan.chapters ?? []
    }

    /// Calls `body` with the chapters as the bridge takes them, which stay valid only until it returns.
    func withChapters<Result>(_ body: (UnsafeBufferPointer<WrathChapter>) throws -> Result) rethrows -> Result {
        try withCStrings(chapters.map(\.title)) { titles in
            try zip(chapters, titles).map { WrathChapter(start: $0.start, end: $0.end, title: $1) }
                .withUnsafeBufferPointer(body)
        }
    }
}

/// Calls `body` with C copies of `texts`, freed when it returns.
private func withCStrings<Result>(
    _ texts: [String], _ body: ([UnsafePointer<CChar>?]) throws -> Result
) rethrows -> Result {
    let copies = texts.map { strdup($0) }
    defer { for copy in copies { free(copy) } }
    return try body(copies.map { UnsafePointer($0) })
}

final class MediaEngine: @unchecked Sendable {
    static let shared = MediaEngine()

    // Link checks are serialized separately from long-running upstream downloads.
    private let inspectionQueue = DispatchQueue(label: "Wrath.LinkCheck", qos: .utility)
    // Local processing and metadata probing stay off the Python worker threads.
    private let processingQueue = DispatchQueue(label: "Wrath.MediaProcessing", qos: .utility)
    private let downloadQueue = DispatchQueue(label: "Wrath.YtDlpDownload", qos: .utility)
    // Apart from link checks, which someone is waiting for.
    private let sizeQueue = DispatchQueue(label: "Wrath.DownloadSize", qos: .utility)
    private let metadataQueue = DispatchQueue(label: "Wrath.LocalMediaInfo", qos: .utility)

    private init() {
        wrath_set_bytecode_cache(Self.bytecodeCache().path)
    }

    /// Python's compiled modules, kept for this install of this build. A new build or a new install location
    /// starts clean, so nothing compiled for other files is ever used.
    private static func bytecodeCache() -> URL {
        let files = FileManager.default
        let root = files.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WrathBytecode", isDirectory: true)
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        let folder = root.appendingPathComponent(build, isDirectory: true)
        let marker = folder.appendingPathComponent("bundle-path")
        let bundlePath = Bundle.main.bundlePath
        if (try? String(contentsOf: marker, encoding: .utf8)) != bundlePath {
            try? files.removeItem(at: root)
            try? files.createDirectory(at: folder, withIntermediateDirectories: true)
            try? bundlePath.write(to: marker, atomically: true, encoding: .utf8)
        }
        return folder
    }

    /// Starts Python and loads the extraction engine, so the first link check doesn't wait for them. Runs after
    /// the first screen is up, behind any check already waiting.
    func prewarm() async {
        _ = try? await dispatch(on: inspectionQueue) {
            guard let raw = wrath_prewarm(Bundle.main.bundlePath) else { return }
            wrath_free(raw)
        }
    }

    /// - Parameter urgent: For work someone is waiting on. It also speeds up whatever is ahead of it in the queue.
    private func dispatch<T: Sendable>(
        on queue: DispatchQueue, urgent: Bool = false, operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async(qos: urgent ? .userInitiated : .utility, flags: .enforceQoS) {
                autoreleasepool {
                    do { continuation.resume(returning: try operation()) } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
    }
    func download(
        job: DownloadJob, cache: URL, directory: URL, token: OperationToken,
        event: @escaping @MainActor @Sendable (DownloadEvent) -> Void
    ) async throws -> MediaPlan {
        let signIn = try await SignInStore.shared.snapshot(for: job.sourceURL)
        let options = try JSONSerialization.jsonObject(with: JSONEncoder().encode(job.effectiveOptions))
        var request: [String: Any] = [
            "url": job.sourceURL.absoluteString, "kind": job.kind.rawValue, "quality": job.quality.rawValue,
            "cache": cache.path, "directory": directory.path, "options": options,
            "exactQuality": job.codecAvailability?.exactQualities ?? false,
            "signIn": signIn,
            // Zero for automatic: several pieces of a stream at once, and one of a file.
            "parallel": UserDefaults.standard.integer(forKey: PreferenceKey.parallelPieces),
        ]
        request["item"] = job.playlist?.item
        let data = try JSONSerialization.data(withJSONObject: request)
        let payload = String(decoding: data, as: UTF8.self)
        let (stream, continuation) = AsyncStream<DownloadEvent>.makeStream()
        let consumer = Task {
            for await value in stream { await event(value) }
        }
        do {
            let plan = try await withTaskCancellationHandler {
                try await dispatch(on: downloadQueue) {
                    final class Reporter {
                        let continuation: AsyncStream<DownloadEvent>.Continuation
                        init(_ continuation: AsyncStream<DownloadEvent>.Continuation) {
                            self.continuation = continuation
                        }
                    }
                    let reporter = Reporter(continuation)
                    let context = Unmanaged.passUnretained(reporter).toOpaque()
                    guard !token.isCancelled else { throw CancellationError() }
                    guard
                        let raw = wrath_download(
                            Bundle.main.bundlePath, payload, token.pointer,
                            { json, context in
                                guard let json, let context,
                                    let value = try? JSONDecoder().decode(
                                        DownloadEvent.self, from: Data(String(cString: json).utf8))
                                else { return }
                                Unmanaged<Reporter>.fromOpaque(context).takeUnretainedValue().continuation.yield(value)
                            }, context)
                    else { throw EngineFailure(message: "The download engine returned no result.") }
                    withExtendedLifetime(reporter) {}
                    struct Reply: Decodable {
                        let plan: MediaPlan?
                        let error: String?
                        let signIn: Bool?
                    }
                    // Decoding frees the bridge's buffer, so it runs even when the result is discarded.
                    let decoded = Result { try decodeBridgeReply(raw, as: Reply.self) }
                    guard !token.isCancelled else { throw CancellationError() }
                    let reply = try decoded.get()
                    guard let plan = reply.plan else {
                        throw EngineFailure(
                            message: reply.error ?? "No media found.", needsSignIn: reply.signIn ?? false)
                    }
                    return plan
                }
            } onCancel: {
                token.cancel()
            }
            continuation.finish()
            await consumer.value
            return plan
        } catch {
            continuation.finish()
            await consumer.value
            throw error
        }
    }
    /// Reads what a link offers, or the video at `item` in its list.
    func inspect(url: URL, item: Int? = nil, cache: URL, token: OperationToken) async throws -> CodecAvailability {
        let signIn = try await SignInStore.shared.snapshot(for: url)
        return try await withTaskCancellationHandler {
            try await dispatch(on: inspectionQueue, urgent: true) {
                // A cancelled inspection may have waited behind extraction or
                // remux work. Drop it before entering the embedded interpreter.
                guard !token.isCancelled else { throw CancellationError() }
                var request: [String: Any] = [
                    "url": url.absoluteString, "cache": cache.path, "operation": "inspect", "signIn": signIn,
                ]
                request["item"] = item
                let data = try JSONSerialization.data(withJSONObject: request)
                guard
                    let raw = wrath_extract(
                        Bundle.main.bundlePath, String(decoding: data, as: UTF8.self), token.pointer)
                else {
                    throw EngineFailure(message: "Could not check available codecs.")
                }
                struct Reply: Decodable {
                    let availability: CodecAvailability?
                    let error: String?
                    let signIn: Bool?
                }
                let decoded = Result { try decodeBridgeReply(raw, as: Reply.self) }
                guard !token.isCancelled else { throw CancellationError() }
                let reply = try decoded.get()
                guard let availability = reply.availability else {
                    throw EngineFailure(
                        message: reply.error ?? "Could not check available codecs.",
                        needsSignIn: reply.signIn ?? false)
                }
                return availability
            }
        } onCancel: {
            token.cancel()
        }
    }
    /// Asks the website how large the file is that a download of a link checked just now saves. Nil when it won't say.
    func measure(_ question: SizeQuestion, of url: URL, cache: URL, token: OperationToken) async throws -> Int64? {
        let signIn = try await SignInStore.shared.snapshot(for: url)
        var options = DownloadOptions()
        options.videoCodec = question.videoCodec
        options.audioCodec = question.audioCodec
        options.audioTrack = question.audioTrack
        let request: [String: Any] = [
            "url": url.absoluteString, "cache": cache.path, "operation": "measure", "signIn": signIn,
            "kind": question.kind.rawValue, "quality": question.quality.rawValue, "exactQuality": true,
            "options": try JSONSerialization.jsonObject(with: JSONEncoder().encode(options)),
        ]
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
        return try await withTaskCancellationHandler {
            try await dispatch(on: sizeQueue) {
                guard !token.isCancelled else { throw CancellationError() }
                guard let raw = wrath_extract(Bundle.main.bundlePath, payload, token.pointer) else { return nil }
                struct Reply: Decodable { let bytes: Int64? }
                let reply = Result { try decodeBridgeReply(raw, as: Reply.self) }
                guard !token.isCancelled else { throw CancellationError() }
                return try reply.get().bytes
            }
        } onCancel: {
            token.cancel()
        }
    }
    /// Waits only for a link check that is running. A download doesn't mind: yt-dlp reads and writes each cached
    /// file at once, and fetches what is missing again.
    func clearExtractorCache(in support: URL) async throws {
        try await dispatch(on: inspectionQueue) {
            let token = OperationToken()
            guard
                let raw = wrath_extract(
                    Bundle.main.bundlePath, #"{"operation":"clearInspectionCache"}"#, token.pointer)
            else { throw EngineFailure(message: "Could not clear checked media details.") }
            struct Reply: Decodable {
                let cleared: Bool?
                let error: String?
            }
            let reply = try decodeBridgeReply(raw, as: Reply.self)
            guard reply.cleared == true else {
                throw EngineFailure(message: reply.error ?? "Could not clear checked media details.")
            }
            try LibraryFiles.clearExtractorCache(in: support)
        }
    }
    func probe(_ file: URL, token: OperationToken = OperationToken()) async -> SavedMediaInfo? {
        guard file.isFileURL else { return nil }
        return try? await dispatch(on: metadataQueue) {
            guard let raw = wrath_probe_media(file.path, token.pointer) else { return nil as SavedMediaInfo? }
            return try decodeBridgeReply(raw, as: SavedMediaInfo.self)
        }
    }
    /// Passes the bridge's progress on. Kept alive by the call it reports on.
    private final class ProcessingReporter {
        let callback: @Sendable (ProcessingPhase, Double?) -> Void
        init(_ callback: @escaping @Sendable (ProcessingPhase, Double?) -> Void) { self.callback = callback }

        static let status: WrathStatus = { phase, value, context in
            guard let context, let stage = ProcessingPhase(rawValue: phase) else { return }
            Unmanaged<ProcessingReporter>.fromOpaque(context).takeUnretainedValue().callback(
                stage, value.isFinite && value >= 0 ? min(1, value) : nil)
        }
    }

    /// Reads a NUL-terminated C string the bridge wrote into a fixed buffer.
    private static func text(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Saves the audio of a local file as an MP3, FLAC or WAV file next to `output`, returning the new file.
    func convert(
        _ input: URL, output: URL, to format: AudioFormat, bitrate: Int, tags: MediaTags, cover: URL?,
        segments: [SponsorSegment], token: OperationToken,
        progress: @escaping @Sendable (ProcessingPhase, Double?) -> Void
    ) async throws -> URL {
        let native: WrathAudioFormat =
            switch format {
            case .original: throw EngineFailure(message: "Choose a format to convert to.")
            case .mp3: WRATH_MP3
            case .flac: WRATH_FLAC
            case .wav: WRATH_WAV
            }
        let file = output.appendingPathExtension(format.rawValue)
        return try await dispatch(on: processingQueue) {
            let reporter = ProcessingReporter(progress)
            var error = [CChar](repeating: 0, count: 512)
            let nativeSegments = segments.map { WrathSegment(start: $0.start, end: $0.end) }
            let result = tags.withChapters { chapters in
                wrath_convert_audio(
                    input.path, file.path, native, Int32(bitrate), tags.title, tags.artist, chapters.baseAddress,
                    Int32(chapters.count), cover?.path ?? "", nativeSegments, Int32(nativeSegments.count),
                    token.pointer, Unmanaged.passUnretained(reporter).toOpaque(), &error, Int32(error.count),
                    ProcessingReporter.status)
            }
            withExtendedLifetime(reporter) {}
            if result < 0 { throw EngineFailure(message: Self.text(error)) }
            return file
        }
    }

    /// Combines one or two local files into `output`, returning the file with its chosen extension.
    func remux(
        inputs: [URL], output: URL, audioOnly: Bool, tags: MediaTags, token: OperationToken, cover: URL?,
        segments: [SponsorSegment], subtitle: MediaSubtitle?,
        progress: @escaping @Sendable (ProcessingPhase, Double?) -> Void
    ) async throws -> URL {
        guard let first = inputs.first, inputs.count <= 2 else {
            throw EngineFailure(message: "Media processing needs one or two inputs.")
        }
        let second = inputs.dropFirst().first
        return try await dispatch(on: processingQueue) {
            let reporter = ProcessingReporter(progress)
            let context = Unmanaged.passUnretained(reporter).toOpaque()
            var error = [CChar](repeating: 0, count: 512)
            var ext = [CChar](repeating: 0, count: 16)
            let nativeSegments = segments.map { WrathSegment(start: $0.start, end: $0.end) }
            let cues = subtitle?.cues ?? []
            let result = withCStrings(cues.map(\.text)) { texts in
                let nativeCues = zip(cues, texts).map { WrathSubtitleCue(start: $0.start, end: $0.end, text: $1) }
                return tags.withChapters { chapters in
                    wrath_remux(
                        first.path, second?.path ?? "", output.path, audioOnly ? 1 : 0,
                        token.pointer, context, &error, Int32(error.count), &ext, Int32(ext.count),
                        cover?.path ?? "", nativeSegments, Int32(nativeSegments.count),
                        nativeCues, Int32(nativeCues.count), subtitle?.language ?? "und",
                        subtitle?.name ?? "Subtitles", tags.title, tags.artist, chapters.baseAddress,
                        Int32(chapters.count), ProcessingReporter.status)
                }
            }
            withExtendedLifetime(reporter) {}
            if result < 0 { throw EngineFailure(message: Self.text(error)) }
            return output.appendingPathExtension(Self.text(ext))
        }
    }
}
