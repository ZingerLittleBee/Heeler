import HeelerCore
import HeelerDomain
import HeelerExtensionCore
import SwiftUI
import UniformTypeIdentifiers

enum ConsoleRepositoryColors {
    static let shelf = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.11, green: 0.11, blue: 0.118, alpha: 1)
            : UIColor(red: 0.922, green: 0.922, blue: 0.941, alpha: 1)
    })
    static let pane = Color(uiColor: .systemBackground)
    static let sidebarPane = Color(uiColor: UIColor { traits in
        UIColor(white: 1, alpha: traits.userInterfaceStyle == .dark ? 0.05 : 0.55)
    })
    static let tile = Color(uiColor: UIColor { traits in
        UIColor(white: traits.userInterfaceStyle == .dark ? 1 : 0, alpha: traits.userInterfaceStyle == .dark ? 0.13 : 0.085)
    })
    static let block = Color(uiColor: UIColor { traits in
        UIColor(white: traits.userInterfaceStyle == .dark ? 1 : 0, alpha: traits.userInterfaceStyle == .dark ? 0.09 : 0.065)
    })

    static func pane(inSidebar: Bool) -> Color {
        inSidebar ? sidebarPane : pane
    }
}

struct ConsoleRepositoryOpaqueFill: View {
    let isOnPane: Bool
    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @Environment(\.themeColors) private var themeColors

    var body: some View {
        if isSidebarColumn {
            themeColors.raised.overlay(isOnPane ? ConsoleRepositoryColors.sidebarPane : .clear)
        } else {
            ConsoleRepositoryColors.pane
        }
    }
}

struct ConsoleRepositoryIconView: View {
    let entry: ConsoleWorkspaceEntry
    let side: CGFloat
    let console: ConsoleStore

    private var source: ConsoleRepositoryIconSource? { ConsoleRepositoryIconSource(entry) }

    private struct LoadID: Hashable {
        let source: ConsoleRepositoryIconSource?
        let generation: UInt64?
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
        let source = source
        let generation = entry.isOnline ? console.hostConnectionGenerations[entry.hostID] : nil
        Group {
            if let image = ConsoleRepositoryIcons.shared.image(for: source) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .overlay { shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5) }
            } else {
                Text(verbatim: entry.iconGlyph)
                    .font(.system(size: side * 0.46, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: side, height: side)
                    .background(ConsoleRepositoryColors.tile)
            }
        }
        .frame(width: side, height: side)
        .clipShape(shape)
        .accessibilityHidden(true)
        .task(id: LoadID(source: source, generation: generation)) {
            guard let source else { return }
            await ConsoleRepositoryIcons.shared.load(source, generation: generation, console: console)
        }
    }
}

struct ConsoleRepositoryRing: View {
    let status: AgentStatus?
    let side: CGFloat

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiatesWithoutColor

    var body: some View {
        if let status {
            let shape = RoundedRectangle(cornerRadius: side * 0.306, style: .continuous)
            let width = side * 0.048
            let color = Color(uiColor: status.inkUIColor)
            Group {
                if status == .working {
                    shape.inset(by: width / 2)
                        .trim(from: 0, to: 0.68)
                        .stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                } else if differentiatesWithoutColor, status.consoleSortBucket == AgentStatus.blocked.consoleSortBucket {
                    shape.inset(by: width / 2)
                        .stroke(color, style: StrokeStyle(lineWidth: width, dash: [5, 3]))
                } else {
                    shape.strokeBorder(color, lineWidth: width)
                }
            }
            .frame(width: side, height: side)
            .accessibilityHidden(true)
        }
    }
}

struct ConsoleRailLayout: Equatable {
    enum CellID: Hashable {
        case all
        case folder(ConsoleWorkspaceGroup.ID)
        case entry(ConsoleWorkspaceEntry.ID)
        case newGroup
    }

    enum Item: Equatable {
        case all
        case folder(ConsoleWorkspaceBrowser.Folder, hostIDs: [Host.ID])
        case entry(ConsoleWorkspaceEntry, groupID: ConsoleWorkspaceGroup.ID?)
        case newGroup
    }

    struct Cell: Identifiable, Equatable {
        let id: CellID
        let item: Item
        let y: CGFloat
    }

    struct Block: Identifiable, Equatable {
        let id: ConsoleWorkspaceGroup.ID
        let hostIDs: [Host.ID]
        let y: CGFloat
        let height: CGFloat
    }

    static let width: CGFloat = 72
    static let pitch: CGFloat = 64
    private static let dividerHeight: CGFloat = 11

    private(set) var cells: [Cell] = []
    private(set) var blocks: [Block] = []
    private(set) var dividers: [CGFloat] = []
    private(set) var height: CGFloat = 0

    init(browser: ConsoleWorkspaceBrowser, selected: ConsoleWorkspaceEntry.ID?) {
        var y: CGFloat = 0
        func add(_ id: CellID, _ item: Item) {
            cells.append(Cell(id: id, item: item, y: y))
            y += Self.pitch
        }
        add(.all, .all)
        for machine in browser.machines {
            dividers.append(y + 5)
            y += Self.dividerHeight
            for folder in machine.folders {
                let top = y
                y += 2
                add(.folder(folder.id), .folder(folder, hostIDs: machine.hostIDs))
                let shown = folder.isCollapsed ? folder.entries.filter { $0.id == selected } : folder.entries
                for entry in shown { add(.entry(entry.id), .entry(entry, groupID: folder.id)) }
                y += 1
                blocks.append(Block(id: folder.id, hostIDs: machine.hostIDs, y: top, height: y - top))
                y += 6
            }
            for entry in machine.ungrouped { add(.entry(entry.id), .entry(entry, groupID: nil)) }
        }
        add(.newGroup, .newGroup)
        height = y + 8
    }

    func y(of id: CellID) -> CGFloat? {
        cells.first { $0.id == id }?.y
    }

    func cell(at y: CGFloat) -> Cell? {
        cells.last { $0.y <= y && y < $0.y + Self.pitch }
    }

    func block(at y: CGFloat) -> Block? {
        blocks.first { $0.y <= y && y < $0.y + $0.height }
    }

    func waiting(outside visible: ClosedRange<CGFloat>, selected: ConsoleWorkspaceEntry.ID?)
        -> (above: CellID?, below: CellID?)
    {
        let waiting = cells.filter { cell in
            switch cell.item {
            case .entry(let entry, _): entry.asksForAttention && entry.id != selected
            case .folder(let folder, _):
                folder.isCollapsed && folder.entries.contains { $0.asksForAttention && $0.id != selected }
            case .all, .newGroup: false
            }
        }
        return (
            waiting.last { $0.y + Self.pitch * 0.55 < visible.lowerBound }?.id,
            waiting.first { $0.y + Self.pitch * 0.35 > visible.upperBound }?.id
        )
    }
}

struct ConsoleRailTab: Shape {
    var y: CGFloat

    static let height: CGFloat = 60
    private static let leading: CGFloat = 4
    private static let radius: CGFloat = 18
    private static let join: CGFloat = 12

    var animatableData: CGFloat {
        get { y }
        set { y = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let top = y
        let bottom = y + Self.height
        let right = rect.maxX
        let radius = Self.radius
        let upperJoin = min(Self.join, max(0, top))
        var path = Path()
        path.move(to: CGPoint(x: right, y: top - upperJoin))
        path.addQuadCurve(
            to: CGPoint(x: right - upperJoin, y: top), control: CGPoint(x: right, y: top))
        path.addLine(to: CGPoint(x: Self.leading + radius, y: top))
        path.addArc(
            center: CGPoint(x: Self.leading + radius, y: top + radius), radius: radius,
            startAngle: .degrees(-90), endAngle: .degrees(180), clockwise: true)
        path.addLine(to: CGPoint(x: Self.leading, y: bottom - radius))
        path.addArc(
            center: CGPoint(x: Self.leading + radius, y: bottom - radius), radius: radius,
            startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
        path.addLine(to: CGPoint(x: right - Self.join, y: bottom))
        path.addQuadCurve(
            to: CGPoint(x: right, y: bottom + Self.join), control: CGPoint(x: right, y: bottom))
        path.closeSubpath()
        return path
    }
}

private struct ConsoleRailCellStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

struct ConsoleRepositoryRail<EntryMenu: View, FolderMenu: View>: View {
    let browser: ConsoleWorkspaceBrowser
    let selected: ConsoleWorkspaceEntry.ID?
    let console: ConsoleStore
    let groupStore: ConsoleWorkspaceGroupStore
    let onSelect: (ConsoleWorkspaceEntry.ID?) -> Void
    let onToggleFolder: (ConsoleWorkspaceGroup.ID) -> Void
    let onOpenGroup: (ConsoleWorkspaceGroupRequest) -> Void
    @Binding var paneStartsAtTab: Bool
    @ViewBuilder let entryMenu: (ConsoleWorkspaceEntry) -> EntryMenu
    @ViewBuilder let folderMenu: (ConsoleWorkspaceGroup.ID, [Host.ID]) -> FolderMenu

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var position = ScrollPosition()
    @State private var visible: ClosedRange<CGFloat> = 0...1
    @State private var dragged: ConsoleWorkspaceEntry.ID?
    @State private var drop: ConsoleRailDrop?
    @State private var dropEdge = 0

    private var selectedCell: ConsoleRailLayout.CellID { selected.map { .entry($0) } ?? .all }

    var body: some View {
        let layout = ConsoleRailLayout(browser: browser, selected: selected)
        let selectedY = layout.y(of: selectedCell) ?? 0
        let waiting = layout.waiting(outside: visible, selected: selected)
        ScrollView {
            ZStack(alignment: .topLeading) {
                ForEach(layout.blocks) { @Sendable block in
                    MainActorContent { groupBlock(block) }
                }
                ConsoleRailTab(y: selectedY)
                    .fill(ConsoleRepositoryColors.pane(inSidebar: isSidebarColumn))
                    .allowsHitTesting(false)
                    .transaction { if reduceMotion { $0.animation = nil } }
                ForEach(layout.dividers, id: \.self) { @Sendable y in
                    Capsule()
                        .fill(Color(uiColor: .separator))
                        .frame(width: 28, height: 1)
                        .offset(x: (ConsoleRailLayout.width - 28) / 2, y: y)
                        .accessibilityHidden(true)
                }
                ForEach(layout.cells) { @Sendable cell in
                    MainActorContent {
                        cellView(cell)
                            .frame(width: ConsoleRailLayout.width, height: ConsoleRailLayout.pitch)
                            .offset(y: cell.y)
                            .transition(reduceMotion ? .identity : AnyTransition(ConsoleStaggeredFade()))
                    }
                }
            }
            .frame(
                width: ConsoleRailLayout.width,
                height: max(layout.height, visible.upperBound - visible.lowerBound - 4),
                alignment: .topLeading)
            .contentShape(Rectangle())
            .onDrop(
                of: [ConsoleRailDrop.type],
                delegate: ConsoleRailDropDelegate(
                    layout: layout, browser: browser, visible: visible, dragged: $dragged, drop: $drop,
                    edge: $dropEdge, perform: { perform($0) }))
            .animation(reduceMotion ? nil : .snappy(duration: 0.28), value: layout)
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: drop)
        }
        .scrollIndicators(.hidden)
        .scrollPosition($position)
        .frame(width: ConsoleRailLayout.width)
        .onScrollGeometryChange(for: ClosedRange<CGFloat>.self) { geometry in
            let top = geometry.contentOffset.y + geometry.contentInsets.top
            let height = geometry.visibleRect.height - geometry.contentInsets.top - geometry.contentInsets.bottom
            let steps = (top / 4).rounded() * 4
            return steps...max(steps, steps + (height / 4).rounded() * 4)
        } action: { _, range in
            visible = range
        }
        .onChange(of: visible.lowerBound < 6 && selected == nil, initial: true) { _, atTop in
            paneStartsAtTab = atTop
        }
        .onChange(of: selectedCell, initial: true) { _, _ in
            reveal(selectedY, animated: true)
        }
        .overlay(alignment: .top) {
            ConsoleRailWaitingChip(isAbove: true, isShown: waiting.above != nil) {
                jump(to: waiting.above, in: layout)
            }
        }
        .overlay(alignment: .bottom) {
            ConsoleRailWaitingChip(isAbove: false, isShown: waiting.below != nil) {
                jump(to: waiting.below, in: layout)
            }
        }
        .task(id: dropEdge) {
            guard dropEdge != 0 else { return }
            while !Task.isCancelled {
                let limit = max(0, layout.height - (visible.upperBound - visible.lowerBound))
                position.scrollTo(y: min(max(0, visible.lowerBound + CGFloat(dropEdge) * 24), limit))
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        .ignoresSafeArea(
            .container, edges: !isSidebarColumn && verticalSizeClass == .compact ? .bottom : [])
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workspaces")
        .accessibilityIdentifier("console.workspace-rail")
    }

    private func groupBlock(_ block: ConsoleRailLayout.Block) -> some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous)
            .fill(ConsoleRepositoryColors.block)
            .overlay {
                if case .group(let id) = drop, id == block.id {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
            .frame(width: ConsoleRailLayout.width - 8, height: block.height)
            .offset(x: 4, y: block.y)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func cellView(_ cell: ConsoleRailLayout.Cell) -> some View {
        switch cell.item {
        case .all:
            Button { onSelect(nil) } label: {
                ConsoleRailCellLabel(title: String(localized: "All"), isSelected: selected == nil) {
                    ConsoleRailAllIcon(side: 44)
                }
            }
            .buttonStyle(ConsoleRailCellStyle())
            .hoverEffect(.highlight)
            .accessibilityLabel("All Agents")
            .accessibilityAddTraits(selected == nil ? .isSelected : [])
            .accessibilityIdentifier("console.workspace.all")
        case .folder(let folder, let hostIDs):
            folderCell(folder, hostIDs: hostIDs)
        case .entry(let entry, _):
            entryCell(entry)
        case .newGroup:
            Button { onOpenGroup(.new()) } label: {
                ConsoleRailCellLabel(title: String(localized: "New Group"), isSelected: false) {
                    Image(systemName: "folder.badge.plus")
                        .font(.system(size: 19))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .background {
                            if drop == .newGroup {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(Color.accentColor, lineWidth: 2)
                            }
                        }
                }
            }
            .buttonStyle(ConsoleRailCellStyle())
            .hoverEffect(.highlight)
            .accessibilityIdentifier("console.workspace.new-group")
        }
    }

    private func entryCell(_ entry: ConsoleWorkspaceEntry) -> some View {
        let isSelected = entry.id == selected
        let isTarget = drop == .entry(entry.id)
        let isAvailable = drop == nil || dragged.map { id in
            entry.machineHostIDs.contains(id.hostID)
        } ?? true
        return Button { onSelect(entry.id) } label: {
            ConsoleRailCellLabel(
                title: entry.title, isSelected: isSelected,
                status: entry.isOnline ? entry.urgentStatus : nil
            ) {
                ConsoleRepositoryIconView(entry: entry, side: 44, console: console)
                    .opacity(entry.link == .offline ? 0.45 : 1)
            }
            .scaleEffect(isTarget ? 1.14 : 1)
            .opacity(isAvailable ? (drop != nil && dragged == entry.id ? 0.35 : 1) : 0.3)
        }
        .buttonStyle(ConsoleRailCellStyle())
        .hoverEffect(.highlight)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contextMenu {
            entryMenu(entry)
        }
        .onDrag {
            dragged = entry.id
            return ConsoleRailDrop.provider()
        } preview: {
            ConsoleRepositoryIconView(entry: entry, side: 48, console: console)
                .background(ConsoleRepositoryColors.shelf)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .contentShape(.dragPreview, RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .accessibilityLabel(Text(verbatim: "\(entry.title), \(entry.hostName)"))
        .accessibilityValue(accessibilityValue(entry))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("console.workspace.\(entry.title)")
    }

    private func accessibilityValue(_ entry: ConsoleWorkspaceEntry) -> Text {
        let parts = [
            entry.isPinned ? String(localized: "Pinned") : nil,
            entry.link == .offline ? String(localized: "Offline") : entry.urgentStatus?.displayTitle,
        ]
        return Text(verbatim: parts.compactMap { $0 }.joined(separator: ", "))
    }

    private func folderCell(_ folder: ConsoleWorkspaceBrowser.Folder, hostIDs: [Host.ID]) -> some View {
        let hidden = folder.entries.filter { $0.id != selected && $0.isOnline }
        let status = folder.isCollapsed
            ? hidden.compactMap(\.urgentStatus).min { $0.consoleSortBucket < $1.consoleSortBucket } : nil
        return Button { onToggleFolder(folder.id) } label: {
            ConsoleRailCellLabel(title: folder.name, isSelected: false, status: status) {
                ConsoleRailFolderIcon(entries: folder.entries, console: console)
            }
        }
        .buttonStyle(ConsoleRailCellStyle())
        .hoverEffect(.highlight)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contextMenu {
            folderMenu(folder.id, hostIDs)
        }
        .accessibilityLabel(Text(verbatim: folder.name))
        .accessibilityValue(
            [
                folder.isCollapsed ? String(localized: "Collapsed") : String(localized: "Expanded"),
                status?.displayTitle,
            ].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(
            folder.isCollapsed
                ? String(localized: "Expands this Workspace Group.")
                : String(localized: "Collapses this Workspace Group."))
        .accessibilityIdentifier("console.workspace-group.\(folder.name)")
    }

    private func reveal(_ y: CGFloat, animated: Bool) {
        let height = visible.upperBound - visible.lowerBound
        guard height > ConsoleRailLayout.pitch else { return }
        let margin: CGFloat = 20
        let target: CGFloat
        if y - margin < visible.lowerBound {
            target = max(0, y - margin)
        } else if y + ConsoleRailLayout.pitch + margin > visible.upperBound {
            target = y + ConsoleRailLayout.pitch + margin - height
        } else {
            return
        }
        withAnimation(animated && !reduceMotion ? .snappy : nil) { position.scrollTo(y: target) }
    }

    private func jump(to id: ConsoleRailLayout.CellID?, in layout: ConsoleRailLayout) {
        guard let id, let y = layout.y(of: id) else { return }
        reveal(y, animated: true)
    }

    private func perform(_ drop: ConsoleRailDrop) {
        guard let id = dragged, let entry = browser.entry(id) else { return }
        switch drop {
        case .entry(let other):
            onOpenGroup(.new(other, id))
        case .newGroup:
            onOpenGroup(.new(id))
        case .group(let group):
            withAnimation(reduceMotion ? nil : .snappy) {
                groupStore.place(entry.memberIDs, in: group, hostIDs: entry.machineHostIDs)
            }
        case .ungroup:
            withAnimation(reduceMotion ? nil : .snappy) {
                groupStore.place(entry.memberIDs, in: nil, hostIDs: entry.machineHostIDs)
            }
        case .nothing:
            break
        }
    }
}

private struct ConsoleRailCellLabel<Icon: View>: View {
    let title: String
    let isSelected: Bool
    var status: AgentStatus?
    @ViewBuilder let icon: () -> Icon

    var body: some View {
        ZStack(alignment: .top) {
            ZStack {
                icon()
                ConsoleRepositoryRing(status: status, side: 54)
            }
            .frame(width: 54, height: 54)
            .scaleEffect(isSelected ? 0.88 : 0.82)
            .offset(y: isSelected ? 5 : -1)
            Text(verbatim: title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 66)
                .offset(y: 47)
                .opacity(isSelected ? 0 : 1)
        }
        .frame(width: ConsoleRailLayout.width, height: ConsoleRailLayout.pitch, alignment: .top)
        .accessibilityShowsLargeContentViewer {
            Text(verbatim: title)
        }
    }
}

struct ConsoleRailAllIcon: View {
    let side: CGFloat

    var body: some View {
        Image(systemName: "square.stack.3d.up.fill")
            .font(.system(size: side * 0.45, weight: .semibold))
            .foregroundStyle(Color(uiColor: .systemBackground))
            .frame(width: side, height: side)
            .background(Color.primary, in: RoundedRectangle(cornerRadius: side * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

private struct ConsoleRailFolderIcon: View {
    let entries: [ConsoleWorkspaceEntry]
    let console: ConsoleStore

    var body: some View {
        let shown = Array(entries.prefix(4))
        let columns = [GridItem(.fixed(16), spacing: 3), GridItem(.fixed(16), spacing: 3)]
        LazyVGrid(columns: columns, spacing: 3) {
            ForEach(shown) { @Sendable entry in
                MainActorContent {
                    ConsoleRepositoryIconView(entry: entry, side: 16, console: console)
                        .opacity(entry.link == .offline ? 0.45 : 1)
                }
            }
        }
        .frame(width: 35, height: 35, alignment: .topLeading)
        .frame(width: 44, height: 44)
        .background(ConsoleRepositoryColors.tile, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct ConsoleRailWaitingChip: View {
    let isAbove: Bool
    let isShown: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if isShown {
                Button(action: action) {
                    Image(systemName: isAbove ? "arrow.up" : "arrow.down")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color(uiColor: .systemBackground))
                        .frame(width: 28, height: 28)
                        .background(Color(uiColor: AgentStatus.blocked.inkUIColor), in: Circle())
                        .frame(width: 48, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .roundPointerHighlight()
                .accessibilityLabel(
                    isAbove
                        ? String(localized: "Blocked Workspace above")
                        : String(localized: "Blocked Workspace below"))
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isShown)
    }
}

enum ConsoleRailDrop: Equatable {
    case entry(ConsoleWorkspaceEntry.ID)
    case group(ConsoleWorkspaceGroup.ID)
    case newGroup
    case ungroup
    case nothing

    static let type = UTType.json
    private static let name = "heeler-workspace"

    static func provider() -> NSItemProvider {
        let provider = NSItemProvider()
        provider.suggestedName = name
        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .ownProcess) {
            $0(Data(), nil)
            return nil
        }
        return provider
    }

    static func accepts(_ info: DropInfo) -> Bool {
        info.itemProviders(for: [type]).contains { $0.suggestedName == name }
    }

    static func resolve(
        _ dragged: ConsoleWorkspaceEntry.ID, at y: CGFloat,
        layout: ConsoleRailLayout, browser: ConsoleWorkspaceBrowser
    ) -> Self {
        guard let entry = browser.entry(dragged) else { return .nothing }
        let current = browser.folder(of: entry.id)?.id
        if let block = layout.block(at: y) {
            guard block.hostIDs == entry.machineHostIDs, block.id != current else { return .nothing }
            return .group(block.id)
        }
        switch layout.cell(at: y)?.item {
        case .newGroup:
            return .newGroup
        case .entry(let other, _):
            guard other.id != entry.id, other.machineHostIDs == entry.machineHostIDs else { return .nothing }
            return current == nil ? .entry(other.id) : .ungroup
        case nil where y >= layout.height - 8:
            return current == nil ? .nothing : .ungroup
        case .all, .folder, nil:
            return .nothing
        }
    }
}

private struct ConsoleRailDropDelegate: DropDelegate {
    let layout: ConsoleRailLayout
    let browser: ConsoleWorkspaceBrowser
    let visible: ClosedRange<CGFloat>
    @Binding var dragged: ConsoleWorkspaceEntry.ID?
    @Binding var drop: ConsoleRailDrop?
    @Binding var edge: Int
    let perform: (ConsoleRailDrop) -> Void

    func validateDrop(info: DropInfo) -> Bool {
        dragged != nil && ConsoleRailDrop.accepts(info)
    }

    func dropEntered(info: DropInfo) {
        update(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        drop = nil
        edge = 0
    }

    func performDrop(info: DropInfo) -> Bool {
        let accepted = drop
        if let accepted { perform(accepted) }
        drop = nil
        dragged = nil
        edge = 0
        return accepted != nil && accepted != .nothing
    }

    private func update(_ info: DropInfo) {
        guard let dragged else { return }
        let y = info.location.y
        let next = ConsoleRailDrop.resolve(dragged, at: y, layout: layout, browser: browser)
        if next != drop { drop = next }
        let nextEdge = y < visible.lowerBound + 36 ? -1 : y > visible.upperBound - 36 ? 1 : 0
        if nextEdge != edge { edge = nextEdge }
    }
}
