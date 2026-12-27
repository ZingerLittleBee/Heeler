import HeelerCore
import HeelerDomain
import SwiftUI

extension EnvironmentValues {
    @Entry var searchHighlight = ""
}

extension AttributedString {
    mutating func highlight(_ needle: String) {
        guard !needle.isEmpty else { return }
        var start = startIndex
        while start < endIndex, let range = self[start...].range(of: needle, options: .caseInsensitive) {
            self[range].foregroundColor = Color(uiColor: .systemBlue)
            start = range.upperBound
        }
    }
}

struct SearchHighlightedText: View {
    let text: String

    @Environment(\.searchHighlight) private var needle

    var body: some View {
        if needle.isEmpty {
            Text(verbatim: text)
        } else {
            Text(highlighted)
        }
    }

    private var highlighted: AttributedString {
        var result = AttributedString(text)
        result.highlight(needle)
        return result
    }
}

struct ConsoleRepositorySearchButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                Text("Workspaces, Agents, Terminals")
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityIdentifier("console.workspace.search-field")
    }
}

struct ConsoleRepositorySearchReveal: View {
    let pull: ConsoleRepositoryPull
    let isShown: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pulled = pull.edge == .top ? pull.distance : 0
        ConsoleRepositorySearchButton(action: action)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(ConsoleRepositoryColors.pane)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pull.searchFieldHeight = $0 }
            .offset(y: isShown ? 0 : min(0, pulled - pull.searchFieldHeight))
            .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: isShown)
            .allowsHitTesting(isShown)
    }
}

extension ConsoleView {
    var agentSearchQuery: String {
        agentSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isSearchingAgents: Bool {
        showsGroups && (!agentSearchQuery.isEmpty || (isAgentSearchPresented && !usesSidebarNavigation))
    }

    func repositorySearch(_ query: String, in browser: ConsoleWorkspaceBrowser) -> some View {
        VStack(spacing: 0) {
            if !usesSplitColumns { repositorySearchBar }
            if query.isEmpty {
                repositorySearchList {
                    ForEach(browser.machines) { @Sendable machine in
                        MainActorContent {
                            Section {
                                ForEach(machine.entries) { @Sendable entry in
                                    MainActorContent { repositoryResult(entry, showsHost: false, in: browser) }
                                }
                            } header: {
                                ConsoleSearchHeading(title: Text(verbatim: machine.name))
                            }
                        }
                    }
                }
            } else {
                let matches = browser.search(query)
                if matches.workspaces.isEmpty, matches.rows.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(maxHeight: .infinity)
                } else {
                    repositorySearchList {
                        if !matches.workspaces.isEmpty {
                            Section {
                                ForEach(matches.workspaces) { @Sendable match in
                                    MainActorContent { workspaceMatch(match, in: browser) }
                                }
                            } header: {
                                ConsoleSearchHeading(title: Text("Workspaces"))
                            }
                        }
                        if !matches.rows.isEmpty {
                            Section {
                                rowMatches(matches.rows)
                            } header: {
                                ConsoleSearchHeading(title: Text("Agents and Terminals"))
                            }
                        }
                    }
                    .environment(\.searchHighlight, query)
                }
            }
        }
        .accessibilityIdentifier("console.workspace.search-results")
    }

    private var repositorySearchBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Workspaces, Agents, Terminals", text: Bindable(ui).agentSearchText)
                    .focused($focusedSearch, equals: .agents)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .accessibilityIdentifier("console.workspace.search-text")
                if !agentSearchText.isEmpty {
                    Button("Clear text", systemImage: "xmark.circle.fill") { agentSearchText = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.tertiary)
                        .frame(width: 32, height: 40)
                        .contentShape(Rectangle())
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, agentSearchText.isEmpty ? 12 : 4)
            .frame(minHeight: 40)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            Button("Cancel") { endAgentSearch() }
                .hoverEffect(.highlight)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .onAppear { focusedSearch = .agents }
    }

    private func repositorySearchList<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
        List(selection: selectedItem) { rows() }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .contentMargins(.bottom, listDockRoom, for: .scrollContent)
            .modifier(ConsoleSidebarListTint())
    }

    func endAgentSearch() {
        focusedSearch = nil
        agentSearchText = ""
        isAgentSearchPresented = false
    }

    private func openFromSearch(_ entry: ConsoleWorkspaceEntry, in browser: ConsoleWorkspaceBrowser) {
        if let folder = browser.folder(of: entry.id), folder.isCollapsed {
            listPresentation.workspaceGroups.toggleCollapsed(folder.id)
        }
        ui.railExpansion.setOpen(false, animated: false)
        listPresentation.selectWorkspace(entry.id)
        endAgentSearch()
    }

    @ViewBuilder
    private func workspaceMatch(
        _ match: ConsoleWorkspaceBrowser.SearchMatch, in browser: ConsoleWorkspaceBrowser
    ) -> some View {
        switch match {
        case .workspace(let entry):
            repositoryResult(entry, showsHost: true, in: browser)
        case .place(let place, let entry):
            ConsoleSearchResultRow(
                title: place.title.title,
                detail: [place.title.detail, entry.title, entry.hostName]
                    .compactMap { $0 }.joined(separator: " · ")
            ) {
                TerminalTile(
                    systemImage: ConsoleWorkspaceCardIcon.systemName(for: place.checkout), tint: .secondary,
                    side: ConsoleRepositoryMetrics.tileSide)
            } action: {
                listPresentation.setPlace(place.id, collapsed: false)
                openFromSearch(entry, in: browser)
            }
        case .agent, .terminal:
            EmptyView()
        }
    }

    private func repositoryResult(
        _ entry: ConsoleWorkspaceEntry, showsHost: Bool, in browser: ConsoleWorkspaceBrowser
    ) -> some View {
        ConsoleSearchResultRow(
            title: entry.title,
            detail: [showsHost ? entry.hostName : nil, entry.places.contentSummary]
                .compactMap { $0 }.joined(separator: " · ")
        ) {
            ZStack {
                ConsoleRepositoryIconView(entry: entry, side: 30, console: console)
                ConsoleRepositoryRing(status: entry.isOnline ? entry.urgentStatus : nil, side: 37)
            }
            .frame(width: ConsoleRepositoryMetrics.tileSide, height: 38)
            .opacity(entry.link == .offline ? 0.45 : 1)
        } action: {
            openFromSearch(entry, in: browser)
        }
    }

    @ViewBuilder
    private func rowMatches(_ matches: [ConsoleWorkspaceBrowser.SearchMatch]) -> some View {
        let agents = matches.compactMap { match in
            if case .agent(let agent, _, _) = match { agent } else { nil as ConsoleAgent? }
        }
        let keys = Dictionary(
            makeAgentRowKeys(
                for: agents, pass: rowBuilderPass, qualifiers: agentTitleQualifiers,
                saved: console.savedChatEntries
            ).map { ($0.agent.id, $0) },
            uniquingKeysWith: { first, _ in first })
        ForEach(matches) { @Sendable match in
            MainActorContent {
                switch match {
                case .agent(let agent, _, _):
                    if let key = keys[agent.id] { agentRow(key) }
                case .terminal(let terminal, _, let entry):
                    terminalLink(
                        terminal, showsWorkspace: true, showsTab: true,
                        isPinned: console.pins.isPinned(hostID: terminal.hostID, paneID: terminal.paneID),
                        isSelected: selectedItem.wrappedValue == .terminal(terminal.id),
                        isDimmed: entry.link == .offline)
                        .listRowInsets(ConsoleRepositoryMetrics.rowInsets)
                case .workspace, .place:
                    EmptyView()
                }
            }
        }
    }
}

extension Collection where Element == ConsoleWorkspacePlace {
    var contentSummary: String? {
        let agents = reduce(0) { $0 + $1.agents.count }
        let terminals = reduce(0) { $0 + $1.terminals.count }
        let parts = [
            agents == 0 ? nil : agents == 1
                ? String(localized: "1 Agent") : String(localized: "\(agents) Agents"),
            terminals == 0 ? nil : terminals == 1
                ? String(localized: "1 Terminal") : String(localized: "\(terminals) Terminals"),
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct ConsoleSearchHeading: View {
    let title: Text

    var body: some View {
        title
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color(uiColor: .secondaryLabel))
            .textCase(nil)
            .padding(.horizontal, ConsoleRepositoryMetrics.edge)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { ConsoleRepositoryOpaqueFill(isOnPane: false) }
            .listRowInsets(EdgeInsets())
    }
}

private struct ConsoleSearchResultRow<Icon: View>: View {
    let title: String
    let detail: String
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon()
                VStack(alignment: .leading, spacing: 2) {
                    SearchHighlightedText(text: title)
                        .font(.headline)
                        .lineLimit(2)
                    if !detail.isEmpty {
                        Text(verbatim: detail)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .selectionDisabled()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(ConsoleRepositoryMetrics.rowInsets)
    }
}
