import SwiftUI
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

enum TerminalOverviewPick {
    case terminal(ConsoleTerminal)
    case newTerminal
}

@MainActor
final class TerminalPreviewStore {
    enum Preview {
        case loading
        case screen(ANSIScreen)
        case unavailable
    }

    @MainActor
    @Observable
    final class Slot {
        var preview: Preview = .loading
    }

    private var slots: [String: Slot] = [:]
    private var visiblePaneIDs: Set<String> = []

    private static let normalConcurrentReads = 3
    private static let weakConcurrentReads = 1
    private static let normalRefreshInterval: Duration = .seconds(3)
    private static let weakRefreshInterval: Duration = .seconds(12)
    private static let weakLatencyThreshold: Duration = .milliseconds(150)
    private static let initialFallbackLimit = 8

    func slot(for paneID: String) -> Slot {
        if let existing = slots[paneID] { return existing }
        let created = Slot()
        slots[paneID] = created
        return created
    }

    func preview(for paneID: String) -> Preview {
        slot(for: paneID).preview
    }

    func cardDidAppear(_ paneID: String) {
        visiblePaneIDs.insert(paneID)
    }

    func cardDidDisappear(_ paneID: String) {
        visiblePaneIDs.remove(paneID)
    }

    func refresh(
        _ paneIDs: [String],
        read: @escaping @MainActor @Sendable (String) async throws -> ANSIScreen,
        localScreen: (@MainActor (String) -> ANSIScreen?)? = nil,
        readBatch: (@MainActor @Sendable ([String]) async -> [String: ANSIScreen]?)? = nil,
        hostLatency: (@MainActor () -> Duration?)? = nil
    ) async {
        while !Task.isCancelled {
            let isWeak = Self.isWeakLink(hostLatency?())
            let targets = activeTargets(from: paneIDs)
            await readOnce(
                targets,
                read: read,
                localScreen: localScreen,
                readBatch: readBatch,
                concurrentReads: isWeak ? Self.weakConcurrentReads : Self.normalConcurrentReads)
            let interval = isWeak ? Self.weakRefreshInterval : Self.normalRefreshInterval
            try? await Task.sleep(for: interval)
        }
    }

    private static func isWeakLink(_ latency: Duration?) -> Bool {
        guard let latency else { return false }
        return latency > weakLatencyThreshold
    }

    private func activeTargets(from paneIDs: [String]) -> [String] {
        guard !visiblePaneIDs.isEmpty else {
            return Array(paneIDs.prefix(Self.initialFallbackLimit))
        }
        return paneIDs.filter { visiblePaneIDs.contains($0) }
    }

    private func readOnce(
        _ paneIDs: [String],
        read: @escaping @MainActor @Sendable (String) async throws -> ANSIScreen,
        localScreen: (@MainActor (String) -> ANSIScreen?)?,
        readBatch: (@MainActor @Sendable ([String]) async -> [String: ANSIScreen]?)?,
        concurrentReads: Int
    ) async {
        var remotePaneIDs: [String] = []
        remotePaneIDs.reserveCapacity(paneIDs.count)
        for paneID in paneIDs {
            if let local = localScreen?(paneID) {
                record(local, for: paneID)
            } else {
                remotePaneIDs.append(paneID)
            }
        }
        guard !remotePaneIDs.isEmpty, !Task.isCancelled else { return }
        if remotePaneIDs.count > 1, let readBatch, let batched = await readBatch(remotePaneIDs) {
            guard !Task.isCancelled else { return }
            for paneID in remotePaneIDs {
                record(batched[paneID], for: paneID)
            }
            return
        }
        await withTaskGroup(of: (String, ANSIScreen?).self) { group in
            var remaining = remotePaneIDs.makeIterator()
            for _ in 0..<concurrentReads {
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
        let target = slot(for: paneID)
        if let screen {
            target.preview = .screen(screen)
        } else if case .screen = target.preview {
            return
        } else {
            target.preview = .unavailable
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
    var localScreen: (@MainActor (String) -> ANSIScreen?)? = nil
    var readBatch: (@MainActor @Sendable ([String]) async -> [String: ANSIScreen]?)? = nil
    var hostLatency: (@MainActor () -> Duration?)? = nil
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
            await previews.refresh(
                ordered.map(\.paneID),
                read: readScreen,
                localScreen: localScreen,
                readBatch: readBatch,
                hostLatency: hostLatency)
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
                                .onAppear { previews.cardDidAppear(terminal.paneID) }
                                .onDisappear { previews.cardDidDisappear(terminal.paneID) }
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

    private func thumbnail(for terminal: ConsoleTerminal) -> some View {
        TerminalOverviewThumbnailSlotView(
            slot: previews.slot(for: terminal.paneID),
            colors: screenColors)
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

private struct TerminalOverviewThumbnailSlotView: View {
    let slot: TerminalPreviewStore.Slot
    let colors: TerminalScreenColors

    var body: some View {
        switch slot.preview {
        case .screen(let screen):
            TerminalScreenThumbnail(screen: screen, colors: colors)
        case .loading:
            colors.background
                .overlay { ProgressView().tint(colors.foreground.opacity(0.6)) }
        case .unavailable:
            colors.background
                .overlay {
                    Image(systemName: "eye.slash")
                        .font(.title3)
                        .foregroundStyle(colors.foreground.opacity(0.45))
                }
        }
    }
}

struct WorkspaceTerminalOverviewCover: ViewModifier {
    @Binding var isPresented: Bool
    let drawer: WorkspaceTerminalDrawer?
    let screenColors: () -> TerminalScreenColors
    var localScreen: (@MainActor (String) -> ANSIScreen?)? = nil
    var readBatch: (@MainActor @Sendable ([String]) async -> [String: ANSIScreen]?)? = nil
    var hostLatency: (@MainActor () -> Duration?)? = nil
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
                    screenColors: screenColors(),
                    themeColors: themeColors,
                    isCreatingTerminal: drawer.isCreatingTerminal,
                    readScreen: drawer.readScreen,
                    localScreen: localScreen,
                    readBatch: readBatch,
                    hostLatency: hostLatency,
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
        isPresented: Binding<Bool>,
        drawer: WorkspaceTerminalDrawer?,
        screenColors: @escaping () -> TerminalScreenColors,
        localScreen: (@MainActor (String) -> ANSIScreen?)? = nil,
        readBatch: (@MainActor @Sendable ([String]) async -> [String: ANSIScreen]?)? = nil,
        hostLatency: (@MainActor () -> Duration?)? = nil,
        onPick: @escaping (TerminalOverviewPick) -> Void
    ) -> some View {
        modifier(WorkspaceTerminalOverviewCover(
            isPresented: isPresented,
            drawer: drawer,
            screenColors: screenColors,
            localScreen: localScreen,
            readBatch: readBatch,
            hostLatency: hostLatency,
            onPick: onPick))
    }

    func workspaceTerminalOverview(
        isPresented: Binding<Bool>, drawer: WorkspaceTerminalDrawer?, screenColors: TerminalScreenColors,
        onPick: @escaping (TerminalOverviewPick) -> Void
    ) -> some View {
        modifier(WorkspaceTerminalOverviewCover(
            isPresented: isPresented, drawer: drawer, screenColors: { screenColors }, onPick: onPick))
    }
}
