import SwiftUI

enum TerminalOverviewPick {
    case terminal(ConsoleTerminal)
    case newTerminal
}

@MainActor
@Observable
final class TerminalPreviewStore {
    enum Preview {
        case loading
        case screen(ANSIScreen)
        case unavailable
    }

    private(set) var previews: [String: Preview] = [:]

    private static let concurrentReads = 3
    private static let refreshInterval: Duration = .seconds(3)

    func preview(for paneID: String) -> Preview {
        previews[paneID] ?? .loading
    }

    func refresh(
        _ paneIDs: [String], read: @escaping @MainActor @Sendable (String) async throws -> ANSIScreen
    ) async {
        while !Task.isCancelled {
            await readOnce(paneIDs, read: read)
            try? await Task.sleep(for: Self.refreshInterval)
        }
    }

    private func readOnce(
        _ paneIDs: [String], read: @escaping @MainActor @Sendable (String) async throws -> ANSIScreen
    ) async {
        await withTaskGroup(of: (String, ANSIScreen?).self) { group in
            var remaining = paneIDs.makeIterator()
            for _ in 0..<Self.concurrentReads {
                guard let paneID = remaining.next() else { break }
                group.addTask { (paneID, try? await read(paneID)) }
            }
            while let (paneID, screen) = await group.next() {
                guard !Task.isCancelled else { continue }
                record(screen, for: paneID)
                if let next = remaining.next() {
                    group.addTask { (next, try? await read(next)) }
                }
            }
        }
    }

    private func record(_ screen: ANSIScreen?, for paneID: String) {
        if let screen {
            previews[paneID] = .screen(screen)
        } else if case .screen = previews[paneID] {
            return
        } else {
            previews[paneID] = .unavailable
        }
    }
}

struct WorkspaceTerminalOverview: View {
    let terminals: [ConsoleTerminal]
    let selectedPaneID: String
    let agentStatus: @MainActor (ConsoleTerminal) -> AgentStatus?
    let opensOnChat: @MainActor (ConsoleTerminal) -> Bool
    let screenColors: TerminalScreenColors
    let themeColors: ThemeColors
    var isCreatingTerminal = false
    let readScreen: @MainActor @Sendable (String) async throws -> ANSIScreen
    let onSelect: (ConsoleTerminal) -> Void
    var onNewTerminal: (() -> Void)?
    let onClose: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var previews = TerminalPreviewStore()
    @ScaledMetric(relativeTo: .footnote) private var compactColumnWidth: CGFloat = 150
    @ScaledMetric(relativeTo: .footnote) private var regularColumnWidth: CGFloat = 220
    @ScaledMetric(relativeTo: .footnote) private var landscapeColumnWidth: CGFloat = 230

    private static let portraitAspectRatio: CGFloat = 172.0 / 226.0
    private static let landscapeAspectRatio: CGFloat = 4.0 / 3.0
    private static let cornerRadius: CGFloat = 16

    private var isRegular: Bool {
        horizontalSizeClass == .regular
    }

    private var ordered: [ConsoleTerminal] {
        WorkspaceTerminalDrawer.ordered(terminals)
    }

    private var subtitle: String {
        guard let first = terminals.first else { return "" }
        var parts: [String] = []
        if let workspace = first.workspaceLabel, !workspace.isEmpty { parts.append(workspace) }
        if !first.hostName.isEmpty { parts.append(first.hostName) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        let ordered = ordered
        NavigationStack {
            GeometryReader { geometry in
                grid(ordered, isLandscape: geometry.size.width > geometry.size.height)
            }
            .background(themeColors.background.ignoresSafeArea())
            .navigationTitle("Terminals")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(themeColors.background, for: .navigationBar)
            .toolbar { toolbar }
        }
        .wearsTheme(themeColors)
        .task(id: ordered.map(\.paneID)) {
            await previews.refresh(ordered.map(\.paneID), read: readScreen)
        }
    }

    private func grid(_ ordered: [ConsoleTerminal], isLandscape: Bool) -> some View {
        let columnWidth = isLandscape ? landscapeColumnWidth : isRegular ? regularColumnWidth : compactColumnWidth
        let aspectRatio = isLandscape ? Self.landscapeAspectRatio : Self.portraitAspectRatio
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: columnWidth), spacing: isRegular ? 20 : 14, alignment: .top)],
                    spacing: isRegular ? 28 : 22
                ) {
                    ForEach(ordered) { @Sendable terminal in
                        MainActorContent {
                            card(terminal, aspectRatio: aspectRatio)
                                .id(terminal.paneID)
                        }
                    }
                }
                .padding(.horizontal, isRegular ? 20 : 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .onAppear { proxy.scrollTo(selectedPaneID, anchor: .center) }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            VStack(spacing: 1) {
                Text("Terminals")
                    .font(.headline)
                if !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)
        }
        ToolbarItem(placement: .cancellationAction) {
            Button("Close", systemImage: "xmark", action: onClose)
        }
        if let onNewTerminal {
            ToolbarItem(placement: .primaryAction) {
                if isCreatingTerminal {
                    ProgressView()
                } else {
                    Button("New Terminal", systemImage: "plus", action: onNewTerminal)
                }
            }
        }
    }

    private func card(_ terminal: ConsoleTerminal, aspectRatio: CGFloat) -> some View {
        let isSelected = terminal.paneID == selectedPaneID
        let name = WorkspaceTerminalDrawer.rowName(for: terminal)
        let status = agentStatus(terminal)
        let marksChat = terminal.isAgent && opensOnChat(terminal)
        return Button {
            onSelect(terminal)
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                thumbnail(for: terminal)
                    .frame(maxWidth: .infinity)
                    .aspectRatio(aspectRatio, contentMode: .fit)
                    .overlay(alignment: .topTrailing) {
                        if marksChat { chatMark }
                    }
                    .clipShape(.rect(cornerRadius: Self.cornerRadius, style: .continuous))
                    .overlay { outline(isSelected: isSelected) }
                    .hoverEffect(.lift)
                caption(for: terminal, title: name.title, tab: name.tab, status: status)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            terminal.isAgent
                ? String(localized: "Agent, \(name.title)") : String(localized: "Terminal, \(name.title)"))
        .accessibilityValue(spokenValue(for: terminal, tab: name.tab, status: status, opensOnChat: marksChat))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var chatMark: some View {
        HStack(spacing: 3) {
            Image(systemName: "text.bubble")
            Text("Chat")
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: .capsule)
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 1) }
        .padding(6)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func outline(isSelected: Bool) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: Self.cornerRadius + 4, style: .continuous)
                .strokeBorder(Color.primary, lineWidth: 2.5)
                .padding(-4)
        } else {
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        }
    }

    @ViewBuilder
    private func thumbnail(for terminal: ConsoleTerminal) -> some View {
        switch previews.preview(for: terminal.paneID) {
        case .screen(let screen):
            TerminalScreenThumbnail(screen: screen, colors: screenColors)
        case .loading:
            screenColors.background
                .overlay { ProgressView().tint(screenColors.foreground.opacity(0.6)) }
        case .unavailable:
            screenColors.background
                .overlay {
                    Image(systemName: "eye.slash")
                        .font(.title3)
                        .foregroundStyle(screenColors.foreground.opacity(0.45))
                }
        }
    }

    private func caption(
        for terminal: ConsoleTerminal, title: String, tab: String?, status: AgentStatus?
    ) -> some View {
        HStack(spacing: 8) {
            icon(for: terminal)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                detail(for: terminal, tab: tab, status: status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private func icon(for terminal: ConsoleTerminal) -> some View {
        if terminal.isAgent {
            AgentKindBadge(mark: AgentKindMark(kind: terminal.agentKind ?? ""), size: 22)
        } else {
            Image(systemName: terminal.isRestarting ? "arrow.clockwise" : "terminal")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(.fill.tertiary, in: .rect(cornerRadius: 6, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func detail(for terminal: ConsoleTerminal, tab: String?, status: AgentStatus?) -> some View {
        if terminal.isAgent {
            let kind = AgentKindMark(kind: terminal.agentKind ?? "").label
            if let status, let title = status.displayTitle {
                HStack(spacing: 4) {
                    Circle()
                        .fill(Color(uiColor: status.inkUIColor))
                        .frame(width: 6, height: 6)
                    Text(title)
                        .foregroundStyle(Color(uiColor: status.inkUIColor))
                    Text(verbatim: "· \(kind)")
                }
            } else {
                Text(verbatim: kind)
            }
        } else if let command = terminal.runningCommand {
            TerminalRunningBadge(text: command)
        } else {
            Text(verbatim: tab ?? terminal.displayCwd)
        }
    }

    private func spokenValue(
        for terminal: ConsoleTerminal, tab: String?, status: AgentStatus?, opensOnChat: Bool
    ) -> String {
        if terminal.isAgent {
            let chat = opensOnChat
                ? String(
                    localized: "Opens in Chat",
                    comment: "VoiceOver value of an Agent in the Terminals grid whose detail opens on Chat.")
                : nil
            return [status?.displayTitle, chat].compactMap { $0 }.joined(separator: ", ")
        }
        let path = terminal.displayCwd.isEmpty ? String(localized: "Path unavailable") : terminal.displayCwd
        let tab = tab ?? terminal.displayTabTitle
        if let command = terminal.runningCommand {
            return String(
                localized: "Running \(command), \(path), \(tab)",
                comment: "VoiceOver value of a Terminal row running a command. The first %@ is the command, the second its path, the third its tab.")
        }
        return "\(path), \(tab)"
    }
}

struct WorkspaceTerminalOverviewCover: ViewModifier {
    @Binding var isPresented: Bool
    let drawer: WorkspaceTerminalDrawer?
    let screenColors: TerminalScreenColors
    let onPick: (TerminalOverviewPick) -> Void

    @Environment(\.themeColors) private var themeColors
    @State private var pick: TerminalOverviewPick?

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $isPresented, onDismiss: complete) {
            if let drawer {
                WorkspaceTerminalOverview(
                    terminals: drawer.terminals,
                    selectedPaneID: drawer.selectedPaneID,
                    agentStatus: drawer.agentStatus,
                    opensOnChat: drawer.opensOnChat,
                    screenColors: screenColors,
                    themeColors: themeColors,
                    isCreatingTerminal: drawer.isCreatingTerminal,
                    readScreen: drawer.readScreen,
                    onSelect: { target in
                        if target.paneID != drawer.selectedPaneID { pick = .terminal(target) }
                        isPresented = false
                    },
                    onNewTerminal: drawer.onNewTerminal == nil ? nil : {
                        pick = .newTerminal
                        isPresented = false
                    },
                    onClose: { isPresented = false })
            } else {
                Color.clear.onAppear { isPresented = false }
            }
        }
    }

    private func complete() {
        guard let pick else { return }
        self.pick = nil
        onPick(pick)
    }
}

extension View {
    func workspaceTerminalOverview(
        isPresented: Binding<Bool>, drawer: WorkspaceTerminalDrawer?, screenColors: TerminalScreenColors,
        onPick: @escaping (TerminalOverviewPick) -> Void
    ) -> some View {
        modifier(WorkspaceTerminalOverviewCover(
            isPresented: isPresented, drawer: drawer, screenColors: screenColors, onPick: onPick))
    }
}
