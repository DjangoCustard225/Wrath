import UIKit
@preconcurrency import UserNotifications
import WrathCore

/// Notifies when a download finishes or fails while Wrath is in the background.
@MainActor enum DownloadNotifier {
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: PreferenceKey.notifyWhenFinished) as? Bool ?? true
    }

    /// Asks once, when a download starts, so the prompt arrives with context.
    static func requestPermissionIfNeeded() {
        guard isEnabled else { return }
        // The async calls avoid completion handlers, which UserNotifications runs on a background queue.
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    static func post(for job: DownloadJob, hideDetails: Bool) {
        guard isEnabled, job.state == .completed || job.state == .failed,
            UIApplication.shared.applicationState != .active
        else { return }
        let notice = DownloadNotice(state: job.state, mediaTitle: job.title, error: job.error, hideDetails: hideDetails)
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: "download-" + job.id.uuidString, content: content, trigger: nil)
        Task { try? await UNUserNotificationCenter.current().add(request) }
    }
}
