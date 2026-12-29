import Foundation

public enum AppSheet: Equatable, Identifiable, Sendable {
    case addLink
    /// The add-link screen with a link filled in, from a reconnect retry or a shortcut.
    case prefilledLink(SharedLink)
    case download(UUID)
    case login(Website)
    public var id: String {
        switch self {
        case .addLink: "add-link"
        case .prefilledLink(let link): "prefilled-link-" + link.url.absoluteString
        case .download(let id): "download-" + id.uuidString
        case .login(let site): "login-" + site.id
        }
    }
}

/// Hands off native sheets only after the outgoing sheet has finished dismissing, and closes one only after it has
/// finished opening. SwiftUI loses track of a sheet that is told to close while it slides up, and leaves it there.
public struct AppSheetPresentation: Sendable {
    public private(set) var sheet: AppSheet?
    public private(set) var isDismissing = false
    private var pending: AppSheet?
    private var hasAppeared = false
    private var closesOnceShown = false
    private var activeDownload: UUID?
    public init() {}

    public mutating func present(_ sheet: AppSheet) {
        if self.sheet == sheet {
            pending = nil
            closesOnceShown = false
        } else if self.sheet != nil || isDismissing {
            pending = sheet
            close()
        } else {
            self.sheet = sheet
        }
    }
    /// Closes whatever is open or about to open.
    public mutating func closeAll() {
        pending = nil
        close()
    }
    /// The sheet is all the way up.
    public mutating func didAppear() {
        guard sheet != nil else { return }
        hasAppeared = true
        if closesOnceShown { dismiss() }
    }
    private mutating func close() {
        if hasAppeared { dismiss() } else { closesOnceShown = sheet != nil }
    }
    /// The user is closing the sheet.
    public mutating func dismiss() {
        guard sheet != nil else { return }
        sheet = nil
        hasAppeared = false
        closesOnceShown = false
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
            if case .download = sheet { close() }
        }
    }
}
