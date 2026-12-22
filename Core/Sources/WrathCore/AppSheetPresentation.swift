import Foundation

public enum AppSheet: Equatable, Identifiable, Sendable {
    case addLink
    /// The add-link screen with a link filled in, from a reconnect retry or a shortcut.
    case prefilledLink(SharedLink)
    case download(UUID)
    case login(SocialPlatform)
    public var id: String {
        switch self {
        case .addLink: "add-link"
        case .prefilledLink(let link): "prefilled-link-" + link.url.absoluteString
        case .download(let id): "download-" + id.uuidString
        case .login(let site): "login-" + site.rawValue
        }
    }
}

/// Hand off native sheets only after the outgoing sheet has finished dismissing.
public struct AppSheetPresentation: Sendable {
    public private(set) var sheet: AppSheet?
    public private(set) var isDismissing = false
    private var pending: AppSheet?
    private var activeDownload: UUID?
    public init() {}

    public mutating func present(_ sheet: AppSheet) {
        guard self.sheet != sheet else { return }
        if self.sheet != nil || isDismissing {
            pending = sheet
            dismiss()
        } else {
            self.sheet = sheet
        }
    }
    public mutating func dismiss() {
        guard sheet != nil else { return }
        sheet = nil
        isDismissing = true
    }
    public mutating func didDismiss() {
        isDismissing = false
        sheet = pending
        pending = nil
    }
    /// Follows the running download. A download the user just started opens its progress; one that started
    /// from Up Next doesn't interrupt whatever is on screen.
    public mutating func downloadChanged(_ id: UUID?, presenting: Bool = true) {
        guard id != activeDownload else { return }
        activeDownload = id
        if let id, presenting {
            present(.download(id))
        } else {
            // Any progress sheet showing or waiting belongs to the previous download.
            if case .download = pending { pending = nil }
            if case .download = sheet { dismiss() }
        }
    }
}
