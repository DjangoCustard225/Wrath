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
}

private struct AlertHold: ViewModifier {
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { ScreenSheets.shared.open.insert(id) }
            .onDisappear { ScreenSheets.shared.open.remove(id) }
    }
}
