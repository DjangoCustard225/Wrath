import SwiftUI

/// A brief confirmation. Each one is new, so doing the same thing twice says so twice.
struct Toast: Equatable {
    let text: String
    private let id = UUID()

    init(_ text: String) { self.text = text }
}

/// Shows a toast at the top of the screen, and hides it again.
struct ToastOverlay: View {
    @Binding var toast: Toast?

    var body: some View {
        ZStack {
            if let toast {
                Label(toast.text, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: toast) {
                        AccessibilityNotification.Announcement(toast.text).post()
                        // A newer one ends this wait, and must not be hidden by it.
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        self.toast = nil
                    }
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        // Animates the toast in and out, whatever set it.
        .animation(.smooth, value: toast)
    }
}
