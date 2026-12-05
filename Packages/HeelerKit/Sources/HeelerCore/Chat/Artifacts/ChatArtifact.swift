import Foundation

package struct ChatArtifact: Identifiable, Equatable, Codable, Sendable {
    package enum Kind: String, Codable, Sendable, CaseIterable {
        case page
        case plan
        case image
        case document
        case media
        case file

        package var displayTitle: String {
            switch self {
            case .page: String(localized: "Pages")
            case .plan: String(localized: "Plans")
            case .image: String(localized: "Images")
            case .document: String(localized: "Docs")
            case .media: String(localized: "Media")
            case .file: String(localized: "Files")
            }
        }

        package var singularTitle: String {
            switch self {
            case .page: String(localized: "Page")
            case .plan: String(localized: "Plan")
            case .image: String(localized: "Image")
            case .document: String(localized: "Document")
            case .media: String(localized: "Media")
            case .file: String(localized: "File")
            }
        }

        package static func fromFileName(_ name: String) -> Kind {
            let lower = name.lowercased()
            let fileKind = HostFileKind(name: name)
            switch fileKind {
            case .image:
                return .image
            case .video, .audio:
                return .media
            case .html:
                return .document
            case .document:
                return .document
            case .markdown:
                if isPlanFileName(lower) {
                    return .plan
                }
                return .document
            case .other:
                if lower.hasSuffix(".svg") {
                    return .image
                }
                return .file
            }
        }

        private static func isPlanFileName(_ lowerName: String) -> Bool {
            let stem: String
            if let dot = lowerName.lastIndex(of: ".") {
                stem = String(lowerName[..<dot])
            } else {
                stem = lowerName
            }
            if stem == "plan" || stem == "implementation_plan" || stem == "spec" {
                return true
            }
            return stem.hasSuffix("_plan") || stem.hasSuffix("-plan") || stem.hasPrefix("plan_") || stem.hasPrefix("plan-")
        }
    }

    package enum Target: Equatable, Codable, Sendable {
        case hostFile(path: String, size: UInt64?, modifiedAt: Date?)
        case webURL(url: URL, sourcePath: String?)
        case transcriptEntry(entryID: ChatEntryID, markdown: String)
    }

    package enum Source: String, Codable, Sendable {
        case transcript
        case sessionDirectory
    }

    package let id: String
    package var title: String
    package var subtitle: String?
    package var kind: Kind
    package var target: Target
    package var source: Source
    package var sourceOffset: UInt64?
    package var updatedAt: Date?
    package var displayPath: String?
    package var needsFeedback: Bool

    package init(
        id: String,
        title: String,
        subtitle: String? = nil,
        kind: Kind,
        target: Target,
        source: Source,
        sourceOffset: UInt64? = nil,
        updatedAt: Date? = nil,
        displayPath: String? = nil,
        needsFeedback: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.target = target
        self.source = source
        self.sourceOffset = sourceOffset
        self.updatedAt = updatedAt
        self.displayPath = displayPath
        self.needsFeedback = needsFeedback
    }

    package static func hostFileID(for path: String) -> String {
        "file:\(path)"
    }

    package static func webURLID(for url: URL) -> String {
        "url:\(url.absoluteString)"
    }

    package static func transcriptEntryID(for entryID: ChatEntryID) -> String {
        "entry:\(entryID.rawValue)"
    }

    package static func cleanInlineMarkdown(_ text: String) -> String {
        let stripped = text
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
        return stripped
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    package static func markdownHeadingTitle(in markdown: String) -> String? {
        for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: true).prefix(12) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("#") else { continue }
            let heading = cleanInlineMarkdown(String(trimmed.drop { $0 == "#" }))
            if !heading.isEmpty {
                return String(heading.prefix(140))
            }
        }
        return nil
    }

    package static func planTitle(in markdown: String) -> String? {
        if let heading = markdownHeadingTitle(in: markdown) {
            return heading
        }
        for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: true).prefix(12) {
            var trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("```"), !trimmed.hasPrefix("---") else { continue }
            while let first = trimmed.first, first == "-" || first == "*" || first == ">" {
                trimmed = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
            }
            let cleaned = cleanInlineMarkdown(trimmed)
            if !cleaned.isEmpty {
                return String(cleaned.prefix(140))
            }
        }
        return nil
    }
}

package struct ChatArtifactSnapshot: Equatable, Sendable {
    package var items: [ChatArtifact]
    package var isIncomplete: Bool
    package var missingFrameCount: Int
    package var isScanningEarlier: Bool
    package var directoryFailure: HostFilesFailure?

    package init(
        items: [ChatArtifact] = [],
        isIncomplete: Bool = false,
        missingFrameCount: Int = 0,
        isScanningEarlier: Bool = false,
        directoryFailure: HostFilesFailure? = nil
    ) {
        self.items = items
        self.isIncomplete = isIncomplete
        self.missingFrameCount = missingFrameCount
        self.isScanningEarlier = isScanningEarlier
        self.directoryFailure = directoryFailure
    }

    package var isEmpty: Bool { items.isEmpty }
    package var count: Int { items.count }
    package var hasFeedbackRequest: Bool { items.contains(where: \.needsFeedback) }
}

package enum ChatArtifactMerger {
    package static func merge(
        transcript: [ChatArtifact],
        earlier: [ChatArtifact],
        directory: [ChatArtifact]
    ) -> [ChatArtifact] {
        var byID: [String: ChatArtifact] = [:]
        byID.reserveCapacity(earlier.count + transcript.count + directory.count)

        for item in earlier {
            insertOrCombine(item, into: &byID)
        }
        for item in transcript {
            insertOrCombine(item, into: &byID)
        }
        for item in directory {
            mergeDirectoryItem(item, into: &byID)
        }

        return byID.values.sorted(by: isOrderedBefore)
    }

    private static func insertOrCombine(_ incoming: ChatArtifact, into map: inout [String: ChatArtifact]) {
        guard let existing = map[incoming.id] else {
            map[incoming.id] = incoming
            return
        }
        let incomingIsNewer: Bool
        if let lhs = incoming.sourceOffset, let rhs = existing.sourceOffset, lhs != rhs {
            incomingIsNewer = lhs > rhs
        } else if let lhs = incoming.updatedAt, let rhs = existing.updatedAt, lhs != rhs {
            incomingIsNewer = lhs > rhs
        } else {
            incomingIsNewer = true
        }
        var winner = incomingIsNewer ? incoming : existing
        let fallback = incomingIsNewer ? existing : incoming
        if winner.title.isEmpty { winner.title = fallback.title }
        if winner.subtitle == nil { winner.subtitle = fallback.subtitle }
        if winner.updatedAt == nil { winner.updatedAt = fallback.updatedAt }
        if winner.displayPath == nil { winner.displayPath = fallback.displayPath }
        winner.needsFeedback = winner.needsFeedback || fallback.needsFeedback
        switch (winner.target, fallback.target) {
        case (.webURL(let url, nil), .webURL(_, let sourcePath?)):
            winner.target = .webURL(url: url, sourcePath: sourcePath)
        case (.hostFile(let path, let size, let modified), .hostFile(_, let fallbackSize, let fallbackModified)):
            winner.target = .hostFile(
                path: path,
                size: size ?? fallbackSize,
                modifiedAt: modified ?? fallbackModified)
        default:
            break
        }
        map[incoming.id] = winner
    }

    private static func mergeDirectoryItem(_ disk: ChatArtifact, into map: inout [String: ChatArtifact]) {
        guard let existing = map[disk.id] else {
            map[disk.id] = disk
            return
        }
        var combined = existing
        if case .hostFile(let path, let size, let modifiedAt) = disk.target {
            combined.target = .hostFile(path: path, size: size, modifiedAt: modifiedAt)
            if let modifiedAt {
                combined.updatedAt = max(combined.updatedAt ?? modifiedAt, modifiedAt)
            }
        }
        if combined.title.isEmpty || isGenericTitle(combined.title) {
            combined.title = disk.title
        }
        if let diskSubtitle = disk.subtitle, !diskSubtitle.isEmpty {
            combined.subtitle = diskSubtitle
        }
        if let displayPath = disk.displayPath {
            combined.displayPath = displayPath
        }
        if disk.kind == .plan && combined.kind == .document {
            combined.kind = .plan
        }
        combined.needsFeedback = disk.needsFeedback || combined.needsFeedback
        map[disk.id] = combined
    }

    private static func isGenericTitle(_ title: String) -> Bool {
        let lower = title.lowercased()
        return lower == "image generation" || lower == "plan"
    }

    private static func isOrderedBefore(_ lhs: ChatArtifact, _ rhs: ChatArtifact) -> Bool {
        switch (lhs.updatedAt, rhs.updatedAt) {
        case (let left?, let right?) where left != right:
            return left > right
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            break
        }
        switch (lhs.sourceOffset, rhs.sourceOffset) {
        case (let left?, let right?) where left != right:
            return left > right
        case (.some, .none):
            return true
        case (.none, .some):
            return false
        default:
            break
        }
        let compare = lhs.title.localizedStandardCompare(rhs.title)
        if compare != .orderedSame {
            return compare == .orderedAscending
        }
        return lhs.id < rhs.id
    }
}
