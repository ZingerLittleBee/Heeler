import Foundation
import HeelerCore
import HeelerChatCore

package struct ChatSwitchList: Equatable, Sendable {
    package static let titleWindow = 64 << 10
    private static let titleLength = 120

    package let transcriptRoot: String?
    package let directories: [String]
    package let conversations: [ChatSessionCandidate]
    package let process: ChatSessionCandidates?

    package static func newestFirst(_ candidates: [ChatSessionCandidate]) -> [ChatSessionCandidate] {
        var merged: [String: ChatSessionCandidate] = [:]
        var order: [String] = []
        for candidate in candidates {
            guard var kept = merged[candidate.sessionID] else {
                merged[candidate.sessionID] = candidate
                order.append(candidate.sessionID)
                continue
            }
            kept.origins.formUnion(candidate.origins)
            kept.title = kept.title ?? candidate.title
            kept.modified = [kept.modified, candidate.modified].compactMap(\.self).max()
            merged[candidate.sessionID] = kept
        }
        return order.compactMap { merged[$0] }.sorted { lhs, rhs in
            let (left, right) = (lhs.modified ?? .distantPast, rhs.modified ?? .distantPast)
            return left != right ? left > right : lhs.sessionID < rhs.sessionID
        }
    }

    package static func transcriptRoot(ofTranscript path: String, program: ChatProgram) -> String? {
        let marker: (name: String, depth: Int, dropped: Int)
        switch program {
        case .claude: marker = ("projects", 3, 3)
        case .codex: marker = ("sessions", 5, 5)
        case .agy: marker = ("brain", 5, 5)
        case .pi, .omp: marker = ("sessions", 3, 2)
        case .grok: marker = ("sessions", 4, 4)
        case .droid: marker = ("sessions", 3, 1)
        case .devin:
            guard let leaf = path.split(separator: "/").last, leaf.hasPrefix("sessions.db#") else { return nil }
            let root = String(path.dropLast(leaf.count + 1))
            return RemoteFilePath.isAcceptable(root) && root.hasSuffix("/devin/cli") ? root : nil
        case .opencode, .amp: return nil
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count > marker.depth, parts[parts.count - marker.depth] == marker.name else { return nil }
        let root = parts.dropLast(marker.dropped).joined(separator: "/")
        return RemoteFilePath.isAcceptable(root) ? root : nil
    }

    package static func readTitle(
        _ reference: ConversationReference, cacheKey: ChatCacheKey, files: ChatHostFiles,
        adapter: ChatTranscriptAdapter, transcriptRoot: String?, directories: [String],
        context: ChatProjectionContext, now: @escaping @Sendable () -> Date
    ) async -> String? {
        var adapter = adapter
        adapter.limits.tailWindow = titleWindow
        adapter.limits.readChunk = titleWindow
        let engine = ChatConversationEngine(
            reference: reference, cacheKey: cacheKey, files: files, cache: VolatileChatTranscriptCache(),
            adapter: adapter, transcriptRoot: transcriptRoot, now: now)
        return title(of: await engine.open(directories: directories, context: context).transcript)
    }

    package static func title(of transcript: ChatTranscript) -> String? {
        if let title = transcript.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        for entry in transcript.entries.reversed() {
            guard case .user(let message) = entry.content, let line = firstLine(of: message.displayText) else {
                continue
            }
            return line
        }
        return transcript.lastPrompt.flatMap(firstLine)
    }

    private static func firstLine(of text: String) -> String? {
        text.split(whereSeparator: \.isNewline)
            .lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
            .map { String($0.prefix(titleLength)) }
    }

    package init(
        transcriptRoot: String?,
        directories: [String],
        conversations: [ChatSessionCandidate],
        process: ChatSessionCandidates?
    ) {
        self.transcriptRoot = transcriptRoot
        self.directories = directories
        self.conversations = conversations
        self.process = process
    }
}

package enum ChatSwitchListing: Equatable, Sendable {
    case notAsked
    case loading
    case listed(ChatSwitchList)
    case unavailable(String)
}

package struct ChatSwitchHold: Equatable, Sendable {
    package let left: ConversationReference.Resolution
    package let target: ConversationReference

    package init(
        left: ConversationReference.Resolution,
        target: ConversationReference
    ) {
        self.left = left
        self.target = target
    }
}

package struct ChatLeftConversation: Equatable, Sendable {
    package static let followChecks: [Duration] = [.seconds(1), .seconds(3), .seconds(6), .seconds(12)]
    package static let confirmWithin = followChecks.reduce(Duration.zero, +)

    package struct Side: Equatable, Sendable {
        package let sessionID: String?
        package let title: String?

        package init(
            sessionID: String?,
            title: String?
        ) {
            self.sessionID = sessionID
            self.title = title
        }
    }

    package let left: Side
    package let targetID: String
    package let targetTitle: String?
    package var isUnconfirmed = false

    package init(
        left: Side,
        targetID: String,
        targetTitle: String?,
        isUnconfirmed: Bool = false
    ) {
        self.left = left
        self.targetID = targetID
        self.targetTitle = targetTitle
        self.isUnconfirmed = isUnconfirmed
    }
}
