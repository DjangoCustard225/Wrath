import SwiftUI

/// A brief confirmation at the top of the screen that hides itself.
struct ToastOverlay: View {
    @Binding var message: String?

    var body: some View {
        ZStack {
            if let message {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(2))
                        self.message = nil
                    }
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        // Animates the toast in and out, whatever set the message.
        .animation(.smooth, value: message)
    }
}
