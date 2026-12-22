import ActivityKit
import Foundation

/// The Lock Screen and Dynamic Island activity for the running download. One activity follows Up Next from
/// download to download, so everything about the current one is in its state.
public struct DownloadActivityAttributes: ActivityAttributes {
    public enum Stage: String, Codable, Sendable {
        case preparing, downloading, paused, processing, finished, failed
        public var isRunning: Bool { self != .finished && self != .failed }
    }

    /// iOS limits this to 4 KB, so the app keeps the title short and the thumbnail small.
    public struct ContentState: Codable, Hashable, Sendable {
        /// The download, so a button never acts on a different one.
        public var id: String
        /// The media title, or a private title while App Lock is on.
        public var title: String
        /// The channel or website, or nil while App Lock is on.
        public var source: String?
        public var stage: Stage
        /// What is happening, such as "120 MB of 280 MB" or "Embedding thumbnail".
        public var detail: String
        /// "3.4 MB/s".
        public var rate: String?
        /// "1m 20s left".
        public var remaining: String?
        /// From 0 to 1, or nil while the size is unknown.
        public var fraction: Double?
        /// A small JPEG.
        public var thumbnail: Data?
        /// How many links wait in Up Next.
        public var waiting: Int
        /// Whether to offer Pause and Cancel, which App Lock turns off.
        public var controls: Bool

        public init(
            id: String, title: String, source: String?, stage: Stage, detail: String, rate: String? = nil,
            remaining: String? = nil, fraction: Double? = nil, thumbnail: Data? = nil, waiting: Int = 0,
            controls: Bool = false
        ) {
            self.id = id
            self.title = title
            self.source = source
            self.stage = stage
            self.detail = detail
            self.rate = rate
            self.remaining = remaining
            self.fraction = fraction.map { min(1, max(0, $0)) }
            self.thumbnail = thumbnail
            self.waiting = waiting
            self.controls = controls
        }
    }

    /// Opened when the activity is tapped, to show the download's progress in Wrath.
    public static let progressURL = URL(string: "wrath://download")!

    public init() {}
}
