import CoreTransferable
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WrathCore

/// Wrath's share sheet entry: shows what was shared, then downloads it now or opens it in Wrath with more options.
@objc(WrathShareViewController)
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        // Wrath's own black, as on the add-link screen, rather than the lighter one iOS gives to sheets.
        if traitCollection.userInterfaceIdiom == .phone { traitOverrides.userInterfaceLevel = .base }
        let host = UIHostingController(
            rootView: ShareView(
                model: model,
                open: { [weak self] link, preset in self?.handOff(link, preset: preset) },
                cancel: { [weak self] in self?.extensionContext?.completeRequest(returningItems: nil) }))
        // The sheet has no text fields. A keyboard that was open in another app would still make room for itself here.
        host.safeAreaRegions = .container
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { model.show(await sharedLinks()) }
    }

    /// Wrath receives only the chosen link, never the whole shared text, so long captions can't cut it off.
    private func handOff(_ link: URL, preset: SharePreset) {
        if let url = LinkHandoff.appURL(for: link.absoluteString, preset: preset) { open(url) }
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// The shared web page, or every link in shared text such as a caption. Sharing is a deliberate choice,
    /// so links to any site count, unlike pasting.
    private func sharedLinks() async -> [URL] {
        let providers = (extensionContext?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }
            .flatMap { $0.attachments ?? [] }
        var links: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = await load(URL.self, from: provider), !url.isFileURL,
                let link = LinkInput.parse(url.absoluteString)
            {
                links.append(link)
            }
        }
        if links.isEmpty {
            for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                if let text = await load(String.self, from: provider) { links += LinkInput.links(in: text) }
            }
        }
        return LinkInput.withoutRepeats(links)
    }

    private func load<Value: Transferable & Sendable>(_ type: Value.Type, from provider: NSItemProvider) async
        -> Value?
    {
        await withCheckedContinuation { continuation in
            _ = provider.loadTransferable(type: type) { continuation.resume(returning: try? $0.get()) }
        }
    }

    /// Extensions have no supported API for opening their app. Like other share extensions, this finds the
    /// application in the responder chain and calls `open(_:options:completionHandler:)` through the runtime,
    /// since the method is unavailable to extension code at compile time.
    private func open(_ url: URL) {
        typealias OpenURL = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let current = responder {
            if current is UIApplication, current.responds(to: selector), let method = current.method(for: selector) {
                unsafeBitCast(method, to: OpenURL.self)(current, selector, url as NSURL, NSDictionary(), nil)
                return
            }
            responder = current.next
        }
    }
}
