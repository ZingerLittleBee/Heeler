import Foundation

enum CommitID {
    static func isValid(_ text: String) -> Bool {
        (4...64).contains(text.utf8.count)
            && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    static func short(_ id: String) -> String { String(id.prefix(7)) }
}

struct CommitLogRequest: Sendable, Equatable {
    let topLevel: Data
    let head: String
    let skip: Int
    let count: Int
}

struct CommitLogPage: Sendable, Equatable {
    let commits: [CommitSummary]
    let hasMore: Bool
    let isShallow: Bool
    let remoteDefaultBranches: [String]
}

struct CommitSummary: Sendable, Equatable, Identifiable {
    let id: String
    let parents: [String]
    let committedAt: Date
    let author: String
    let subject: String
    let decorations: [String]
    let lineCounts: LineCounts?

    var shortID: String { CommitID.short(id) }
    var isMerge: Bool { parents.count > 1 }
}

struct CommitRefLabel: Sendable, Equatable, Hashable {
    enum Kind: Sendable, Equatable, Hashable {
        case branch
        case tag
    }

    let kind: Kind
    let name: String

    static func labels(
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
}

struct CommitDetailRequest: Sendable, Equatable {
    let topLevel: Data
    let commit: String
}

struct CommitDetail: Sendable, Equatable {
    let id: String
    let parents: [String]
    let author: String
    let committedAt: Date
    let subject: String
    let body: String
    let message: String
    let files: [ChangedFile]
    let totals: ChangesTotals
    let isFileListTruncated: Bool

    var shortID: String { CommitID.short(id) }
    var isMerge: Bool { parents.count > 1 }
    var listedFiles: ArraySlice<ChangedFile> { files.prefix(CheckoutChanges.displayLimit) }

    var listLimitNotice: String? {
        CheckoutChanges.limitNotice(
            shown: listedFiles.count, total: files.count,
            isLowerBound: isFileListTruncated, noun: .changedFiles)
    }

    var revisions: CommitRevisions {
        CommitRevisions(base: parents.first, commit: id)
    }
}

struct CommitRevisions: Sendable, Equatable, Hashable {
    let base: String?
    let commit: String
}

enum CommitMessage {
    static func split(_ raw: String) -> (subject: String, body: String) {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\t", with: "    ")
        let paragraphs = paragraphs(in: normalized)
        guard let first = paragraphs.first else { return ("", "") }
        let subject = first.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ")
        let body = paragraphs.dropFirst().map(unwrap).joined(separator: "\n\n")
        return (subject, body)
    }

    static func trimmed(_ raw: String) -> String {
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
