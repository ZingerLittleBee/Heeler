import Foundation

/// One lazy read, keyed by the Checkout and the status record's raw paths.
struct FilePatchRequest: Sendable, Equatable {
    enum Limit: Sendable, Equatable {
        case initial
        case extended

        var byteCount: Int {
            switch self {
            case .initial: GitProbe.Cap.patch
            case .extended: GitProbe.Cap.patchExtended
            }
        }
    }

    let topLevel: Data
    let path: Data
    let originalPath: Data?
    let isUntracked: Bool
    let limit: Limit
    let revisions: CommitRevisions?

    init(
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
    init?(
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
struct FilePatch: Sendable, Equatable {
    let files: [DiffFile]
    let isTruncated: Bool
}

struct DiffFile: Sendable, Equatable, Identifiable {
    enum Note: Sendable, Equatable {
        case binary
        case renamed(from: String, to: String)
        case modeChanged(from: String, to: String)
        case newEmpty
        case deletedEmpty

        var text: String {
            switch self {
            case .binary: String(localized: "Binary file.")
            case .renamed(let old, let new): String(localized: "Renamed from \(old) to \(new).")
            case .modeChanged(let old, let new): String(localized: "File mode changed from \(old) to \(new).")
            case .newEmpty: String(localized: "New empty file.")
            case .deletedEmpty: String(localized: "Deleted empty file.")
            }
        }

        var isRename: Bool {
            if case .renamed = self { true } else { false }
        }
    }

    let id: Int
    let oldPath: String?
    let newPath: String?
    let notes: [Note]
    let isBinary: Bool
    let hunks: [DiffHunk]

    var summary: String? { Self.summary(notes) }

    var summaryBesideRename: String? { Self.summary(notes.filter { !$0.isRename }) }

    private static func summary(_ notes: [Note]) -> String? {
        notes.isEmpty ? nil : notes.map(\.text).joined(separator: " ")
    }

    /// Unchanged lines between the previous hunk, or the file's start, and
    /// the hunk at `index`, from the hunk headers; nil when there are none.
    /// A zero-count side names the line before the change, not its first.
    func unchangedLinesBefore(hunkAt index: Int) -> Int? {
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
    var lineCounts: LineCounts {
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
}

struct DiffHunk: Sendable, Equatable, Identifiable {
    let id: Int
    let oldStart: Int
    let oldCount: Int
    let newStart: Int
    let newCount: Int
    let section: String
    var lines: [DiffLine]

    var range: String { "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@" }

    var title: String { section.isEmpty ? range : range + " " + section }
}

struct DiffLine: Sendable, Equatable, Identifiable {
    enum Kind: Sendable, Equatable {
        case added
        case removed
        case context
    }

    let id: Int
    let kind: Kind
    let oldNumber: Int?
    let newNumber: Int?
    let text: String
    var missingNewline = false

    var glyph: String {
        switch kind {
        case .added: "+"
        case .removed: "−"
        case .context: " "
        }
    }

    var accessibilityLabel: String {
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
