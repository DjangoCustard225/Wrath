import SwiftUI
import UIKit

/// Builds the share sheet for any set of saved files.
struct ActivityShareSheet: View {
    let urls: [URL]
    var body: some View {
        ActivityController(urls: urls).ignoresSafeArea().presentationDetents([.medium, .large]).holdsAlerts()
    }
}

private struct ActivityController: UIViewControllerRepresentable {
    let urls: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: urls, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
