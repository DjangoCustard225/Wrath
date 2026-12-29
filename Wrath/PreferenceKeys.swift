/// UserDefaults keys. Their values are persisted, so existing keys must never change.
enum PreferenceKey {
    static let mediaKind = "kind"
    static let quality = "quality"
    static let downloadOptions = "downloadOptions"
    static let librarySort = "librarySort"
    static let notifyWhenFinished = "notifyWhenFinished"
    static let afterDownload = "afterDownload"
    static let saveFolder = "saveFolder"
    static let saveFolders = "saveFolders"
    static let sortsByWebsite = "sortsByWebsite"
    static let backgroundMode = "backgroundMode"
    static let parallelPieces = "parallelPieces"

    static func socialBrowserUserAgent(_ site: String) -> String { "socialBrowserUserAgent.\(site)" }
}
