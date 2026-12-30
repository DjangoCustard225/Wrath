import Observation
import SwiftUI

/// The sheets that screens open on their own. An alert from the app's root would close them, along with anything typed
/// there, so it waits until they are gone.
@Observable @MainActor final class ScreenSheets {
    static let shared = ScreenSheets()
    fileprivate var open: Set<UUID> = []
    var isEmpty: Bool { open.isEmpty }
}

extension View {
    /// Use on the content of a sheet that isn't one of `AppSheetPresentation`'s.
    func holdsAlerts() -> some View { modifier(AlertHold()) }

    /// Gives a sheet that fills the screen the same black as the tabs. In dark mode iOS lightens whatever opens above
    /// a page. An iPad's sheets float over the page, so they stay lighter to stand out from it.
    func matchesTabs() -> some View { background(BaseLevel()) }
}

private struct BaseLevel: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        override func viewDidLoad() {
            super.viewDidLoad()
            view.isUserInteractionEnabled = false
        }

        // Early enough for the sheet to slide up in its final colors.
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        private func apply() {
            guard traitCollection.userInterfaceIdiom == .phone else { return }
            var sheet: UIViewController = self
            while let parent = sheet.parent { sheet = parent }
            guard sheet.presentingViewController != nil,
                sheet.traitOverrides.contains(UITraitUserInterfaceLevel.self) == false
            else { return }
            sheet.traitOverrides.userInterfaceLevel = .base
        }
    }
}

private struct AlertHold: ViewModifier {
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { ScreenSheets.shared.open.insert(id) }
            .onDisappear { ScreenSheets.shared.open.remove(id) }
    }
}
