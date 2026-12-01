import ActivityKit
import Foundation

/// The Lock Screen and Dynamic Island activity for the one running download.
public struct DownloadActivityAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable, Sendable {
        /// The media title, or a private title while App Lock is on.
        public var title: String
        /// What is happening, such as "Downloading · 42% · 3 MB/s".
        public var status: String
        /// From 0 to 1, or nil while the size is unknown.
        public var fraction: Double?
        public var finished: Bool
        public var failed: Bool

        public init(title: String, status: String, fraction: Double?, finished: Bool = false, failed: Bool = false) {
            self.title = title
            self.status = status
            self.fraction = fraction.map { min(1, max(0, $0)) }
            self.finished = finished
            self.failed = failed
        }

        private enum CodingKeys: String, CodingKey { case title, status, fraction, finished, failed }

        // Tolerates states saved by an earlier build, which had no `failed` value.
        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            title = try values.decode(String.self, forKey: .title)
            status = try values.decode(String.self, forKey: .status)
            fraction = try values.decodeIfPresent(Double.self, forKey: .fraction)
            finished = try values.decodeIfPresent(Bool.self, forKey: .finished) ?? false
            failed = try values.decodeIfPresent(Bool.self, forKey: .failed) ?? false
        }
    }

    /// Opened when the activity is tapped, to show the download's progress in Wrath.
    public static let progressURL = URL(string: "wrath://download")!

    public init() {}
}
