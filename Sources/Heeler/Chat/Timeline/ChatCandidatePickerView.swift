import SwiftUI

/// Lists what a core Agent's conversation could be, when nothing on the Host says
/// (ADR 0034). The user reads a candidate's conversation before choosing it, which
/// is what sets this apart from a guess.
struct ChatCandidatePickerView: View {
    static let title = String(localized: "Choose a Conversation")

    nonisolated static func untitledConversation(_ sessionID: String) -> String {
        String(localized: "Conversation \(shortID(sessionID))")
    }

    private nonisolated static func shortID(_ sessionID: String) -> String {
        let characters = Array(sessionID)
        let isTimeOrdered = characters.count == 36 && characters[14] == "7"
        return String(isTimeOrdered ? sessionID.suffix(8) : sessionID.prefix(8))
    }

    /// Why a list is empty. Antigravity CLI's list never holds its directory's
    /// conversations, since agy files them by ID (ADR 0034), so it cannot say the
    /// directory has none.
    static func emptyListDescription(for program: ChatProgram) -> String {
        switch program {
        case .amp: AmpChatProblem.noThread.explanation
        case .devin: String(localized: "Open the terminal to select a local Devin session. Chat follows the session held by its foreground client.")
        case .agy:
            String(localized: "Antigravity CLI keeps conversations by ID, not by directory, so Chat can offer only one this Agent holds open or names on its command line, and this Agent does neither.")
        case .claude, .codex, .pi, .omp, .grok, .opencode, .droid:
            String(localized: "This Agent's directory has no recent conversations, and its process holds none open.")
        }
    }

    let chat: AgentChatStore
    let corePin: TerminalCorePin

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(Self.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
        }
        .task {
            await chat.listCandidates(keepingTo: corePin)
            // Chat found the conversation by itself before the list opened.
            if chat.candidates == .notAsked { dismiss() }
        }
        // Watched from the root: the write that says confirmed also empties the list,
        // which takes the preview off the screen.
        .onChange(of: chat.pickConfirmation) { _, state in
            if state == .confirmed { dismiss() }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch chat.candidates {
        case .notAsked, .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable(let message):
            ContentUnavailableView(
                "Nothing to Choose From", systemImage: "exclamationmark.bubble", description: Text(message))
        case .listed(let list) where list.candidates.isEmpty:
            ContentUnavailableView(
                "No Conversations Found", systemImage: "bubble.left.and.bubble.right",
                description: Text(Self.emptyListDescription(for: chat.program)))
        case .listed(let list):
            List {
                Section {
                    ForEach(list.candidates) { candidate in
                        NavigationLink {
                            ChatCandidatePreviewView(chat: chat, candidate: candidate, corePin: corePin) {
                                dismiss()
                            }
                        } label: {
                            CandidateRow(candidate: candidate)
                        }
                    }
                } footer: {
                    Text(
                        "Chat follows the conversation you choose until the program restarts, or until a message you send from Chat doesn't appear in it.")
                }
            }
        }
    }
}

private struct CandidateRow: View {
    let candidate: ChatSessionCandidate

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(candidate.displayTitle)
                .lineLimit(2)
            Text(candidate.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

extension ChatSessionCandidate {
    var displayTitle: String {
        if let title, !title.isEmpty { return title }
        return ChatCandidatePickerView.untitledConversation(sessionID)
    }

    fileprivate var detail: String {
        var parts: [String] = []
        if origins.contains(.heldOpen) {
            parts.append(String(localized: "Open in the program"))
        } else if origins.contains(.commandLine) {
            parts.append(String(localized: "Named on the program's command line"))
        } else if origins.contains(.programStatus) {
            parts.append(String(localized: "Named by the program's status"))
        } else {
            parts.append(String(localized: "In this directory"))
        }
        if let modified { parts.append(modified.formatted(.relative(presentation: .named))) }
        return parts.joined(separator: String(localized: ", ", comment: "Separates the phrases of a list, as in “Ran 2 commands, Edited 2 files”."))
    }
}

/// One candidate's conversation, and the only place it can be chosen.
private struct ChatCandidatePreviewView: View {
    let chat: AgentChatStore
    let candidate: ChatSessionCandidate
    let corePin: TerminalCorePin
    let onDone: () -> Void

    @State private var preview: ChatCandidatePreview?

    var body: some View {
        Group {
            switch preview {
            case nil:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unreadable(let message):
                ContentUnavailableView(
                    "Can't Show This Conversation", systemImage: "exclamationmark.bubble",
                    description: Text(message))
            case .conversation(_, let entries):
                ChatPreviewTimeline(entries: entries)
                    .safeAreaInset(edge: .bottom) { confirmation }
            }
        }
        .navigationTitle(previewTitle)
        .navigationBarTitleDisplayMode(.inline)
        .task { preview = await chat.previewCandidate(candidate) }
    }

    private var previewTitle: String {
        if case .conversation(let title?, _) = preview, !title.isEmpty { return title }
        return ChatCandidatePickerView.untitledConversation(candidate.sessionID)
    }

    @ViewBuilder
    private var confirmation: some View {
        VStack(spacing: 8) {
            switch chat.pickConfirmation {
            case .failed(let message):
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                useButton
            case .outcomeUnknown:
                Text(
                    "Heeler sent your choice and got no answer, so it may or may not be saved. Chat shows this conversation if it was. To choose again, reopen this list.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Done", action: onDone)
                    .buttonStyle(.bordered)
            case .saving:
                ProgressView()
            case .none, .confirmed:
                useButton
            }
        }
        .frame(maxWidth: .infinity)
        .padding()
        .background(.bar)
    }

    private var useButton: some View {
        Button {
            Task { await chat.confirmCandidate(candidate, keepingTo: corePin) }
        } label: {
            Text("Use This Conversation")
        }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("chat.useConversation")
    }
}

struct ChatPreviewTimeline: View {
    private struct CachedBlocks: Equatable {
        let text: String
        let blocks: [ChatMarkdownBlock]
    }

    private struct PendingEntry: Sendable {
        let id: ChatEntryID
        let text: String
    }

    private struct ParsedEntry: Sendable {
        let id: ChatEntryID
        let text: String
        let blocks: [ChatMarkdownBlock]
    }

    let entries: [ChatEntry]

    @State private var parsedBlocks: [ChatEntryID: CachedBlocks] = [:]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(entries) { entry in
                    PreviewRow(entry: entry, cachedBlocks: cachedBlocks(for: entry))
                }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
        .task(id: entries) {
            await parseAssistantBlocks()
        }
    }

    private func cachedBlocks(for entry: ChatEntry) -> [ChatMarkdownBlock]? {
        guard case .assistant(let message) = entry.content,
            let cached = parsedBlocks[entry.id],
            cached.text == message.text
        else { return nil }
        return cached.blocks
    }

    private func parseAssistantBlocks() async {
        let validIDs = Set(entries.map(\.id))
        parsedBlocks = parsedBlocks.filter { validIDs.contains($0.key) }
        var pending: [PendingEntry] = []
        for entry in entries.reversed() {
            guard case .assistant(let message) = entry.content else { continue }
            if parsedBlocks[entry.id]?.text == message.text { continue }
            pending.append(PendingEntry(id: entry.id, text: message.text))
        }
        guard !pending.isEmpty else { return }
        let initialBatch = Array(pending.prefix(8))
        let remaining = Array(pending.dropFirst(8))
        let first = await Self.parseChunk(initialBatch)
        guard !Task.isCancelled else { return }
        for item in first {
            parsedBlocks[item.id] = CachedBlocks(text: item.text, blocks: item.blocks)
        }
        guard !remaining.isEmpty else { return }
        let rest = await Self.parseChunk(remaining)
        guard !Task.isCancelled else { return }
        for item in rest {
            parsedBlocks[item.id] = CachedBlocks(text: item.text, blocks: item.blocks)
        }
    }

    private static func parseChunk(_ items: [PendingEntry]) async -> [ParsedEntry] {
        let task = Task.detached(priority: .userInitiated) {
            var built: [ParsedEntry] = []
            built.reserveCapacity(items.count)
            for item in items {
                if Task.isCancelled { break }
                built.append(
                    ParsedEntry(
                        id: item.id,
                        text: item.text,
                        blocks: ChatMarkdown.blocks(from: item.text)))
            }
            return built
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

private struct PreviewRow: View {
    let entry: ChatEntry
    let cachedBlocks: [ChatMarkdownBlock]?

    var body: some View {
        switch entry.content {
        case .user(let message):
            Text(message.displayText)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.fill.secondary, in: .rect(cornerRadius: 12, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant(let message):
            if let cachedBlocks {
                ChatMarkdownView(blocks: cachedBlocks)
            } else {
                Text(verbatim: message.text)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        default:
            EmptyView()
        }
    }
}
