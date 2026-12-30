import UIKit
import VideoToolbox
import WrathCore

/// What else happens to a finished download, which is always saved in Library.
enum AfterDownload: String, CaseIterable {
    case off, photos, shareMenu

    static var current: AfterDownload {
        UserDefaults.standard.string(forKey: PreferenceKey.afterDownload).flatMap(AfterDownload.init) ?? .off
    }

    var title: String {
        switch self {
        case .off: "Off"
        case .photos: "Photos"
        case .shareMenu: "Share menu"
        }
    }

    var summary: String {
        switch self {
        case .off: "Downloads are saved in Library."
        case .photos:
            "Videos and photos are also added to the Photos app. Formats it doesn’t support can’t be chosen, and audio stays in Library."
        case .shareMenu:
            "The share menu opens when a download finishes, or once you return to Wrath. A playlist opens it once, at the end."
        }
    }
}

extension CodecAvailability {
    private static let decodesAV1 = VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)

    /// What can be chosen from, given what happens to the download afterwards.
    func limited(for next: AfterDownload) -> CodecAvailability {
        next == .photos ? limitedToPhotos(decodesAV1: Self.decodesAV1) : self
    }

    /// `options` as a download uses them, given what happens to it afterwards.
    func following(_ next: AfterDownload, _ options: DownloadOptions, kind: MediaKind, quality: Quality)
        -> DownloadOptions
    {
        guard next == .photos, kind == .video else { return options }
        return optionsForPhotos(options, quality: quality, decodesAV1: Self.decodesAV1)
    }

    func photosRefuses(_ options: DownloadOptions, quality: Quality) -> Bool {
        photosRefuses(options, quality: quality, decodesAV1: Self.decodesAV1)
    }
}

/// Opens the share menu for finished downloads as soon as nothing else is on screen.
@MainActor final class FinishedShareMenu {
    private var waiting: [JobItem] = []
    private var opening: Task<Void, Never>?

    func share(_ items: [JobItem]) {
        waiting += items
        openWhenFree()
    }

    /// Call when Wrath comes to the front, too. It doesn't wait in the background.
    func openWhenFree() {
        guard opening == nil, !waiting.isEmpty else { return }
        opening = Task {
            while !waiting.isEmpty, UIApplication.shared.applicationState == .active {
                if let presenter = Self.freePresenter {
                    await open(from: presenter)
                } else {
                    try? await Task.sleep(for: .milliseconds(300))
                }
            }
            opening = nil
        }
    }

    /// The main screen, unless a sheet, an alert, a photo or the lock screen covers it.
    private static var freePresenter: UIViewController? {
        guard AppLockServices.controller.isUnlocked, !FullScreenCover.shared.isOpen,
            let controller = UIViewController.topmost, controller.presentingViewController == nil,
            controller.presentedViewController == nil
        else { return nil }
        return controller
    }

    private func open(from presenter: UIViewController) async {
        // Deleted while they waited, perhaps.
        let urls = waiting.filter { $0.job.state == .completed }.flatMap(\.savedURLs)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        waiting = []
        guard !urls.isEmpty else { return }
        let menu = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        // An iPad shows it as a popover, which needs a place.
        if let popover = menu.popoverPresentationController, let view = presenter.view {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        FullScreenCover.shared.opened(menu)
        presenter.present(menu, animated: true)
        // However it closes: after sharing, by a swipe, or for a link that Wrath was opened with.
        while menu.presentingViewController != nil { try? await Task.sleep(for: .milliseconds(300)) }
        FullScreenCover.shared.closed(menu)
    }
}
