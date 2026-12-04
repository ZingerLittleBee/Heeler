import Foundation

package enum CommitID {
    package static func isValid(_ text: String) -> Bool {
        (4...64).contains(text.utf8.count)
            && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    package static func short(_ id: String) -> String { String(id.prefix(7)) }
}

package struct CommitLogRequest: Sendable, Equatable {
    package let topLevel: Data
    package let head: String
    package let skip: Int
    package let count: Int

    package init(topLevel: Data, head: String, skip: Int, count: Int) {
        self.topLevel = topLevel
        self.head = head
        self.skip = skip
        self.count = count
    }
}

package struct CommitLogPage: Sendable, Equatable {
    package let commits: [CommitSummary]
    package let hasMore: Bool
    package let isShallow: Bool
    package let remoteDefaultBranches: [String]

    package init(commits: [CommitSummary], hasMore: Bool, isShallow: Bool, remoteDefaultBranches: [String]) {
        self.commits = commits
        self.hasMore = hasMore
        self.isShallow = isShallow
        self.remoteDefaultBranches = remoteDefaultBranches
    }
}

package struct CommitSummary: Sendable, Equatable, Identifiable {
    package let id: String
    package let parents: [String]
    package let committedAt: Date
    package let author: String
    package let subject: String
    package let decorations: [String]
    package let lineCounts: LineCounts?

    package var shortID: String { CommitID.short(id) }
    package var isMerge: Bool { parents.count > 1 }

    package init(id: String, parents: [String], committedAt: Date, author: String, subject: String, decorations: [String], lineCounts: LineCounts?) {
        self.id = id
        self.parents = parents
        self.committedAt = committedAt
        self.author = author
        self.subject = subject
        self.decorations = decorations
        self.lineCounts = lineCounts
    }
}

package struct CommitRefLabel: Sendable, Equatable, Hashable {
    package enum Kind: Sendable, Equatable, Hashable {
        case branch
        case tag
    }

    package let kind: Kind
    package let name: String

    package static func labels(
        decorations: [String], upstream: String?, defaultBranch: String?
    ) -> [CommitRefLabel] {
        var branches: [CommitRefLabel] = []
        var tags: [CommitRefLabel] = []
        for decoration in decorations {
            if decoration.hasPrefix("tag: ") {
                tags.append(CommitRefLabel(kind: .tag, name: String(decoration.dropFirst("tag: ".count))))
                continue
            }
            let name = decoration.hasPrefix("HEAD -> ") ? String(decoration.dropFirst("HEAD -> ".count)) : decoration
            guard name == upstream || name == defaultBranch else { continue }
            let label = CommitRefLabel(kind: .branch, name: name)
            if !branches.contains(label) {
                if name == upstream { branches.insert(label, at: 0) } else { branches.append(label) }
            }
        }
        return branches + tags
    }

    package init(kind: Kind, name: String) {
        self.kind = kind
        self.name = name
    }
}

package struct CommitDetailRequest: Sendable, Equatable {
    package let topLevel: Data
    package let commit: String

    package init(topLevel: Data, commit: String) {
        self.topLevel = topLevel
        self.commit = commit
    }
}

package struct CommitDetail: Sendable, Equatable {
    package let id: String
    package let parents: [String]
    package let author: String
    package let committedAt: Date
    package let subject: String
    package let body: String
    package let message: String
    package let files: [ChangedFile]
    package let totals: ChangesTotals
    package let isFileListTruncated: Bool

    package var shortID: String { CommitID.short(id) }
    package var isMerge: Bool { parents.count > 1 }
    package var listedFiles: ArraySlice<ChangedFile> { files.prefix(CheckoutChanges.displayLimit) }

    package var listLimitNotice: String? {
        CheckoutChanges.limitNotice(
            shown: listedFiles.count, total: files.count,
            isLowerBound: isFileListTruncated, noun: .changedFiles)
    }

    package var revisions: CommitRevisions {
        CommitRevisions(base: parents.first, commit: id)
    }

    package init(id: String, parents: [String], author: String, committedAt: Date, subject: String, body: String, message: String, files: [ChangedFile], totals: ChangesTotals, isFileListTruncated: Bool) {
        self.id = id
        self.parents = parents
        self.author = author
        self.committedAt = committedAt
        self.subject = subject
        self.body = body
        self.message = message
        self.files = files
        self.totals = totals
        self.isFileListTruncated = isFileListTruncated
    }
}

package struct CommitRevisions: Sendable, Equatable, Hashable {
    package let base: String?
    package let commit: String

    package init(base: String?, commit: String) {
        self.base = base
        self.commit = commit
    }
}

package enum CommitMessage {
    package static func split(_ raw: String) -> (subject: String, body: String) {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
        let paragraphs = paragraphs(in: normalized)
        guard let first = paragraphs.first else { return ("", "") }
        let subject = first.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        let body = paragraphs.dropFirst().map(unwrap).joined(separator: "\n\n")
        return (subject, body)
    }

    package static func trimmed(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func paragraphs(in text: String) -> [[String]] {
        var paragraphs: [[String]] = []
        var current: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(line)
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                if !current.isEmpty { paragraphs.append(current) }
                current = []
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty { paragraphs.append(current) }
        return paragraphs
    }

    private static func unwrap(_ lines: [String]) -> String {
        if lines.allSatisfy(isTrailer) || lines.contains(where: isFence) {
            return lines.joined(separator: "\n")
        }
        var result = ""
        var previousKeepsBreak = false
        for (index, line) in lines.enumerated() {
            let keepsBreak = isIndented(line) || isListItem(line) || line.hasPrefix("#")
            if index == 0 {
                result = keepsBreak ? line : line.trimmingCharacters(in: .whitespaces)
            } else if keepsBreak || (previousKeepsBreak && isIndented(line)) {
                result += "\n" + line
            } else if previousKeepsBreak && isIndented(lines[index - 1]) {
                result += "\n" + line.trimmingCharacters(in: .whitespaces)
            } else {
                result += " " + line.trimmingCharacters(in: .whitespaces)
            }
            previousKeepsBreak = keepsBreak
        }
        return result
    }

    private static func isIndented(_ line: String) -> Bool {
        line.hasPrefix("    ") || line.hasPrefix("\t")
    }

    private static func isListItem(_ line: String) -> Bool {
        let trimmed = line.drop { $0 == " " }
        for marker in ["- ", "* ", "+ ", "• "] where trimmed.hasPrefix(marker) { return true }
        let digits = trimmed.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 3 else { return false }
        let rest = trimmed.dropFirst(digits.count)
        return rest.hasPrefix(". ") || rest.hasPrefix(") ")
    }

    private static func isTrailer(_ line: String) -> Bool {
        line.range(of: #"^[A-Za-z][A-Za-z0-9-]*: \S"#, options: .regularExpression) != nil
    }

    private static func isFence(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).hasPrefix("```")
    }
}
