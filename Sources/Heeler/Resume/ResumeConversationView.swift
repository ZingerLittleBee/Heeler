import SwiftUI
import HeelerCore
import HeelerDomain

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
                conversations
            }
            .modifier(
                ResumeProgramFilterBar(programs: store.programsWithConversations, selection: $store.programFilter)
            )
            .searchable(
                text: $store.searchText, placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("Search Conversations"))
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
                ToolbarItem(placement: .principal) {
                    ResumeHostTitle(store: store)
                }
            }
        }
        .interactiveDismissDisabled(store.isResuming)
        .task(id: store.loadKey) { await store.load() }
        .task(id: store.detailsKey) { await store.loadDetails() }
        .task(id: store.selectedHostConnection) { await store.recheckUnavailableServers() }
        .task(id: store.platformKey) { await store.checkPlatform() }
        .task(id: store.untitledSearchKey) { await store.readUntitledTitles() }
        .task(id: store.bookmarkCheckKey) { await store.checkBookmarkedTranscripts() }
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
                description: String(localized: "Choose the Host whose saved conversations you want to resume from the menu at the top."))
        case .serverUnavailable(let notice):
            ResumeServerUnavailable(notice: notice) {
                Task { await store.recheckUnavailableServers() }
            }
        case .notConnected:
            unavailable(
                "Not Connected", systemImage: "bolt.horizontal.circle",
                description: String(localized: "Heeler lists a Host's saved conversations once it's connected."))
        case .checking:
            Section {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
            .listRowBackground(Color.clear)
        case .unreadable:
            unavailable(
                "No Conversations to Resume", systemImage: "bubble.left.and.bubble.right",
                description: String(
                    localized: "Heeler can't read the conversations of any program it resumes on this Host."))
        case .reads(let programs):
            listed(programs: programs)
        }
    }

    @ViewBuilder
    private func listed(programs: [ResumableProgram]) -> some View {
        let groups = store.groups
        let groupsWithMore = store.groupsWithMore(among: groups.map(\.kind))
        bookmarked
        ForEach(groups) { group in
            Section {
                ForEach(group.conversations) { listed in
                    row(listed)
                        .task(id: listed) { await store.readTitle(of: listed) }
                }
                if store.loadingGroup == group.kind || groupsWithMore.contains(group.kind) {
                    ResumeGroupShowMoreRow(
                        isLoading: store.loadingGroup == group.kind,
                        isDisabled: store.isLoadingMore
                    ) {
                        store.loadMore(for: group.kind)
                    }
                }
            } header: {
                ResumeGroupHeader(group: group, store: store)
            }
        }
        if store.isLoading || (groups.isEmpty && store.isReadingTitles) {
            Section {
                HStack {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }
            .listRowBackground(Color.clear)
        } else if groups.isEmpty, store.bookmarkedRows.isEmpty, store.failures.isEmpty {
            if store.hasConversations || (store.isSearching && store.hasBookmarks) {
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
                Button("Try Again") { store.retryFailures() }
            }
        }
        if !groups.isEmpty, !store.isLoading, !store.isSearching,
            store.isLoadingMoreFolders || (store.canLoadMoreFolders && !store.hasLoadMoreFailure)
        {
            ResumeEarlierFoldersSection(
                isLoading: store.isLoadingMoreFolders,
                isDisabled: store.isLoadingMore
            ) {
                store.loadMoreFolders()
            }
        } else if !groups.isEmpty, !store.isLoading {
            Section {
            } footer: {
                Text(
                    "Shows conversations from the last \(HostConversationReader.windowDays) days, newest first.")
            }
        }
    }

    @ViewBuilder
    private var bookmarked: some View {
        let rows = store.bookmarkedRows
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    bookmarkedRow(row)
                        .task(id: row.listed) { await store.readBookmarkTitle(of: row) }
                }
            } header: {
                Label("Bookmarked", systemImage: "bookmark.fill")
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                    .textCase(nil)
            }
        }
    }

    @ViewBuilder
    private func bookmarkedRow(_ row: ResumeConversationStore.BookmarkedRow) -> some View {
        if row.isMissing {
            ResumeBookmarkMissingRow(
                title: store.bookmarkTitle(of: row), program: row.listed.conversation.program,
                hostName: store.selectedHostChoice?.name
            ) {
                store.removeBookmark(row.listed)
            }
        } else {
            self.row(row.listed, in: .bookmarked)
        }
    }

    private enum RowPlace {
        case list
        case bookmarked
    }

    @ViewBuilder
    private func row(_ listed: ListedConversation, in place: RowPlace = .list) -> some View {
        rowContent(listed, in: place)
            .swipeActions(edge: .trailing) {
                if place == .bookmarked || store.isBookmarked(listed) {
                    Button(role: .destructive) {
                        store.removeBookmark(listed)
                    } label: {
                        Label("Remove Bookmark", systemImage: "bookmark.slash")
                    }
                } else {
                    Button {
                        store.toggleBookmark(listed)
                    } label: {
                        Label("Bookmark", systemImage: "bookmark.fill")
                    }
                    .tint(.orange)
                }
            }
    }

    private func folder(of listed: ListedConversation, in place: RowPlace) -> String? {
        guard place == .bookmarked, let directory = listed.conversation.directory else { return nil }
        return RemoteHostPath.lastComponent(of: directory)
    }

    @ViewBuilder
    private func rowContent(_ listed: ListedConversation, in place: RowPlace) -> some View {
        if let holder = store.holder(of: listed) {
            Button {
                dismiss()
                onOpen(holder.id)
            } label: {
                ResumeConversationRow(
                    title: store.title(of: listed), listed: listed, accountName: store.accountName(of: listed),
                    holderName: holder.agent.displayName, holderServer: store.serverLabel(of: holder),
                    folder: folder(of: listed, in: place))
            }
            .foregroundStyle(.primary)
        } else {
            NavigationLink(value: listed) {
                ResumeConversationRow(
                    title: store.title(of: listed), listed: listed, accountName: store.accountName(of: listed),
                    holderName: nil, holderServer: nil, folder: folder(of: listed, in: place))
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

private struct ResumeGroupShowMoreRow: View {
    let isLoading: Bool
    let isDisabled: Bool
    let action: () -> Void
    @State private var spinnerID = UUID()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .id(spinnerID)
                    Text("Loading…")
                        .foregroundStyle(.secondary)
                } else {
                    Text("Show More")
                        .foregroundStyle(.tint)
                }
                Spacer()
                if !isLoading {
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.footnote.weight(.medium))
            .padding(.leading, 40)
            .frame(minHeight: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .accessibilityIdentifier("resume.group.showMore")
        .onChange(of: isLoading) {
            if isLoading { spinnerID = UUID() }
        }
    }
}

private struct ResumeEarlierFoldersSection: View {
    let isLoading: Bool
    let isDisabled: Bool
    let action: () -> Void
    @State private var spinnerID = UUID()

    var body: some View {
        Section {
            HStack {
                Spacer()
                Button(action: action) {
                    HStack(spacing: 6) {
                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .id(spinnerID)
                            Text("Loading…")
                        } else {
                            Text("Show Earlier Folders")
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(.fill.tertiary, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isDisabled)
                Spacer()
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityIdentifier("resume.showEarlierFolders")
            .onChange(of: isLoading) {
                if isLoading { spinnerID = UUID() }
            }
        }
    }
}

private struct ResumeGroupHeader: View {
    let group: ResumeConversationStore.ConversationGroup
    let store: ResumeConversationStore

    var body: some View {
        HStack(spacing: 6) {
            switch group.kind {
            case .directory(let directory):
                Image(systemName: "folder")
                Text(RemoteHostPath.lastComponent(of: directory))
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                Text(store.displayPath(directory))
                    .truncationMode(.head)
            case .antigravity:
                AgentKindBadge(kind: .antigravity, size: 16)
                Text("Antigravity CLI")
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                Text("any directory")
            case .noDirectory:
                Image(systemName: "questionmark.folder")
                Text("Unknown directory")
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
            }
        }
        .lineLimit(1)
        .textCase(nil)
    }
}

private struct ResumeServerUnavailable: View {
    let notice: LaunchServerNotice
    let checkAgain: () -> Void

    @State private var showsDetails = false

    var body: some View {
        Section {
            ContentUnavailableView {
                Label(notice.title, systemImage: "server.rack")
            } description: {
                if let suggestion = notice.suggestion {
                    Text(suggestion)
                }
            } actions: {
                if notice.isChecking || notice.offersRetry {
                    Button(action: checkAgain) {
                        Text("Check Again")
                            .opacity(notice.isChecking ? 0 : 1)
                            .overlay {
                                if notice.isChecking {
                                    ProgressView()
                                }
                            }
                    }
                    .disabled(notice.isChecking)
                    .accessibilityLabel(notice.isChecking ? Text("Checking…") : Text("Check Again"))
                }
            }
        }
        .listRowBackground(Color.clear)
        if let detail = notice.detail {
            Section {
                Button("Details") { showsDetails = true }
                    .sheet(isPresented: $showsDetails) {
                        ServerDetailsSheet(message: detail)
                    }
            }
        }
    }
}

private struct ResumeHostTitle: View {
    @Bindable var store: ResumeConversationStore

    var body: some View {
        VStack(spacing: 0) {
            Text(ResumeConversationView.title)
                .font(.headline)
            Menu {
                Picker("Host", selection: $store.selectedHostConnection) {
                    ForEach(store.hostChoices) { host in
                        Text(host.name).tag(HostMachine.Connection?.some(host.id))
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    if let name = store.selectedHostChoice?.name {
                        Text("on \(Text(name).fontWeight(.semibold).foregroundStyle(.tint))")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Choose a Host")
                            .foregroundStyle(.tint)
                    }
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                }
                .font(.subheadline)
                .lineLimit(1)
            }
            .disabled(store.isResuming)
            .accessibilityIdentifier("resume.host")
        }
    }
}

private struct ResumeBookmarkMissingRow: View {
    let title: String
    let program: ResumableProgram
    let hostName: String?
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            AgentKindBadge(kind: program.agentKind, size: 28)
                .opacity(0.5)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .lineLimit(2)
                    .foregroundStyle(.secondary)
                if let hostName {
                    Text("Transcript is gone from \(hostName)")
                        .font(.footnote)
                        .foregroundStyle(.errorInk)
                } else {
                    Text("Transcript is gone from this Host")
                        .font(.footnote)
                        .foregroundStyle(.errorInk)
                }
            }
            Spacer(minLength: 8)
            Button("Remove", action: remove)
                .buttonStyle(.borderless)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Remove"), remove)
    }
}

private struct ResumeConversationRow: View {
    let title: String
    let listed: ListedConversation
    let accountName: String?
    let holderName: String?
    let holderServer: String?
    var folder: String?

    var body: some View {
        HStack(spacing: 12) {
            AgentKindBadge(kind: listed.conversation.program.agentKind, size: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .lineLimit(2)
                if let holderName {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(.green)
                            .frame(width: 7, height: 7)
                        if let holderServer {
                            Text("Open in Agent \(holderName) · \(holderServer)")
                        } else {
                            Text("Open in Agent \(holderName)")
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.green)
                } else {
                    HStack(spacing: 6) {
                        if let folder {
                            Text(folder)
                                .foregroundStyle(.secondary)
                        }
                        if let modified = listed.conversation.modified {
                            Text(modified.formatted(.relative(presentation: .named)))
                                .foregroundStyle(.secondary)
                        }
                        if let accountName {
                            Text(accountName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                    }
                    .font(.footnote)
                    .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ResumeProgramFilterBar: ViewModifier {
    let programs: [ResumableProgram]
    @Binding var selection: ResumableProgram?

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.safeAreaBar(edge: .top, spacing: 0) { filter }
        } else {
            content.safeAreaInset(edge: .top, spacing: 0) {
                filter.background(Color(uiColor: .systemGroupedBackground))
            }
        }
    }

    @ViewBuilder
    private var filter: some View {
        if programs.count > 1 {
            ResumeProgramFilter(programs: programs, selection: $selection)
        }
    }
}

private struct ResumeProgramFilter: View {
    let programs: [ResumableProgram]
    @Binding var selection: ResumableProgram?
    @State private var listMargin: CGFloat = 16

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(String(localized: "All"), program: nil)
                ForEach(programs, id: \.self) { program in
                    chip(program.displayName, program: program)
                }
            }
        }
        .contentMargins(.horizontal, listMargin, for: .scrollContent)
        .padding(.vertical, 8)
        .background(SystemLayoutMarginReader { listMargin = $0 })
    }

    private func chip(_ title: String, program: ResumableProgram?) -> some View {
        let isSelected = selection == program
        return Button {
            selection = program
        } label: {
            HStack(spacing: 6) {
                if let program {
                    AgentKindBadge(kind: program.agentKind, size: 18)
                }
                Text(title)
            }
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .foregroundStyle(isSelected ? Color(uiColor: .systemBackground) : Color.primary)
            .padding(.leading, program == nil ? 14 : 8)
            .padding(.trailing, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            .background(isSelected ? AnyShapeStyle(Color.primary) : AnyShapeStyle(.fill.tertiary), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct SystemLayoutMarginReader: UIViewRepresentable {
    let onChange: @MainActor (CGFloat) -> Void

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.onChange = onChange
    }

    final class Probe: UIView {
        var onChange: (@MainActor (CGFloat) -> Void)?
        private var reported: CGFloat?

        override func layoutSubviews() {
            super.layoutSubviews()
            var responder = next
            while let current = responder, !(current is UIViewController) {
                responder = current.next
            }
            guard let margin = (responder as? UIViewController)?.systemMinimumLayoutMargins.leading,
                margin != reported
            else { return }
            reported = margin
            let onChange = onChange
            Task { @MainActor in onChange?(margin) }
        }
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
