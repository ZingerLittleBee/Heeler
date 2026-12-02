import SwiftUI

struct ChatSwitchRequest: Identifiable, Equatable {
    let id = UUID()
    let query: String
}

struct ChatSwitchHolder: Equatable {
    let id: ConsoleAgent.ID
    let name: String
}

struct ChatSwitchChoice: Sendable {
    let candidate: ChatSessionCandidate
    let list: ChatSwitchList
    let title: String?
    let leftTitle: String?
}

struct ChatConversationSwitchSheet: View {
    static let title = String(localized: "Switch Conversation")

    let chat: AgentChatStore
    let program: ResumableProgram
    let corePin: TerminalCorePin
    let blockReason: @MainActor () -> String?
    let holder: @MainActor (ChatSessionCandidate) -> ChatSwitchHolder?
    let openAgent: @MainActor (ConsoleAgent.ID) -> Void
    let perform: @MainActor (ChatSwitchChoice) async -> ChatSwitchOutcome

    @State private var query: String
    @State private var titles: [String: String] = [:]
    @Environment(\.dismiss) private var dismiss

    init(
        chat: AgentChatStore, program: ResumableProgram, corePin: TerminalCorePin, query: String,
        blockReason: @escaping @MainActor () -> String?,
        holder: @escaping @MainActor (ChatSessionCandidate) -> ChatSwitchHolder?,
        openAgent: @escaping @MainActor (ConsoleAgent.ID) -> Void,
        perform: @escaping @MainActor (ChatSwitchChoice) async -> ChatSwitchOutcome
    ) {
        self.chat = chat
        self.program = program
        self.corePin = corePin
        self.blockReason = blockReason
        self.holder = holder
        self.openAgent = openAgent
        self.perform = perform
        _query = State(initialValue: query)
    }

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
        .task { await chat.listSwitchCandidates(keepingTo: corePin) }
        .onDisappear { chat.forgetSwitchListing() }
    }

    @ViewBuilder
    private var content: some View {
        switch chat.switchListing {
        case .notAsked, .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable(let message):
            ContentUnavailableView(
                "Can't List Conversations", systemImage: "exclamationmark.bubble", description: Text(message))
        case .listed(let list):
            listed(list)
        }
    }

    private func listed(_ list: ChatSwitchList) -> some View {
        let rows = filtered(list.conversations)
        return List {
            Section {
                ForEach(rows) { candidate in
                    row(candidate, in: list)
                        .task(id: candidate.id) { await loadTitle(of: candidate, in: list) }
                }
            } footer: {
                if !rows.isEmpty {
                    Text(
                        "\(program.displayName) switches in this terminal. The conversation you leave stays saved, so you can switch back to it.")
                }
            }
        }
        .overlay {
            if list.conversations.isEmpty {
                ContentUnavailableView(
                    "No Conversations Found", systemImage: "bubble.left.and.bubble.right",
                    description: Text(emptyDescription))
            } else if rows.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: Text("Search Conversations"))
    }

    private var emptyDescription: String {
        program == .agy
            ? String(localized: "Antigravity CLI has no recent conversations on this Host.")
            : String(localized: "This Agent's directory has no recent conversations.")
    }

    @ViewBuilder
    private func row(_ candidate: ChatSessionCandidate, in list: ChatSwitchList) -> some View {
        let title = displayTitle(of: candidate)
        if isCurrent(candidate) {
            ChatSwitchRow(title: title, detail: modified(candidate), badge: String(localized: "Current"))
                .accessibilityAddTraits(.isSelected)
                .accessibilityHint("This is the conversation the Agent is in")
        } else if let holder = holder(candidate) {
            Button {
                dismiss()
                openAgent(holder.id)
            } label: {
                ChatSwitchRow(
                    title: title, detail: String(localized: "Open in \(holder.name)"),
                    badge: String(localized: "Go to Agent"))
            }
            .accessibilityHint("Opens the Agent that already has this conversation open")
        } else {
            NavigationLink {
                ChatSwitchPreviewView(
                    chat: chat, candidate: candidate, list: list, title: title, blockReason: blockReason,
                    leftTitle: currentTitle(in: list), perform: perform
                ) {
                    dismiss()
                }
            } label: {
                ChatSwitchRow(title: title, detail: modified(candidate), badge: nil)
            }
        }
    }

    private func isCurrent(_ candidate: ChatSessionCandidate) -> Bool {
        guard let current = chat.currentConversationID else { return false }
        return current.caseInsensitiveCompare(candidate.sessionID) == .orderedSame
    }

    private func currentTitle(in list: ChatSwitchList) -> String? {
        if let current = list.conversations.first(where: isCurrent), let title = titles[current.id], !title.isEmpty {
            return title
        }
        return ChatSwitchList.title(of: chat.conversation.transcript)
    }

    private func displayTitle(of candidate: ChatSessionCandidate) -> String {
        if let title = titles[candidate.id], !title.isEmpty { return title }
        return candidate.displayTitle
    }

    private func modified(_ candidate: ChatSessionCandidate) -> String? {
        candidate.modified?.formatted(.relative(presentation: .named))
    }

    private func filtered(_ conversations: [ChatSessionCandidate]) -> [ChatSessionCandidate] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return conversations }
        return conversations.filter { candidate in
            displayTitle(of: candidate).localizedCaseInsensitiveContains(needle)
                || candidate.sessionID.localizedCaseInsensitiveContains(needle)
        }
    }

    private func loadTitle(of candidate: ChatSessionCandidate, in list: ChatSwitchList) async {
        guard titles[candidate.id] == nil else { return }
        let title = await chat.switchTitle(of: candidate, in: list) ?? ""
        guard !Task.isCancelled else { return }
        titles[candidate.id] = title
    }
}

private struct ChatSwitchRow: View {
    let title: String
    let detail: String?
    let badge: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .lineLimit(2)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if let badge {
                Text(badge)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.fill.secondary, in: .capsule)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ChatSwitchPreviewView: View {
    private enum Phase: Equatable {
        case ready
        case switching
        case refused(String)
        case unanswered(String)
    }

    let chat: AgentChatStore
    let candidate: ChatSessionCandidate
    let list: ChatSwitchList
    let title: String
    let blockReason: @MainActor () -> String?
    let leftTitle: String?
    let perform: @MainActor (ChatSwitchChoice) async -> ChatSwitchOutcome
    let onDone: () -> Void

    @State private var preview: ChatCandidatePreview?
    @State private var phase = Phase.ready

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
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(entries) { entry in
                            ChatCandidatePreviewRow(entry: entry)
                        }
                    }
                    .padding()
                }
                .defaultScrollAnchor(.bottom)
            }
        }
        .safeAreaInset(edge: .bottom) { confirmation }
        .navigationTitle(shownTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(phase == .switching)
        .interactiveDismissDisabled(phase == .switching)
        .task { preview = await chat.previewSwitchCandidate(candidate, in: list) }
    }

    private var shownTitle: String {
        if case .conversation(let recorded?, _) = preview, !recorded.isEmpty { return recorded }
        return title
    }

    @ViewBuilder
    private var confirmation: some View {
        VStack(spacing: 8) {
            switch phase {
            case .switching:
                ProgressView("Switching…")
            case .unanswered(let message):
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button("Done", action: onDone)
                    .buttonStyle(.bordered)
            case .refused(let message):
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                switchButton
            case .ready:
                if let reason = blockReason() {
                    Text(reason)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                switchButton
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding()
        .background(.bar)
    }

    private var switchButton: some View {
        Button {
            Task { await performSwitch() }
        } label: {
            Text("Switch to This Conversation")
        }
        .buttonStyle(.borderedProminent)
        .disabled(blockReason() != nil)
        .accessibilityIdentifier("chat.switchConversation")
    }

    private func performSwitch() async {
        guard phase != .switching else { return }
        phase = .switching
        let choice = ChatSwitchChoice(candidate: candidate, list: list, title: shownTitle, leftTitle: leftTitle)
        switch await perform(choice) {
        case .switched:
            onDone()
        case .refused(let message):
            phase = .refused(message)
        case .unanswered(let message):
            phase = .unanswered(message)
        }
    }
}
