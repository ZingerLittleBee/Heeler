import Observation
import SwiftUI
import HeelerCore
import HeelerChatCore

@MainActor
@Observable
final class ChatBubbleNotes {
    struct Note: Equatable {
        var caption: String
        var status: ChatEchoStatus?
        var footer: String?
    }

    private struct FoldKey: Hashable {
        var id: ChatEntryID
        var length: Int
        var width: CGFloat
        var typography: ChatSelectableTypography
    }

    static let foldsOver = 5
    static let foldedTo = 4

    private(set) var notes: [ChatEntryID: Note] = [:]
    var columnWidth: CGFloat = 0
    @ObservationIgnored var isOpen: @MainActor (ChatEntryID) -> Bool = { _ in false }
    @ObservationIgnored var toggle: @MainActor (ChatEntryID) -> Void = { _ in }
    @ObservationIgnored private var folds: [FoldKey: Bool] = [:]

    func note(for row: ChatRowID) -> (id: ChatEntryID, note: Note)? {
        guard case .entry(let id) = row, let note = notes[id] else { return nil }
        return (id, note)
    }

    func show(_ notes: [ChatEntryID: Note]) {
        if self.notes != notes { self.notes = notes }
    }

    func isFoldable(_ id: ChatEntryID, text: String, typography: ChatSelectableTypography) -> Bool {
        let width = textWidth
        guard width > 0 else { return false }
        let key = FoldKey(id: id, length: text.utf8.count, width: width, typography: typography)
        if let known = folds[key] { return known }
        let meter = ChatMarkdownLineMeter(
            typography: typography, textStyle: .body, width: width, hang: nil, scrollsCode: false)
        let isLong = meter.lines(in: text, limit: Self.foldsOver + 1) > Self.foldsOver
        if folds.count > 240 { folds.removeAll(keepingCapacity: true) }
        folds[key] = isLong
        return isLong
    }

    private var textWidth: CGFloat {
        let column = min(columnWidth, ChatTimelineMetrics.maximumContentWidth)
        return column - 2 * ChatTimelineMetrics.horizontalPadding - ChatBubbleMetrics.leadingSpace
            - 2 * ChatBubbleMetrics.horizontalPadding
    }
}

enum ChatBubbleMetrics {
    static let leadingSpace: CGFloat = 48
    static let horizontalPadding: CGFloat = 14
    static let verticalPadding: CGFloat = 10
}

extension EnvironmentValues {
    @Entry var chatBubbleNotes: ChatBubbleNotes? = nil
}
