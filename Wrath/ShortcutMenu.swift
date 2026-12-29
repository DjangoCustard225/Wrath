import AppIntents
import SwiftUI
import WrathCore

/// A row in one of the shortcut's menus. Before iOS 26, which has `ShortcutCard`, iOS lists them itself.
struct ShortcutRow: AppEntity, Equatable {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Option" }
    static let defaultQuery = ShortcutRowQuery()

    let id: String
    let title: String
    let details: String?
    let icon: ShortcutIcon
    /// Whether a tap on it opens Wrath.
    var opensWrath = false

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)", subtitle: details.map { "\($0)" },
            image: DisplayRepresentation.Image(data: icon.picture, isTemplate: false, displayStyle: .circular))
    }

    /// The rows iOS was given. It names the chosen one by its `id` and asks for the rest again.
    @MainActor fileprivate static var shown: [String: ShortcutRow] = [:]
    @MainActor static func show(_ rows: [ShortcutRow]) { for row in rows { shown[row.id] = row } }
}

struct ShortcutRowQuery: EntityQuery {
    @MainActor func entities(for identifiers: [String]) async throws -> [ShortcutRow] {
        identifiers.compactMap { ShortcutRow.shown[$0] }
    }
}

extension ShortcutRow {
    // What to do with a link.
    static let video = ShortcutRow(id: "video", title: "Download Video", details: "Choose a quality", icon: .video)
    static let audio = ShortcutRow(
        id: "audio", title: "Download Audio", details: "Original, MP3, FLAC, or WAV", icon: .audio)
    static let gallery = ShortcutRow(
        id: "gallery", title: "Download Gallery", details: "Photos and clips in a post", icon: .gallery)
    static let playlist = ShortcutRow(
        id: "playlist", title: "Download Playlist", details: "Choose its videos in Wrath", icon: .playlist,
        opensWrath: true)
    static let more = ShortcutRow(
        id: "more", title: "More Options", details: "Choose them in Wrath", icon: .more, opensWrath: true)

    // What to do with a finished download.
    /// - Parameter opensWrath: iOS asks for permission only while Wrath is open.
    static func photos(opensWrath: Bool) -> ShortcutRow {
        ShortcutRow(
            id: "photos", title: "Save to Photos", details: "Keep a copy in your photo library", icon: .gallery,
            opensWrath: opensWrath)
    }
    static let share = ShortcutRow(
        id: "share", title: "Share", details: "Send it to a person or another app", icon: .share, opensWrath: true)
    static let play = ShortcutRow(id: "play", title: "Play", details: "Open it in Wrath", icon: .play, opensWrath: true)
    static let view = ShortcutRow(id: "play", title: "View", details: "Open it in Wrath", icon: .play, opensWrath: true)
    static let done = ShortcutRow(id: "done", title: "Done", details: "It stays in Wrath’s Library", icon: .done)

    static func openWrath(_ details: String) -> ShortcutRow {
        ShortcutRow(id: "open", title: "Open Wrath", details: details, icon: .more, opensWrath: true)
    }

    init(_ choice: ShortcutChoice, notes: [String?]) {
        id = choice.id
        title = choice.label
        details = ([choice.details] + notes).compactMap { $0 }.joined(separator: " · ")
        icon = choice.kind == .audio ? .audio : .video
    }
}

/// A white symbol on a coloured disc, in the colours SW-DLT uses.
enum ShortcutIcon: String {
    case video, audio, gallery, playlist, more, share, play, done

    var symbol: String {
        switch self {
        case .video: "film.fill"
        case .audio: "speaker.wave.2.fill"
        case .gallery: "photo.fill"
        case .playlist: "square.grid.3x3.fill"
        case .more: "ellipsis"
        case .share: "square.and.arrow.up"
        case .play: "play.fill"
        case .done: "checkmark"
        }
    }

    /// The disc's colours, from top to bottom.
    var colors: [Color] {
        switch self {
        case .video: Self.shades(0xF26E72, 0xF2595E)
        case .audio, .share: Self.shades(0x5673CA, 0x3E5FC1)
        case .playlist, .play: Self.shades(0xFF8C70, 0xFE7D5C)
        case .gallery: Self.shades(0xA49893, 0x958983)
        case .more, .done: Self.shades(0x8E97A2, 0x7F8894)
        }
    }

    private static func shades(_ colors: Int...) -> [Color] {
        colors.map { value in
            Color(
                red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
                blue: Double(value & 0xFF) / 255)
        }
    }

    private static let pictures: [ShortcutIcon: Data] = Dictionary(
        uniqueKeysWithValues: [video, audio, gallery, playlist, more, share, play, done].map { ($0, $0.drawn()) })
    var picture: Data { Self.pictures[self] ?? Data() }

    private func drawn() -> Data {
        let bounds = CGRect(x: 0, y: 0, width: 120, height: 120)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(bounds: bounds, format: format).pngData { _ in
            UIColor(colors[0]).setFill()
            UIBezierPath(ovalIn: bounds).fill()
            let configuration = UIImage.SymbolConfiguration(pointSize: 54, weight: .semibold)
            guard
                let image = UIImage(systemName: symbol, withConfiguration: configuration)?
                    .withTintColor(.white, renderingMode: .alwaysOriginal)
            else { return }
            let scale = min(1, 68 / max(image.size.width, image.size.height))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            image.draw(
                in: CGRect(
                    x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width,
                    height: size.height))
        }
    }
}
