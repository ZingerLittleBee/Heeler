import SwiftUI

struct ResumeConversationView: View {
    static let title = String(localized: "Resume Conversation")

    @State private var store: ResumeConversationStore
    private let hosts: [Host]
    private let onOpen: (ConsoleAgent.ID) -> Void
    @Environment(\.dismiss) private var dismiss

    init(hosts: [Host], console: ConsoleStore, onOpen: @escaping (ConsoleAgent.ID) -> Void) {
        self.hosts = hosts
        self.onOpen = onOpen
        _store = State(initialValue: ResumeConversationStore(hosts: hosts, console: console))
    }

    var body: some View {
        @Bindable var store = self.store
        NavigationStack {
            List {
                Section {
                    StartHostPickers(
                        hosts: store.hostChoices,
                        selectedHost: $store.selectedHostConnection,
                        servers: store.serversForSelectedHost,
                        offersServerChoice: store.offersServerChoice,
                        selectedServerID: $store.selectedHostID)
                }
                if store.programsWithConversations.count > 1 {
                    Section {
                        ResumeProgramFilter(
                            programs: store.programsWithConversations, selection: $store.programFilter)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                }
                conversations
            }
            .searchable(text: $store.searchText, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle(Self.title)
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: ListedConversation.self) { listed in
                ResumeConversationPreview(store: store, listed: listed)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(store.isResuming)
                }
            }
        }
        .interactiveDismissDisabled(store.isResuming)
        .task(id: store.loadKey) { await store.load() }
        .task(id: store.selectedHostID) { await store.loadDetails() }
        .onChange(of: store.resumeState) {
            if case .started(let id) = store.resumeState {
                dismiss()
                onOpen(id)
            }
        }
        .onChange(of: hosts) { store.updateHosts(hosts) }
    }

    @ViewBuilder
    private var conversations: some View {
        switch store.availability {
        case .noHost:
            unavailable(
                "Choose a Host", systemImage: "server.rack",
                description: String(localized: "Pick the Host whose saved conversations you want to resume."))
        case .cannotStart(let message):
            unavailable("Can't Resume on This Host", systemImage: "exclamationmark.triangle", description: message)
        case .notConnected:
            unavailable(
                "Not Connected", systemImage: "bolt.horizontal.circle",
                description: String(localized: "Heeler lists a Host's saved conversations once it's connected."))
        case .unreadable:
            unavailable(
                "No Conversations to Resume", systemImage: "bubble.left.and.bubble.right",
                description: String(
                    localized: "Heeler can't read Claude Code, Codex or Antigravity CLI conversations on this Host."))
        case .reads(let programs):
            listed(programs: programs)
        }
    }

    @ViewBuilder
    private func listed(programs: [ResumableProgram]) -> some View {
        let groups = store.groups
        ForEach(groups) { group in
            Section {
                ForEach(group.conversations) { listed in
                    row(listed)
                }
            } header: {
                ResumeGroupHeader(group: group, store: store)
            }
        }
        if store.isLoading {
            Section {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
            .listRowBackground(Color.clear)
        } else if groups.isEmpty, store.failures.isEmpty {
            if store.hasConversations {
                Section {
                    ContentUnavailableView.search(text: store.searchText)
                }
                .listRowBackground(Color.clear)
            } else {
                let names = programs.map(\.displayName).formatted(.list(type: .or))
                unavailable(
                    "No Recent Conversations", systemImage: "bubble.left.and.bubble.right",
                    description: String(
                        localized: "This Host has no \(names) conversations from the last \(HostConversationReader.windowDays) days."))
            }
        }
        if !store.failures.isEmpty {
            Section {
                ForEach(store.failures) { failure in
                    Label {
                        Text("Couldn't read \(failure.program.displayName) conversations. \(failure.message)")
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                    }
                    .foregroundStyle(.errorInk)
                }
                Button("Try Again") { store.reload() }
            }
        }
        if !groups.isEmpty, !store.isLoading {
            Section {
            } footer: {
                Text(
                    "Shows up to \(HostConversationReader.limit) conversations per program from the last \(HostConversationReader.windowDays) days, newest first.")
            }
        }
    }

    @ViewBuilder
    private func row(_ listed: ListedConversation) -> some View {
        if let holder = store.holder(of: listed) {
            Button {
                dismiss()
                onOpen(holder.id)
            } label: {
                ResumeConversationRow(
                    title: store.title(of: listed), listed: listed, accountName: store.accountName(of: listed),
                    holderName: holder.agent.displayName)
            }
            .foregroundStyle(.primary)
        } else {
            NavigationLink(value: listed) {
                ResumeConversationRow(
                    title: store.title(of: listed), listed: listed, accountName: store.accountName(of: listed),
                    holderName: nil)
            }
        }
    }

    private func unavailable(_ title: LocalizedStringKey, systemImage: String, description: String) -> some View {
        Section {
            ContentUnavailableView(title, systemImage: systemImage, description: Text(description))
        }
        .listRowBackground(Color.clear)
    }
}

private struct ResumeGroupHeader: View {
    let group: ResumeConversationStore.ConversationGroup
    let store: ResumeConversationStore

    var body: some View {
        Group {
            switch group.kind {
            case .directory(let directory):
                Text(store.displayPath(directory))
                    .truncationMode(.head)
            case .antigravity:
                Text("Antigravity CLI")
            case .noDirectory:
                Text("Directory Unknown")
            }
        }
        .lineLimit(1)
        .textCase(nil)
    }
}

private struct ResumeConversationRow: View {
    let title: String
    let listed: ListedConversation
    let accountName: String?
    let holderName: String?

    var body: some View {
        HStack(spacing: 12) {
            AgentKindBadge(kind: listed.conversation.program.agentKind, size: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .lineLimit(2)
                if !detail.isEmpty {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let holderName {
                    Text("Open in Agent \(holderName)")
                        .font(.footnote)
                        .foregroundStyle(.tint)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        var parts: [String] = []
        if let modified = listed.conversation.modified {
            parts.append(modified.formatted(.relative(presentation: .named)))
        }
        if let accountName { parts.append(accountName) }
        return parts.joined(
            separator: String(
                localized: ", ",
                comment: "Separates the phrases of a list, as in “Ran 2 commands, Edited 2 files”."))
    }
}

private struct ResumeProgramFilter: View {
    let programs: [ResumableProgram]
    @Binding var selection: ResumableProgram?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(String(localized: "All"), program: nil)
                ForEach(programs, id: \.self) { program in
                    chip(program.displayName, program: program)
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func chip(_ title: String, program: ResumableProgram?) -> some View {
        let isSelected = selection == program
        return Button {
            selection = program
        } label: {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .frame(minHeight: 34)
                .background(
                    isSelected ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.fill.tertiary), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct ResumeConversationSheetPresenter: ViewModifier {
    @Binding var isPresented: Bool
    let hosts: HostStore
    let console: ConsoleStore
    let onOpen: (ConsoleAgent.ID) -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            ConsoleSheetContent(ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)) { presentation in
                ResumeConversationView(
                    hosts: hosts.consoleHosts.newAgentDestinations { console.capabilities(for: $0) },
                    console: console, onOpen: onOpen
                )
                .modifier(ConsoleSheetPresentationModifier(presentation: presentation))
            }
        }
    }
}
