import Foundation

/// Why the engine couldn't check or download a link.
public struct EngineFailure: LocalizedError {
    public let message: String
    /// The website asked for an account, so signing in may help.
    public let needsSignIn: Bool
    public var errorDescription: String? { message }

    public init(message: String, needsSignIn: Bool = false) {
        self.message = message
        self.needsSignIn = needsSignIn
    }
}
