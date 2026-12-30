import Foundation

public struct TransferPresentation: Sendable {
    public let received: Int64
    public let total: Int64?
    public let speed: Double
    public let eta: Double?
    public var fraction: Double? {
        total.flatMap { $0 > 0 ? min(1, Double(received) / Double($0)) : nil }
    }
}

/// Five-second rolling speed; ETA needs two seconds of real transfer samples.
public struct TransferPresentationMeter {
    private var samples: [(time: Double, bytes: Int64)] = []
    public init() {}
    public mutating func sample(bytes: Int64, total: Int64?, time: Double) -> TransferPresentation {
        if let last = samples.last, time < last.time || bytes < last.bytes { samples.removeAll() }
        samples.append((time, max(0, bytes)))
        while samples.count > 2 && samples[1].time <= time - 5 { samples.removeFirst() }
        let first = samples[0]
        let elapsed = time - first.time
        let speed = elapsed >= 1 ? Double(max(0, bytes - first.bytes)) / elapsed : 0
        let knownTotal = total.flatMap { $0 > 0 ? $0 : nil }
        let eta = knownTotal.flatMap { elapsed >= 2 && speed > 1 && bytes < $0 ? Double($0 - bytes) / speed : nil }
        return TransferPresentation(received: max(0, bytes), total: knownTotal, speed: speed, eta: eta)
    }
}

public enum ProcessingPhase: Int32, Sendable {
    case preparing = 0
    case cutting, subtitles, artwork, copying, finalizing, saving, converting
    public var label: String {
        switch self {
        case .preparing: "Preparing file"
        case .cutting: "Preparing cuts"
        case .subtitles: "Preparing subtitles"
        case .artwork: "Embedding thumbnail"
        case .copying: "Writing media"
        case .finalizing: "Finalizing file"
        case .saving: "Saving file"
        case .converting: "Converting audio"
        }
    }
}

extension FormatStyle where Self == FloatingPointFormatStyle<Double>.Percent {
    /// "42%", rounded down so nothing says 100% before it is done.
    public static var progress: Self { .percent.precision(.fractionLength(0)).rounded(rule: .down) }
}

public enum TransferLabels {
    /// "3.4 MB". ByteCountFormatter alone would say "Zero KB".
    public static func bytes(_ count: Int64) -> String {
        count == 0 ? "0 KB" : ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// "≈ 42 MB", or "9–23 MB" when it could be anything in between.
    public static func estimate(_ range: ClosedRange<Int64>) -> String {
        guard range.lowerBound < range.upperBound else { return "≈ " + bytes(range.lowerBound) }
        // Both in the unit of the larger one, and no finer than the guess is.
        let (scale, unit) =
            switch range.upperBound {
            case 1_000_000_000...: (1e9, "GB")
            case 1_000_000...: (1e6, "MB")
            default: (1e3, "KB")
            }
        let (low, high) = (Double(range.lowerBound) / scale, Double(range.upperBound) / scale)
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(high < 10 ? 1 : 0))
        return "\(low.formatted(format))–\(high.formatted(format)) \(unit)"
    }

    /// How much there is to download: "42 MB", or "≈ 42 MB" while the website hasn't said.
    public static func total(_ count: Int64, isEstimate: Bool) -> String {
        (isEstimate ? "≈ " : "") + bytes(count)
    }

    /// "≈ 5 min" or "≈ 1 hr 10 min". Nil when the time isn't known.
    public static func timeLeft(_ seconds: Double) -> String? {
        guard seconds.isFinite, seconds > 0, seconds < 1e9 else { return nil }
        if seconds < 60 { return "< 1 min" }
        let (hours, minutes) = Int(ceil(seconds / 60)).quotientAndRemainder(dividingBy: 60)
        let parts = [hours > 0 ? "\(hours) hr" : nil, minutes > 0 ? "\(minutes) min" : nil]
        return "≈ " + parts.compactMap { $0 }.joined(separator: " ")
    }
}

public enum DownloadWarnings {
    public static func appending(_ warning: String, to current: String?) -> String {
        var parts = (current ?? "").components(separatedBy: " · ").filter { !$0.isEmpty }
        if !parts.contains(warning) { parts.append(warning) }
        return parts.joined(separator: " · ")
    }
    public static func savedInWrath(insteadOf folder: String, reason: String? = nil) -> String {
        savedInWrath + " because “\(folder)” couldn’t be " + (reason.map { "used: " + $0 } ?? "reached")
    }
    private static let savedInWrath = "Saved in Wrath’s own folder"

    /// Whether part of a post is missing.
    public static func lacksAttachments(_ warning: String?) -> Bool {
        warning?.contains(someAttachments) == true
    }
    private static let someAttachments = "Some attachments were not included"

    /// What a saved file lacks, in a few words. Nil for the extractor's own notes, which don't mean that anything
    /// is missing.
    public static func summary(_ warning: String?) -> String? {
        guard let warning else { return nil }
        if warning.contains("Saved images only;") { return "Photos only" }
        if lacksAttachments(warning) { return "Some attachments not saved" }
        var missing: [String] = []
        if warning.contains("Saved without thumbnail") { missing.append("thumbnail") }
        if warning.contains("Saved without subtitles") { missing.append("subtitles") }
        if missing.isEmpty, warning.contains(savedInWrath) { return savedInWrath }
        return missing.isEmpty ? nil : "Saved without " + missing.joined(separator: " and ")
    }
}
