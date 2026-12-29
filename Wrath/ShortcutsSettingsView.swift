import AppIntents
import SwiftUI

/// Settings › Shortcuts: how to download from the share menu of any app without opening Wrath.
struct ShortcutsSettingsView: View {
    private static let steps: [(symbol: String, text: LocalizedStringKey)] = [
        ("plus", "In Shortcuts, make a new shortcut and add the action **Download with Wrath**."),
        ("info.circle", "Tap the info button and turn on **Show in Share Sheet**."),
        ("link", "In the action, tap **Link** and choose **Shortcut Input**."),
        (
            "doc.on.clipboard",
            "Where it says what to do without input, choose **Get Clipboard** to use a link you copied."
        ),
        ("square.and.arrow.up", "In any app, share a link and pick your shortcut."),
    ]

    var body: some View {
        Form {
            Section {
                ForEach(Self.steps, id: \.symbol) { step in
                    Label {
                        Text(step.text)
                    } icon: {
                        Image(systemName: step.symbol).foregroundStyle(.orange)
                    }
                    .padding(.vertical, 2)
                }
                ShortcutsLink().shortcutsLinkStyle(.automaticOutline)
                    .frame(maxWidth: .infinity).padding(.vertical, 4)
            } header: {
                Text("Download without opening Wrath")
            } footer: {
                Text(footer)
            }
            Section("In the action") {
                Text(
                    "**Ask Each Time** shows menus for what to save and what to do with it. Choose a format and quality to skip them."
                )
                Text("The downloaded files go to the next action, so a shortcut can rename, send, or convert them.")
            }
        }
        .navigationTitle("Shortcuts").navigationBarTitleDisplayMode(.inline)
    }

    private var footer: String {
        if #available(iOS 27, *) {
            return "Downloads are saved in Library too. Wrath opens for playlists, sign-ins, and while App Lock is on."
        }
        return
            "Downloads are saved in Library too. Wrath opens for playlists, sign-ins, downloads that take longer than about 20 seconds, and while App Lock is on."
    }
}
