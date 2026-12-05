import Foundation

/// A request to read the Changes of the Checkout containing `directory`.
/// The Checkout is resolved on the Host by git itself, never from herdr's
/// repository metadata, so an Agent in a subdirectory or a linked Worktree
/// gets its own Checkout's Changes (#382).
package struct ChangesReadRequest: Sendable, Equatable {
    /// The Agent's current directory on the Host.
    package let directory: String

    package init(directory: String) {
        self.directory = directory
    }
}

/// One read of a Checkout's Changes, as the Transport returns it.
package struct CheckoutChangesRead: Sendable, Equatable {
    /// Owned by the Checkout: every directory inside it reads the same value.
    package let changes: CheckoutChanges
    /// Where the requested directory sits inside the Checkout (git's
    /// `--show-prefix`, raw bytes, empty at the top level). Directory-specific,
    /// so it stays outside `changes`.
    package let directoryPrefix: Data

    package init(changes: CheckoutChanges, directoryPrefix: Data) {
        self.changes = changes
        self.directoryPrefix = directoryPrefix
    }
}

/// A Checkout's uncommitted difference against its HEAD, display-ready.
/// Views render this and hold no git knowledge.
package struct CheckoutChanges: Sendable, Equatable {
    package let checkout: CheckoutLocation
    package let head: CheckoutHead
    /// Conflicted files first, then everything else by raw path bytes.
    package let files: [ChangedFile]
    package var totals = ChangesTotals()

    package var isClean: Bool { files.isEmpty && !isStatusTruncated }
    /// The Host's status output was capped, so files.count is a lower bound.
    package var isStatusTruncated = false
    /// Counts or latest-commit output exceeded its Host-side cap.
    package var isMetadataTruncated = false

    package init(
        checkout: CheckoutLocation,
        head: CheckoutHead,
        files: [ChangedFile],
        totals: ChangesTotals = ChangesTotals(),
        isStatusTruncated: Bool = false,
        isMetadataTruncated: Bool = false
    ) {
        self.checkout = checkout
        self.head = head
        self.files = files
        self.totals = totals
        self.isStatusTruncated = isStatusTruncated
        self.isMetadataTruncated = isMetadataTruncated
    }
}

/// Where the Changes list puts a file, as VS Code's Source Control groups
/// them: conflicts first, then staged, then the working tree's changes, a
/// partly staged file among them, then untracked files.
package enum ChangesFileGroup: CaseIterable, Sendable {
    case conflicts
    case staged
    case changes
    case untracked

    package init(_ file: ChangedFile) {
        switch (file.kind, file.staging) {
        case (.conflicted, _): self = .conflicts
        case (.untracked, _): self = .untracked
        case (_, .staged?): self = .staged
        default: self = .changes
        }
    }

    package var title: String {
        switch self {
        case .conflicts: String(localized: "Conflicts")
        case .staged: String(localized: "Staged")
        case .changes: String(localized: "Changes")
        case .untracked: String(localized: "Untracked")
        }
    }
}

/// One group of the Changes list and its files, in list order.
package struct ChangesFileSection: Sendable, Equatable, Identifiable {
    package let group: ChangesFileGroup
    package let files: [ChangedFile]

    package var id: ChangesFileGroup { group }

    package init(group: ChangesFileGroup, files: [ChangedFile]) {
        self.group = group
        self.files = files
    }
}

/// A git working tree as git resolved it on the Host.
package struct CheckoutLocation: Sendable, Equatable, Hashable {
    /// `--show-toplevel`: the working tree's real path, as raw bytes.
    package let topLevel: Data
    /// A linked Worktree rather than a repository's main checkout.
    package let isLinkedWorktree: Bool
    /// The top level with the Host's home directory shortened to `~`.
    package let displayPath: String

    /// The top level's last path component, as "storefront".
    package var name: String {
        let component = displayPath.split(separator: "/").last.map(String.init) ?? ""
        return component.isEmpty ? displayPath : component
    }

    package init(topLevel: Data, isLinkedWorktree: Bool, displayPath: String) {
        self.topLevel = topLevel
        self.isLinkedWorktree = isLinkedWorktree
        self.displayPath = displayPath
    }
}

/// What HEAD points at, and the latest commit's subject and time.
package struct CheckoutHead: Sendable, Equatable {
    package enum Branch: Codable, Sendable, Equatable {
        case named(String)
        case detached
    }

    package let branch: Branch
    /// The full object id HEAD points at; nil while HEAD is unborn.
    package let commit: String?
    /// Nil while HEAD is unborn, or when git could not read the commit.
    package let latestCommit: LatestCommit?
    package var upstream: CheckoutUpstream? = nil
    package var isUnborn = false

    package init(
        branch: Branch,
        commit: String?,
        latestCommit: LatestCommit?,
        upstream: CheckoutUpstream? = nil,
        isUnborn: Bool = false
    ) {
        self.branch = branch
        self.commit = commit
        self.latestCommit = latestCommit
        self.upstream = upstream
        self.isUnborn = isUnborn
    }

    /// "main", or "Detached at 1a2b3c4".
    package var branchTitle: String {
        switch branch {
        case .named(let name):
            name
        case .detached:
            if let commit {
                String(localized: "Detached at \(String(commit.prefix(7)))")
            } else {
                String(localized: "Detached at unknown commit")
            }
        }
    }
}

package struct LatestCommit: Sendable, Equatable {
    package let subject: String
    /// The committer timestamp.
    package let committedAt: Date

    /// A relative age computed on the device. A timestamp ahead of the
    /// device clock reads as "just now" rather than as a future time.
    package func age(relativeTo now: Date, locale: Locale = .current) -> String {
        guard committedAt < now.addingTimeInterval(-59) else { return String(localized: "just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        return formatter.localizedString(for: committedAt, relativeTo: now)
    }

    package init(subject: String, committedAt: Date) {
        self.subject = subject
        self.committedAt = committedAt
    }
}

/// One uncommitted file, keyed by the raw bytes of its status record.
package struct ChangedFile: Sendable, Equatable, Identifiable {
    package enum Kind: Sendable, Equatable {
        case modified
        case added
        case deleted
        /// A staged rename; an unstaged move reads as a deletion plus an
        /// untracked file, or plus an added file when the new path was
        /// marked with `git add -N`.
        case renamed
        case untracked
        case conflicted

        package var title: String {
            switch self {
            case .modified: String(localized: "Modified")
            case .added: String(localized: "Added")
            case .deleted: String(localized: "Deleted")
            case .renamed: String(localized: "Renamed")
            case .untracked: String(localized: "Untracked")
            case .conflicted: String(localized: "Conflicted")
            }
        }

        /// One monospaced letter for the row's badge: Tide's ? and ~ for
        /// untracked and conflicted files, as the Tide git item counts them,
        /// and git's letter for the kinds Tide does not mark.
        package var symbol: String {
            switch self {
            case .modified: "M"
            case .added: "A"
            case .deleted: "D"
            case .renamed: "R"
            case .untracked: "?"
            case .conflicted: "~"
            }
        }
    }

    /// Whether the change is in the index, the working tree, or both.
    /// Untracked and conflicted files have no staging.
    package enum Staging: Sendable, Equatable {
        case staged
        case unstaged
        case both

        package var title: String {
            switch self {
            case .staged: String(localized: "Staged")
            case .unstaged: String(localized: "Unstaged")
            case .both: String(localized: "Staged and unstaged")
            }
        }
    }

    /// The path relative to the Checkout's top level, as raw bytes.
    package let path: Data
    /// A staged rename's previous path, as raw bytes.
    package let originalPath: Data?
    package let kind: Kind
    package let staging: Staging?
    package var lineCounts: LineCounts? = nil

    package var id: Data { path }

    /// The path decoded for display: lossy UTF-8, with control characters
    /// shown as visible symbols so a newline or tab in a name stays on one
    /// row and remains identifiable.
    package var displayPath: String { ChangedFile.displayText(path) }
    package var displayOriginalPath: String? { originalPath.map(ChangedFile.displayText) }

    /// "Modified · Staged", "Renamed from old.txt · Staged", "Untracked".
    package var detail: String {
        var parts: [String] = []
        if let displayOriginalPath {
            parts.append(String(localized: "\(kind.title) from \(displayOriginalPath)"))
        } else {
            parts.append(kind.title)
        }
        if let staging { parts.append(staging.title) }
        return parts.joined(separator: " · ")
    }

    /// What VoiceOver reads for the row: its path and change kind.
    package var accessibilityLabel: String {
        var parts = [displayPath]
        if let displayOriginalPath {
            parts.append(String(localized: "\(kind.title.lowercased()) from \(displayOriginalPath)"))
        } else {
            parts.append(kind.title.lowercased())
        }
        if let staging { parts.append(staging.title.lowercased()) }
        return parts.joined(separator: ", ")
    }

    /// Kept separate from the path/kind label used by other Changes surfaces.
    package var rowAccessibilityLabel: String {
        guard kind != .untracked, let lineCounts else { return accessibilityLabel }
        return accessibilityLabel + ", " + lineCounts.accessibilityLabel
    }

    /// The last path component. A directory keeps its trailing slash.
    package var fileName: String { Self.split(displayPath).name }

    /// The path's directory, empty at the top level.
    package var directory: String { Self.split(displayPath).directory }

    /// Beside the row's name: where a rename came from, then the directory,
    /// as "From CartError.swift · Sources/Checkout", so a short row keeps
    /// the rename. The list's group carries staging and the change letter
    /// the kind. Nil for a file at the top level that was not renamed.
    package var rowDetail: String? {
        guard let displayOriginalPath else { return directory.isEmpty ? nil : directory }
        let original = Self.split(displayOriginalPath)
        if original.name == fileName, !original.directory.isEmpty, !directory.isEmpty {
            return String(localized: "\(original.directory) → \(directory)")
        }
        let source = original.directory == directory ? original.name : displayOriginalPath
        return ([String(localized: "From \(source)")] + (directory.isEmpty ? [] : [directory]))
            .joined(separator: " · ")
    }

    /// Staged with further unstaged changes on top; listed under Changes.
    package var isPartlyStaged: Bool { staging == .both }

    private static func split(_ path: String) -> (directory: String, name: String) {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard let slash = trimmed.lastIndex(of: "/") else { return ("", path) }
        let name = String(path[path.index(after: slash)...])
        return (String(trimmed[..<slash]), name)
    }

    package static func displayText(_ bytes: Data) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in String(decoding: bytes, as: UTF8.self).unicodeScalars {
            switch scalar.value {
            case 0x00...0x1F:
                // Control Pictures: U+2400 plus the C0 code point.
                scalars.append(Unicode.Scalar(0x2400 + scalar.value) ?? scalar)
            case 0x7F:
                scalars.append(Unicode.Scalar(0x2421) ?? scalar)
            default:
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    package init(path: Data, originalPath: Data?, kind: Kind, staging: Staging?, lineCounts: LineCounts? = nil) {
        self.path = path
        self.originalPath = originalPath
        self.kind = kind
        self.staging = staging
        self.lineCounts = lineCounts
    }
}

/// Git-level outcomes of a Changes read. Transport failures, including the
/// git deadline (`TransportError.gitTimedOut`), stay `TransportError`s.
package enum ChangesReadError: Error, Sendable, Equatable {
    /// The Transport cannot run git on a Host.
    case unavailable
    /// The directory is not inside a git working tree.
    case notAGitWorkingTree
    /// The output lacks a framed exit status or the final marker, so it
    /// cannot be trusted as complete, whatever the channel's status said.
    case incomplete
    /// Git failed; carries git's first framed error line.
    case gitFailed(String)
    case gitMissing
    case gitTooOld(String)
    case notOwnedByAccount
    case directoryMissing

    package var message: String {
        switch self {
        case .unavailable:
            String(localized: "This connection can't read Changes.")
        case .notAGitWorkingTree:
            String(localized: "This directory isn't inside a git working tree.")
        case .incomplete:
            String(localized: "The Host's reply ended early, so these Changes may be incomplete.")
        case .gitFailed(let line):
            line
        case .gitMissing:
            String(localized: "Git couldn't be run on this Host. Install git and make it available to the SSH account.")
        case .gitTooOld(let version):
            String(localized: "This Host has git \(version). Changes requires git 2.17 or later.")
        case .notOwnedByAccount:
            String(localized: "Git's ownership protection refused this Checkout because it belongs to another user account on the Host. Heeler doesn't bypass that protection.")
        case .directoryMissing:
            String(localized: "This directory no longer exists on the Host.")
        }
    }
}

package extension CheckoutChanges {
    /// What VoiceOver reads for the header, as one element: the Checkout,
    /// its linked Worktree marker, the branch or detached commit, and the
    /// latest commit with its age. It names the Checkout and never an
    /// Agent, so every Agent inside one Checkout hears the same summary.
    func accessibilitySummary(relativeTo now: Date, locale: Locale = .current) -> String {
        var sentences = [
            checkout.isLinkedWorktree
                ? String(localized: "Checkout \(checkout.displayPath), linked Worktree")
                : String(localized: "Checkout \(checkout.displayPath)")
        ]
        switch head.branch {
        case .named(let name):
            sentences.append(String(localized: "Branch \(name)"))
        case .detached:
            sentences.append(head.branchTitle)
        }
        if let latest = head.latestCommit {
            sentences.append(
                String(localized: "Latest commit: \(latest.subject), \(latest.age(relativeTo: now, locale: locale))"))
        }
        if head.isUnborn { sentences.append(String(localized: "No commits yet")) }
        if let upstream = head.upstream { sentences.append(upstream.accessibilitySummary) }
        sentences.append(totals.accessibilitySummary(statusTruncated: isStatusTruncated))
        return sentences.map(\.asSentence).joinedAsSentences()
    }
}

/// Tracked text counts against HEAD, or a binary change without line counts.
package enum LineCounts: Sendable, Equatable {
    case lines(added: Int, removed: Int)
    case binary

    /// Also used by the too-large diff state, without depending on a diff model.
    package var summary: String {
        switch self {
        case .lines(let added, let removed): String(localized: "+\(added.formatted()) −\(removed.formatted()) lines")
        case .binary: String(localized: "Binary")
        }
    }

    package var accessibilityLabel: String {
        guard case .lines(let added, let removed) = self else { return String(localized: "binary") }
        let addedText = added.formatted()
        let removedText = removed.formatted()
        return switch (added == 1, removed == 1) {
        case (true, true): String(localized: "\(addedText) line added, \(removedText) line removed")
        case (true, false): String(localized: "\(addedText) line added, \(removedText) lines removed")
        case (false, true): String(localized: "\(addedText) lines added, \(removedText) line removed")
        case (false, false): String(localized: "\(addedText) lines added, \(removedText) lines removed")
        }
    }
}

/// Computed before any display limit. Untracked directories count as one item.
package struct ChangesTotals: Sendable, Equatable {
    package var trackedFiles = 0
    package var untrackedItems = 0
    package var added = 0
    package var removed = 0
    package var linesAreComplete = true
    package var linesAreAvailable = true

    package init(
        trackedFiles: Int = 0,
        untrackedItems: Int = 0,
        added: Int = 0,
        removed: Int = 0,
        linesAreComplete: Bool = true,
        linesAreAvailable: Bool = true
    ) {
        self.trackedFiles = trackedFiles
        self.untrackedItems = untrackedItems
        self.added = added
        self.removed = removed
        self.linesAreComplete = linesAreComplete
        self.linesAreAvailable = linesAreAvailable
    }

    package var filesSummary: String {
        let count = trackedFiles.formatted()
        return trackedFiles == 1
            ? String(localized: "\(count) file changed")
            : String(localized: "\(count) files changed")
    }

    package var untrackedSummary: String {
        let count = untrackedItems.formatted()
        return untrackedItems == 1
            ? String(localized: "\(count) untracked item")
            : String(localized: "\(count) untracked items")
    }

    /// The line counts as VoiceOver reads them, as a lower bound when some
    /// tracked files had no counts.
    package var spokenLines: String {
        let counts = LineCounts.lines(added: added, removed: removed).accessibilityLabel
        return linesAreComplete ? counts : String(localized: "At least \(counts)")
    }

    package var accessibilitySummary: String { accessibilitySummary(statusTruncated: false) }

    /// `statusTruncated`: the Host capped its status output.
    package func accessibilitySummary(statusTruncated: Bool) -> String {
        let counts = LineCounts.lines(added: added, removed: removed).accessibilityLabel
        let lines = if !linesAreAvailable {
            String(localized: "Line counts unavailable")
        } else if linesAreComplete {
            String(localized: "\(counts) in tracked files")
        } else {
            String(localized: "At least \(counts) in tracked files")
        }
        let files = spokenFiles(statusTruncated: statusTruncated)
        let untracked = spokenUntracked(statusTruncated: statusTruncated)
        return String(localized: "\(files). \(lines). \(untracked)")
    }

    /// Git lists every tracked entry before the untracked ones, so a capped
    /// status loses untracked items first. Once one untracked item is
    /// listed, the tracked count is whole and the untracked count a lower
    /// bound; with none listed, the tracked count is the lower bound and the
    /// untracked items were never reached.
    package func spokenFiles(statusTruncated: Bool) -> String {
        guard statusTruncated, untrackedItems == 0 else { return filesSummary }
        let count = trackedFiles.formatted()
        return trackedFiles == 1
            ? String(localized: "more than \(count) file changed")
            : String(localized: "more than \(count) files changed")
    }

    package func spokenUntracked(statusTruncated: Bool) -> String {
        guard statusTruncated else { return untrackedSummary }
        guard untrackedItems > 0 else { return String(localized: "untracked items not counted") }
        let count = untrackedItems.formatted()
        return untrackedItems == 1
            ? String(localized: "more than \(count) untracked item")
            : String(localized: "more than \(count) untracked items")
    }
}

/// A named upstream with divergence, or one git can no longer resolve.
package struct CheckoutUpstream: Sendable, Equatable {
    package enum State: Sendable, Equatable {
        case tracking(ahead: Int, behind: Int)
        case deleted
        case unknown
    }

    package let name: String
    package var state: State = .deleted

    package var summary: String {
        switch state {
        case .tracking(let ahead, let behind):
            String(localized: "\(name): \(ahead.formatted()) ahead, \(behind.formatted()) behind")
        case .deleted: String(localized: "Upstream \(name) was deleted")
        case .unknown: String(localized: "Upstream \(name), comparison unavailable")
        }
    }

    package var accessibilitySummary: String {
        guard case .tracking(let ahead, let behind) = state else { return summary }
        let aheadText = ahead.formatted()
        let behindText = behind.formatted()
        return switch (ahead == 1, behind == 1) {
        case (true, true): String(localized: "\(aheadText) commit ahead and \(behindText) commit behind \(name)")
        case (true, false): String(localized: "\(aheadText) commit ahead and \(behindText) commits behind \(name)")
        case (false, true): String(localized: "\(aheadText) commits ahead and \(behindText) commit behind \(name)")
        case (false, false): String(localized: "\(aheadText) commits ahead and \(behindText) commits behind \(name)")
        }
    }

    package init(name: String, state: State = .deleted) {
        self.name = name
        self.state = state
    }
}
