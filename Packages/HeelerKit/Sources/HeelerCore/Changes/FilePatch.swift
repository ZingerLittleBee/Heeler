import Foundation

/// One lazy read, keyed by the Checkout and the status record's raw paths.
package struct FilePatchRequest: Sendable, Equatable {
    package enum Limit: Sendable, Equatable {
        case initial
        case extended

        package var byteCount: Int {
            switch self {
            case .initial: GitProbe.Cap.patch
            case .extended: GitProbe.Cap.patchExtended
            }
        }
    }

    package let topLevel: Data
    package let path: Data
    package let originalPath: Data?
    package let isUntracked: Bool
    package let limit: Limit
    package let revisions: CommitRevisions?

    package init(
        topLevel: Data, path: Data, originalPath: Data? = nil,
        isUntracked: Bool, limit: Limit = .initial, revisions: CommitRevisions? = nil
    ) {
        self.topLevel = topLevel
        self.path = path
        self.originalPath = originalPath
        self.isUntracked = isUntracked && revisions == nil
        self.limit = limit
        self.revisions = revisions
    }

    /// Status collapses untracked directories. They must be expanded before
    /// an individual file can be read against the empty file.
    package init?(
        file: ChangedFile, checkout: CheckoutLocation, limit: Limit = .initial,
        revisions: CommitRevisions? = nil
    ) {
        guard !(file.kind == .untracked && file.path.last == UInt8(ascii: "/")) else {
            return nil
        }
        self.init(
            topLevel: checkout.topLevel, path: file.path, originalPath: file.originalPath,
            isUntracked: file.kind == .untracked, limit: limit, revisions: revisions)
    }
}

/// A single request can contain two file sections when an edited rename no
/// longer meets git's similarity threshold. IDs are stable prefix ordinals
/// at each level, so extending the read preserves existing row identities.
package struct FilePatch: Sendable, Equatable {
    package let files: [DiffFile]
    package let isTruncated: Bool

    package init(files: [DiffFile], isTruncated: Bool) {
        self.files = files
        self.isTruncated = isTruncated
    }
}

package struct DiffFile: Sendable, Equatable, Identifiable {
    package enum Note: Sendable, Equatable {
        case binary
        case renamed(from: String, to: String)
        case modeChanged(from: String, to: String)
        case newEmpty
        case deletedEmpty

        package var text: String {
            switch self {
            case .binary: String(localized: "Binary file.")
            case .renamed(let old, let new): String(localized: "Renamed from \(old) to \(new).")
            case .modeChanged(let old, let new): String(localized: "File mode changed from \(old) to \(new).")
            case .newEmpty: String(localized: "New empty file.")
            case .deletedEmpty: String(localized: "Deleted empty file.")
            }
        }

        package var isRename: Bool {
            if case .renamed = self { true } else { false }
        }
    }

    package let id: Int
    package let oldPath: String?
    package let newPath: String?
    package let notes: [Note]
    package let isBinary: Bool
    package let hunks: [DiffHunk]

    package var summary: String? { Self.summary(notes) }

    package var summaryBesideRename: String? { Self.summary(notes.filter { !$0.isRename }) }

    private static func summary(_ notes: [Note]) -> String? {
        notes.isEmpty ? nil : notes.map(\.text).joinedAsSentences()
    }

    /// Unchanged lines between the previous hunk, or the file's start, and
    /// the hunk at `index`, from the hunk headers; nil when there are none.
    /// A zero-count side names the line before the change, not its first.
    package func unchangedLinesBefore(hunkAt index: Int) -> Int? {
        guard hunks.indices.contains(index) else { return nil }
        let hunk = hunks[index]
        let lastUnchanged = hunk.oldCount == 0 ? hunk.oldStart : hunk.oldStart - 1
        let previousEnd: Int
        if index == 0 {
            previousEnd = 0
        } else {
            let previous = hunks[index - 1]
            previousEnd = previous.oldCount == 0
                ? previous.oldStart : previous.oldStart + previous.oldCount - 1
        }
        let count = lastUnchanged - previousEnd
        return count > 0 ? count : nil
    }

    /// Counted from the lines this read holds.
    package var lineCounts: LineCounts {
        var added = 0
        var removed = 0
        for hunk in hunks {
            for line in hunk.lines {
                switch line.kind {
                case .added: added += 1
                case .removed: removed += 1
                case .context: break
                }
            }
        }
        return .lines(added: added, removed: removed)
    }

    package init(id: Int, oldPath: String?, newPath: String?, notes: [Note], isBinary: Bool, hunks: [DiffHunk]) {
        self.id = id
        self.oldPath = oldPath
        self.newPath = newPath
        self.notes = notes
        self.isBinary = isBinary
        self.hunks = hunks
    }
}

package struct DiffHunk: Sendable, Equatable, Identifiable {
    package let id: Int
    package let oldStart: Int
    package let oldCount: Int
    package let newStart: Int
    package let newCount: Int
    package let section: String
    package var lines: [DiffLine]

    package var range: String { "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@" }

    package var title: String { section.isEmpty ? range : range + " " + section }

    package init(id: Int, oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, section: String, lines: [DiffLine]) {
        self.id = id
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.section = section
        self.lines = lines
    }
}

package struct DiffLine: Sendable, Equatable, Identifiable {
    package enum Kind: Sendable, Equatable {
        case added
        case removed
        case context
    }

    package let id: Int
    package let kind: Kind
    package let oldNumber: Int?
    package let newNumber: Int?
    package let text: String
    package var missingNewline = false

    package init(
        id: Int,
        kind: Kind,
        oldNumber: Int?,
        newNumber: Int?,
        text: String,
        missingNewline: Bool = false
    ) {
        self.id = id
        self.kind = kind
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.text = text
        self.missingNewline = missingNewline
    }

    package var glyph: String {
        switch kind {
        case .added: "+"
        case .removed: "−"
        case .context: " "
        }
    }

    package var accessibilityLabel: String {
        let label = switch (kind, kind == .removed ? oldNumber : newNumber) {
        case (.added, let line?): String(localized: "Added, line \(line): \(text)")
        case (.added, nil): String(localized: "Added: \(text)")
        case (.removed, let line?): String(localized: "Removed, line \(line): \(text)")
        case (.removed, nil): String(localized: "Removed: \(text)")
        case (.context, let line?): String(localized: "Unchanged, line \(line): \(text)")
        case (.context, nil): String(localized: "Unchanged: \(text)")
        }
        return missingNewline ? String(localized: "\(label). No newline at end of file.") : label
    }
}
