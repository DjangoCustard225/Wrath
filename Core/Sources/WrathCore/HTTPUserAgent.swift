import Foundation

public enum HTTPUserAgent {
    /// The browser's User-Agent, or nil if it is empty or can't be sent as a header.
    public static func validated(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 1024, value.utf8.allSatisfy({ $0 >= 32 && $0 < 127 })
        else { return nil }
        return value
    }
}
