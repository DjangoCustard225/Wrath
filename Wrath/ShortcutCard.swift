import AppIntents
import SwiftUI

/// The card iOS shows over whatever app is open while the shortcut asks something or downloads. One card stays from
/// the first question to the last, because iOS neither closes nor replaces it before the action is done.
@MainActor final class ShortcutCard {
    struct Content: Equatable {
        var heading: String
        var subject: String
        var rows: [ShortcutRow]
        /// Set while something is going on. The first row then says what, and can't be tapped.
        var progress: Progress?

        enum Progress: Equatable {
            case unknown
            case fraction(Double)
        }
    }

    private enum Ending {
        case done
        /// With the error that ends the shortcut without a message.
        case cancelled(any Error)
    }

    /// iOS asks for a card's content by its `id`, also shortly after it ended.
    private static var cards: [String: ShortcutCard] = [:]
    static func content(of id: String) -> Content? { cards[id]?.content }
    static func pick(_ row: String, in id: String) async { await cards[id]?.pick(row) }

    /// Called when Cancel is tapped.
    var onCancel: (() -> Void)?
    var isClosed: Bool { ending != nil }
    /// Set once Cancel was tapped. iOS shows a message for any other error, even a `CancellationError`.
    var cancellation: (any Error)? { if case .cancelled(let error) = ending { error } else { nil } }
    /// While it is, iOS doesn't let the action open Wrath. Only a tap on a row can.
    var isShowing: Bool { isOpen && !isClosed }
    /// The row tapped last.
    private(set) var tapped: ShortcutRow?

    private let id = UUID().uuidString
    private var content: Content?
    private var isOpen = false
    private var ending: Ending?
    private var isPicking = false
    private var answer: CheckedContinuation<ShortcutRow, any Error>?

    /// Shows a list and waits for a tap on one of its rows. Throws if the card is closed instead.
    @available(iOS 26, *)
    func ask(
        _ heading: String, about subject: String, _ rows: [ShortcutRow], from intent: DownloadLinkIntent
    ) async throws -> ShortcutRow {
        try Task.checkCancellation()
        guard !isClosed else { throw CancellationError() }
        update(Content(heading: heading, subject: subject, rows: rows))
        if !isOpen { open(from: intent) }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { answer = $0 }
        } onCancel: {
            Task { @MainActor in self.end(.done) }
        }
    }

    /// Changes what the open card shows.
    func update(_ content: Content) {
        guard content != self.content, !isClosed else { return }
        self.content = content
        guard isOpen, !isPicking else { return }
        if #available(iOS 26, *) { ShortcutCardSnippet.reload() }
    }

    /// Changes the second line of the heading while `rows` are still on the card.
    func rename(_ subject: String, above rows: [ShortcutRow]) {
        guard var content, content.rows == rows else { return }
        content.subject = subject
        update(content)
    }

    /// Call when the action is done, which closes the card.
    func finish() { end(.done) }

    @available(iOS 26, *) private func open(from intent: DownloadLinkIntent) {
        Self.cards = Self.cards.filter { !$0.value.isClosed }
        Self.cards[id] = self
        isOpen = true
        Task {
            do {
                try await intent.requestConfirmation(
                    actionName: .custom(
                        acceptLabel: "Done", acceptAlternatives: [], denyLabel: "Cancel", denyAlternatives: [],
                        destructive: false),
                    showDialogAsPrompt: false, snippetIntent: ShortcutCardSnippet(card: id))
                end(.done)
            } catch { end(.cancelled(error)) }
        }
    }

    private func pick(_ id: String) async {
        guard let content,
            let row = content.rows.dropFirst(content.progress == nil ? 0 : 1).first(where: { $0.id == id })
        else { return }
        tapped = row
        guard let answer else { return }
        self.answer = nil
        isPicking = true
        answer.resume(returning: row)
        // iOS draws the card again after this. What comes next is often there within a moment.
        for _ in 0..<20 where self.content == content && !isClosed { try? await Task.sleep(for: .milliseconds(20)) }
        isPicking = false
    }

    private func end(_ ending: Ending) {
        guard self.ending == nil else { return }
        self.ending = ending
        if case .cancelled = ending { onCancel?() }
        onCancel = nil
        answer?.resume(throwing: CancellationError())
        answer = nil
    }
}

/// A heading over full-width rows.
private struct ShortcutCardView: View {
    private static let inset: CGFloat = 24
    private static let iconSize: CGFloat = 31
    private static let textInset: CGFloat = 66
    /// iOS puts this much space around a card's content.
    private static let margin: CGFloat = 15
    let card: String
    let content: ShortcutCard.Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 1) {
                Text(content.heading).minimumScaleFactor(0.75)
                Text(content.subject).truncationMode(.tail)
            }
            .font(Self.font(17, .semibold)).lineLimit(1)
            .padding(.horizontal, Self.inset).padding(.top, 5).padding(.bottom, 15)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            line
            if let progress = content.progress, let row = content.rows.first {
                label(row).accessibilityElement(children: .combine)
                bar(progress, color: row.icon.colors[0])
            }
            ForEach(content.progress == nil ? content.rows : Array(content.rows.dropFirst()), id: \.id) { row in
                if row.id != content.rows.first?.id { line.padding(.leading, Self.textInset) }
                if row.opensWrath {
                    Button(intent: PickRowInWrathIntent(card: card, row: row.id)) { label(row) }
                } else {
                    Button(intent: PickRowIntent(card: card, row: row.id)) { label(row) }
                }
            }
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, -Self.margin)
    }

    /// iOS enlarges the usual text styles on these cards. This has the size of a list's text, along with the text
    /// size chosen in Settings, as far as one line allows.
    private static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: min(UIFontMetrics(forTextStyle: .body).scaledValue(for: size), size * 1.4), weight: weight)
    }

    private var line: some View { Rectangle().fill(.primary.opacity(0.25)).frame(height: 1 / 3) }

    private func label(_ row: ShortcutRow) -> some View {
        HStack(spacing: Self.textInset - Self.inset - Self.iconSize) {
            Image(systemName: row.icon.symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                .frame(width: Self.iconSize, height: Self.iconSize)
                .background(LinearGradient(colors: row.icon.colors, startPoint: .top, endPoint: .bottom), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(row.title).font(Self.font(17, .semibold))
                if let details = row.details { Text(details).font(Self.font(13)).foregroundStyle(.secondary) }
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Self.inset).padding(.vertical, 6)
        .frame(minHeight: 54).contentShape(.rect)
    }

    private func bar(_ progress: ShortcutCard.Content.Progress, color: Color) -> some View {
        let value = if case .fraction(let value) = progress { value } else { 0.0 }
        return ProgressView(value: value).progressViewStyle(.linear).tint(color)
            .padding(.leading, Self.textInset).padding(.trailing, Self.inset).padding(.top, 2).padding(.bottom, 16)
            .accessibilityHidden(progress == .unknown)
    }
}

/// Draws the card. iOS runs this again after every tap and `reload()`.
@available(iOS 26, *) struct ShortcutCardSnippet: SnippetIntent {
    static var title: LocalizedStringResource { "Download" }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Card") var card: String

    init() {}
    init(card: String) { self.card = card }

    @MainActor func perform() async throws -> some IntentResult & ShowsSnippetView {
        .result(view: ShortcutCard.content(of: card).map { ShortcutCardView(card: card, content: $0) })
    }
}

/// A tap on one of the card's rows.
struct PickRowIntent: AppIntent {
    static var title: LocalizedStringResource { "Choose Option" }
    static var isDiscoverable: Bool { false }
    @Parameter(title: "Card") var card: String
    @Parameter(title: "Row") var row: String

    init() {}
    init(card: String, row: String) {
        self.card = card
        self.row = row
    }

    @MainActor func perform() async throws -> some IntentResult {
        await ShortcutCard.pick(row, in: card)
        return .result()
    }
}

/// A tap on a row that opens Wrath.
struct PickRowInWrathIntent: AppIntent {
    static var title: LocalizedStringResource { "Choose Option in Wrath" }
    static var isDiscoverable: Bool { false }
    #if WRATH_COMPATIBILITY
        static var openAppWhenRun: Bool { true }
    #else
        static var supportedModes: IntentModes { .foreground }
    #endif
    @Parameter(title: "Card") var card: String
    @Parameter(title: "Row") var row: String

    init() {}
    init(card: String, row: String) {
        self.card = card
        self.row = row
    }

    @MainActor func perform() async throws -> some IntentResult {
        await ShortcutCard.pick(row, in: card)
        return .result()
    }
}
