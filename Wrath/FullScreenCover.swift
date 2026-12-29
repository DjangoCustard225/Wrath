import Observation
import UIKit

/// Whether a photo or video covers all of Wrath. UIKit opens those, so SwiftUI doesn't know.
///
/// A sheet or an alert can't open beneath one. SwiftUI would try again as soon as the cover starts to close, and
/// iOS stops an app that presents something in the middle of the photo's closing animation.
@Observable @MainActor final class FullScreenCover {
    static let shared = FullScreenCover()
    private(set) var isOpen = false
    @ObservationIgnored private weak var controller: UIViewController?
    @ObservationIgnored private var onClose: () -> Void = {}
    @ObservationIgnored private var waiting: [() -> Void] = []

    func opened(_ controller: UIViewController, onClose: @escaping () -> Void = {}) {
        self.controller = controller
        self.onClose = onClose
        isOpen = true
    }

    /// Call when `controller` is gone, after its animation.
    func closed(_ controller: UIViewController) {
        // The next photo may have opened while this one was closing.
        if isOpen, controller === self.controller { finish() }
    }

    /// Runs `action` once nothing covers Wrath, closing whatever does.
    func close(animated: Bool = false, then action: @escaping () -> Void = {}) {
        waiting.append(action)
        guard isOpen, let controller, let presenter = controller.presentingViewController else { return finish() }
        // One that is already closing finishes on its own.
        guard !controller.isBeingDismissed else { return }
        presenter.dismiss(animated: animated) { [weak self] in self?.closed(controller) }
    }

    private func finish() {
        let actions = [onClose] + waiting
        controller = nil
        onClose = {}
        waiting = []
        if isOpen { isOpen = false }
        for action in actions { action() }
    }
}
