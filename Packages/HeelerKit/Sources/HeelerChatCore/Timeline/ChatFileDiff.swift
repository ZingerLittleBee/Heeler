import Foundation
import HeelerCore

package struct ChatFileDiff: Equatable, Sendable {
    package struct Hunk: Identifiable, Equatable, Sendable {
        package var unchangedBefore: Int?
        package var diff: DiffHunk

        package var id: Int { diff.id }

        package init(unchangedBefore: Int? = nil, diff: DiffHunk) {
            self.unchangedBefore = unchangedBefore
            self.diff = diff
        }
    }

    package enum FlatRow: Identifiable, Equatable, Sendable {
        case gap(id: Int, count: Int)
        case line(DiffLine)

        package enum ID: Hashable, Sendable {
            case gap(Int)
            case line(Int)
        }

        package var id: ID {
            switch self {
            case .gap(let id, _): .gap(id)
            case .line(let line): .line(line.id)
            }
        }
    }

    package var hunks: [Hunk]
    package var flatRows: [FlatRow]
    package var hiddenLines: Int
    package var numberDigits: Int
    package var wordChanges: [Int: [Range<Int>]]

    package init(_ file: ChatFileChange) {
        var hunks: [Hunk] = []
        var flatRows: [FlatRow] = []
        var shown = 0
        var widest = 0
        var wordChanges: [Int: [Range<Int>]] = [:]
        var previous: ChatDiffHunk?
        for (index, recorded) in file.hunks.enumerated() {
            var old = recorded.oldStart
            var new = recorded.newStart
            var lines: [DiffLine] = []
            for text in recorded.lines {
                if ChatDiffHunk.isNewlineMarker(text) {
                    if !lines.isEmpty { lines[lines.count - 1].missingNewline = true }
                    continue
                }
                let line: DiffLine
                switch text.first {
                case "+":
                    line = DiffLine(id: shown, kind: .added, oldNumber: nil, newNumber: new, text: Self.code(of: text))
                    new += 1
                case "-":
                    line = DiffLine(id: shown, kind: .removed, oldNumber: old, newNumber: nil, text: Self.code(of: text))
                    old += 1
                default:
                    line = DiffLine(id: shown, kind: .context, oldNumber: old, newNumber: new, text: Self.code(of: text))
                    old += 1
                    new += 1
                }
                widest = max(widest, Self.number(of: line) ?? 0)
                lines.append(line)
                shown += 1
            }
            if !lines.isEmpty {
                let diff = DiffHunk(
                    id: index, oldStart: recorded.oldStart, oldCount: recorded.oldLines,
                    newStart: recorded.newStart, newCount: recorded.newLines, section: "", lines: lines)
                let gap = previous.map { recorded.oldStart - ($0.oldStart + $0.oldLines) }
                let unchangedBefore = gap.flatMap { $0 > 0 ? $0 : nil }
                hunks.append(Hunk(unchangedBefore: unchangedBefore, diff: diff))
                if let count = unchangedBefore {
                    flatRows.append(.gap(id: index, count: count))
                }
                for line in lines {
                    flatRows.append(.line(line))
                }
                wordChanges.merge(DiffWordChanges.ranges(in: diff)) { first, _ in first }
            }
            previous = recorded
        }
        self.hunks = hunks
        self.flatRows = flatRows
        hiddenLines = max(file.lineCount - shown, 0)
        numberDigits = String(widest).count
        self.wordChanges = wordChanges
    }

    package static func number(of line: DiffLine) -> Int? {
        line.kind == .removed ? line.oldNumber : line.newNumber
    }

    private static func code(of text: String) -> String {
        var code = "+- ".contains(text.first ?? "x") ? text.dropFirst() : text[...]
        if code.last == "\r" { code = code.dropLast() }
        return String(code)
    }
}

package extension ChatFileChange {
    var heldLineCount: Int {
        hunks.reduce(0) { $0 + $1.diffLineCount }
    }
}

package extension ChatFileChanges {
    var soleNote: String? {
        if isSkipped { return String(localized: "File diff skipped for this git command.") }
        guard files.isEmpty, isUnavailable || isShared else { return nil }
        guard isUnavailable else { return Self.sharedNote }
        switch moreFiles {
        case 0: return String(localized: "File diff unavailable for this command.")
        case 1: return String(localized: "File diff unavailable for this command; 1 file changed.")
        default: return String(localized: "File diff unavailable for this command; \(moreFiles) files changed.")
        }
    }

    var notes: [String] {
        guard soleNote == nil else { return [] }
        var notes: [String] = []
        if moreFiles > 0 {
            notes.append(Self.moreNote(moreFiles, afterFiles: !files.isEmpty, partUnavailable: isUnavailable))
        }
        if movesWorkingTree {
            notes.append(String(localized: "A git step in this command can move the working tree, so these may be its changes, not edits."))
        }
        if isShared { notes.append(Self.sharedNote) }
        return notes
    }

    static let sharedNote =
        String(localized: "Another command ran in this repository at the same time; a change made by either may show under either result.")

    private static func moreNote(_ count: Int, afterFiles: Bool, partUnavailable: Bool) -> String {
        switch (afterFiles, count == 1, partUnavailable) {
        case (true, true, false):
            String(localized: "… 1 more file changed")
        case (true, false, false):
            String(localized: "… \(count) more files changed")
        case (true, true, true):
            String(localized: "… 1 more file changed (part of the diff is unavailable)")
        case (true, false, true):
            String(localized: "… \(count) more files changed (part of the diff is unavailable)")
        case (false, true, false):
            String(localized: "1 file changed (binary, mode only or too large to show)")
        case (false, false, false):
            String(localized: "\(count) files changed (binary, mode only or too large to show)")
        case (false, true, true):
            String(localized: "1 file changed (binary, mode only or too large to show) (part of the diff is unavailable)")
        case (false, false, true):
            String(localized: "\(count) files changed (binary, mode only or too large to show) (part of the diff is unavailable)")
        }
    }
}

package extension ChatFileChange.Kind {
    var localizedLabel: String {
        switch self {
        case .updated: String(localized: "Updated", comment: "A file a command changed")
        case .created: String(localized: "Created", comment: "A file a command created")
        case .deleted: String(localized: "Deleted", comment: "A file a command deleted")
        case .written: String(localized: "Wrote", comment: "A file a command wrote whole")
        }
    }
}

package struct ChatFileDiffFooter: Equatable, Sendable {
    package enum Action: Equatable, Sendable {
        case viewAll
        case tryAgain
    }

    package var moreLines: String?
    package var status: String?
    package var action: Action?

    package static let empty = ChatFileDiffFooter()

    private init() {}

    package init(file: ChatFileChange, read: ChatToolActivity.OutputRead?, missingOutputText: String?) {
        let shown = file.keeping(ChatFileChanges.rowLimits)
        let hidden = max(file.lineCount - shown.heldLineCount, 0)
        if hidden > 0 { moreLines = Self.hiddenLinesNote(hidden) }
        let canShowAll = shown.heldLineCount < file.heldLineCount || shown.isLineCut && !file.isLineCut
        if canShowAll { action = .viewAll }
        guard !file.isComplete else { return }
        switch read {
        case nil:
            status = missingOutputText
        case .loading?:
            status = String(localized: "Loading output…")
        case .read?:
            break
        case .failed(let message)?:
            status = message
            if !canShowAll { action = .tryAgain }
        case .unavailable(let message)?:
            status = message
        }
    }

    package static func hiddenLinesNote(_ count: Int) -> String {
        count == 1 ? String(localized: "… 1 more line") : String(localized: "… \(count) more lines")
    }
}
