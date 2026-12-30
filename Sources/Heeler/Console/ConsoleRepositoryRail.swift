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

private struct ConsoleRailSurface: View {
    var isOnPane = false
    var isInBlock = false

    @Environment(\.isSidebarColumn) private var isSidebarColumn

    var body: some View {
        Group {
            if isSidebarColumn {
                ConsoleRepositoryOpaqueFill(isOnPane: isOnPane)
            } else {
                isOnPane ? ConsoleRepositoryColors.pane : ConsoleRepositoryColors.shelf
            }
        }
        .overlay(isInBlock && !isOnPane ? ConsoleRepositoryColors.block : .clear)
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
                    .background(ConsoleRepositoryColors.tile, in: shape)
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
            let color = Color(uiColor: status.markUIColor)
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

    struct Spot: Equatable {
        let closed: CGFloat
        let rise: CGFloat

        func y(isOpen: Bool) -> CGFloat { closed + (isOpen ? rise : 0) }
    }

    enum Run: Hashable {
        case top
        case host(Host.ID)
        case folder(ConsoleWorkspaceGroup.ID)
    }

    struct Cell: Identifiable, Equatable {
        let id: CellID
        let item: Item
        let spot: Spot
        let run: Run
    }

    struct Block: Identifiable, Equatable {
        let id: ConsoleWorkspaceGroup.ID
        let hostIDs: [Host.ID]
        let isAutomatic: Bool
        let spot: Spot
        let height: CGFloat
        let closedTrim: CGFloat
    }

    struct Heading: Identifiable, Equatable {
        let id: Host.ID
        let name: String
        let icon: HostIcon
        let link: ConsoleWorkspaceEntry.Link
        let isNamed: Bool
        let spot: Spot
        let end: Spot
    }

    static let width: CGFloat = 72
    static let pitch: CGFloat = 64
    static let dividerHeight: CGFloat = 11
    static let closedHeadingHeight: CGFloat = 32
    static let headingHeight: CGFloat = 36

    private(set) var cells: [Cell] = []
    private(set) var blocks: [Block] = []
    private(set) var headings: [Heading] = []
    private(set) var end = Spot(closed: 0, rise: 0)

    init(browser: ConsoleWorkspaceBrowser, selected: ConsoleWorkspaceEntry.ID?) {
        var y: CGFloat = 0
        var rise: CGFloat = 0
        var run = Run.top
        func add(_ id: CellID, _ item: Item) {
            cells.append(Cell(id: id, item: item, spot: Spot(closed: y, rise: rise), run: run))
            y += Self.pitch
        }
        add(.all, .all)
        let isNamed = browser.namesHosts
        let closedHeight = isNamed ? Self.closedHeadingHeight : Self.dividerHeight
        for machine in browser.machines {
            let start = Spot(closed: y, rise: rise)
            y += closedHeight
            rise += Self.headingHeight - closedHeight
            if isNamed { run = .host(machine.id) }
            for folder in machine.folders {
                let top = y
                y += 2
                add(.folder(folder.id), .folder(folder, hostIDs: machine.hostIDs))
                run = .folder(folder.id)
                let shown = folder.isCollapsed ? folder.entries.filter { $0.id == selected } : folder.entries
                for entry in shown { add(.entry(entry.id), .entry(entry, groupID: folder.id)) }
                y += 1
                let endsSelected = shown.last.map { $0.id == selected } ?? false
                blocks.append(
                    Block(
                        id: folder.id, hostIDs: machine.hostIDs, isAutomatic: folder.isAutomatic,
                        spot: Spot(closed: top, rise: rise),
                        height: y - top, closedTrim: endsSelected ? ConsoleRailTab.inset + 3 : 0))
                y += 6
            }
            for entry in machine.ungrouped { add(.entry(entry.id), .entry(entry, groupID: nil)) }
            headings.append(
                Heading(
                    id: machine.id, name: machine.name, icon: machine.icon, link: machine.link,
                    isNamed: isNamed, spot: start, end: Spot(closed: y, rise: rise)))
        }
        if !browser.isEmpty { add(.newGroup, .newGroup) }
        end = Spot(closed: y + 8, rise: rise)
    }

    func cover(isOpen: Bool) -> CGFloat {
        guard headings.contains(where: \.isNamed) else { return 0 }
        return (isOpen ? Self.headingHeight : Self.closedHeadingHeight) - ConsoleRailBand.top
    }

    func spot(of id: CellID) -> Spot? {
        cells.first { $0.id == id }?.spot
    }

    func cell(at y: CGFloat, isOpen: Bool) -> Cell? {
        cells.last { ($0.spot.y(isOpen: isOpen)..<$0.spot.y(isOpen: isOpen) + Self.pitch).contains(y) }
    }

    func block(at y: CGFloat, isOpen: Bool) -> Block? {
        blocks.first { ($0.spot.y(isOpen: isOpen)..<$0.spot.y(isOpen: isOpen) + $0.height).contains(y) }
    }

    func waiting(
        outside visible: ClosedRange<CGFloat>, selected: ConsoleWorkspaceEntry.ID?, isOpen: Bool
    ) -> (above: CellID?, below: CellID?) {
        let waiting = cells.filter { cell in
            switch cell.item {
            case .entry(let entry, _): entry.asksForAttention && entry.id != selected
            case .folder(let folder, _):
                folder.isCollapsed && folder.entries.contains { $0.asksForAttention && $0.id != selected }
            case .all, .newGroup: false
            }
        }
        return (
            waiting.last { $0.spot.y(isOpen: isOpen) + Self.pitch * 0.55 < visible.lowerBound }?.id,
            waiting.first { $0.spot.y(isOpen: isOpen) + Self.pitch * 0.35 > visible.upperBound }?.id
        )
    }
}

extension ConsoleWorkspaceBrowser.Machine {
    fileprivate var link: ConsoleWorkspaceEntry.Link {
        let links = entries.map(\.link)
        return links.contains(.online) ? .online : links.contains(.connecting) ? .connecting : .offline
    }
}

struct ConsoleRailTab: Shape {
    var y: CGFloat
    var progress: CGFloat
    let openWidth: CGFloat
    let isInBlock: Bool
    let offset: CGFloat
    let stretch: CGFloat

    static let inset: CGFloat = (ConsoleRailLayout.pitch - height) / 2
    static let height: CGFloat = 60
    static let join: CGFloat = 8
    static let leading: CGFloat = 4
    static let openInset: CGFloat = 10
    private static let radius: CGFloat = 18

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(y, progress) }
        set {
            y = newValue.first
            progress = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let release = min(max(progress / 0.3, 0), 1)
        let hold = max(0, 1 - release * 2)
        let trailingRadius = Self.radius * max(0, release * 2 - 1)
        let margin = isInBlock ? 4 * progress : 0
        let gap = Self.inset * progress + min(max(y, 0), Self.inset) * (1 - progress)
        let top = y + gap - stretch * (1 - progress)
        let bottom = y + Self.inset + Self.height
        let right = ConsoleRailLayout.width + (openWidth - ConsoleRailLayout.width) * progress
            - Self.openInset * progress - margin
        let lowerJoin = Self.join * hold
        let upperJoin = min(Self.join, max(0, top - max(0, offset))) * hold
        var path = Path(
            roundedRect: CGRect(
                x: Self.leading + margin, y: top, width: right - Self.leading - margin, height: bottom - top),
            cornerRadii: RectangleCornerRadii(
                topLeading: Self.radius, bottomLeading: Self.radius,
                bottomTrailing: trailingRadius, topTrailing: trailingRadius))
        if upperJoin > 0 {
            path.move(to: CGPoint(x: right, y: top - upperJoin))
            path.addQuadCurve(to: CGPoint(x: right - upperJoin, y: top), control: CGPoint(x: right, y: top))
            path.addLine(to: CGPoint(x: right, y: top))
            path.closeSubpath()
        }
        if lowerJoin > 0 {
            path.move(to: CGPoint(x: right, y: bottom + lowerJoin))
            path.addQuadCurve(
                to: CGPoint(x: right - lowerJoin, y: bottom), control: CGPoint(x: right, y: bottom))
            path.addLine(to: CGPoint(x: right, y: bottom))
            path.closeSubpath()
        }
        return path
    }
}

private struct ConsoleRailTabFill: View {
    let layout: ConsoleRailLayout
    let selected: ConsoleRailLayout.CellID
    let color: Color
    let expansion: ConsoleRailExpansion
    let joint: ConsoleRailJoint

    var body: some View {
        ConsoleRailTabs(
            layout: layout, selected: selected, color: color, openWidth: expansion.openWidth,
            progress: expansion.progress, joint: joint)
    }
}

private struct ConsoleRailTabs: View, @MainActor Animatable {
    let layout: ConsoleRailLayout
    let selected: ConsoleRailLayout.CellID
    let color: Color
    let openWidth: CGFloat
    var progress: CGFloat
    let joint: ConsoleRailJoint

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        ZStack {
            ForEach(layout.cells.filter { $0.id == selected }, id: \.run) { @Sendable cell in
                MainActorContent {
                    ConsoleRailTab(
                        y: cell.spot.closed + cell.spot.rise * progress, progress: progress, openWidth: openWidth,
                        isInBlock: layout.block(at: cell.spot.closed, isOpen: false) != nil, offset: joint.offset,
                        stretch: joint.stretch
                    )
                    .fill(color)
                    .transition(
                        reduceMotion ? .identity : .offset(x: ConsoleRailLayout.width).combined(with: .opacity))
                }
            }
        }
        .clipShape(
            ConsoleRailWindow(
                width: ConsoleRailLayout.width + (openWidth - ConsoleRailLayout.width) * progress, corner: 0))
        .allowsHitTesting(false)
    }
}

private struct ConsoleRailPlacement: ViewModifier {
    let spot: ConsoleRailLayout.Spot
    let expansion: ConsoleRailExpansion

    func body(content: Content) -> some View {
        content.offset(y: spot.closed + spot.rise * expansion.progress)
    }
}

private struct ConsoleRailContentFrame: ViewModifier {
    let end: ConsoleRailLayout.Spot
    let least: CGFloat
    let expansion: ConsoleRailExpansion

    func body(content: Content) -> some View {
        content.frame(
            width: expansion.openWidth,
            height: max(end.closed + end.rise * expansion.progress, least),
            alignment: .topLeading)
    }
}

private struct ConsoleRailHeadingPlacement: ViewModifier, @MainActor Animatable {
    let heading: ConsoleRailLayout.Heading
    let expansion: ConsoleRailExpansion
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let y = heading.spot.closed + heading.spot.rise * progress
        let end = heading.end.closed + heading.end.rise * progress
        let top = y + ConsoleRailBand.top
        let room = heading.isNamed ? max(0, end - top - ConsoleRailBand.height(at: progress)) : 0
        return content
            .visualEffect { content, proxy in
                content.offset(y: y + Self.shift(proxy, top: top, room: room))
            }
            .background(alignment: .topLeading) {
                if heading.isNamed {
                    ConsoleRailBandFade(expansion: expansion)
                        .visualEffect { content, proxy in
                            let shift = Self.shift(proxy, top: top, room: room)
                            return content.offset(y: y + shift).opacity(min(shift / 6, 1))
                        }
                }
            }
    }

    private nonisolated static func shift(_ proxy: GeometryProxy, top: CGFloat, room: CGFloat) -> CGFloat {
        min(max(0, -proxy.frame(in: .scrollView).minY - top), room)
    }
}

private struct ConsoleRailBandFade: View {
    let expansion: ConsoleRailExpansion

    var body: some View {
        ConsoleRailSurface()
            .mask {
                LinearGradient(
                    stops: [.init(color: .black, location: 0.25), .init(color: .clear, location: 1)],
                    startPoint: .top, endPoint: .bottom)
            }
            .frame(width: expansion.leadingInset + expansion.width, height: 10)
            .offset(
                x: -expansion.leadingInset,
                y: ConsoleRailBand.top + ConsoleRailBand.height(at: expansion.progress))
    }
}

private struct ConsoleRailBand: View {
    let expansion: ConsoleRailExpansion

    @Environment(\.isSidebarColumn) private var isSidebarColumn

    nonisolated static let top: CGFloat = 6

    nonisolated static func height(at progress: CGFloat) -> CGFloat { 20 + 8 * progress }

    var body: some View {
        ConsoleRailSurface()
            .overlay(ConsoleRepositoryColors.block.opacity(1 - expansion.ramp(0, 0.35)))
            .frame(
                width: expansion.leadingInset + expansion.width
                    + (isSidebarColumn ? 0 : ConsoleRailJoint.cornerHeight),
                height: Self.height(at: expansion.progress))
            .offset(x: -expansion.leadingInset, y: Self.top)
    }
}

private struct ConsoleRailHeading: View {
    let heading: ConsoleRailLayout.Heading
    let expansion: ConsoleRailExpansion

    var body: some View {
        ZStack(alignment: .topLeading) {
            if heading.isNamed {
                ConsoleRailBand(expansion: expansion)
            } else {
                Capsule()
                    .fill(Color(uiColor: .separator))
                    .frame(width: 28, height: 1)
                    .offset(x: (ConsoleRailLayout.width - 28) / 2, y: 5)
                    .opacity(1 - expansion.ramp(0, 0.3))
            }
            ConsoleRailHostLabel(
                heading: heading, progress: expansion.progress, openWidth: expansion.openWidth - 32)
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        }
        .allowsHitTesting(false)
        .modifier(
            ConsoleRailHeadingPlacement(heading: heading, expansion: expansion, progress: expansion.progress))
        .accessibilityHidden(true)
    }
}

private struct ConsoleRailHostLabel: View, @MainActor Animatable {
    let heading: ConsoleRailLayout.Heading
    var progress: CGFloat
    let openWidth: CGFloat

    @ScaledMetric(relativeTo: .footnote) private var openSize: CGFloat = 13
    private nonisolated static let closedSize: CGFloat = 10
    private nonisolated static let closedWidth: CGFloat = ConsoleRailLayout.width - 8
    private nonisolated static let closedCenter = ConsoleRailBand.top + ConsoleRailBand.height(at: 0) / 2

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let size = between(Self.closedSize, openSize)
        let isOnline = heading.link == .online
        let isOffline = heading.link == .offline
        let iconRoom = isOffline ? 1 : ramp(0, 0.5)
        HStack(spacing: size / 3 * iconRoom) {
            ZStack {
                Image(systemName: heading.icon.symbolName).opacity(isOffline ? ramp(0.3, 0.5) : ramp(0.45, 0.8))
                if isOffline {
                    Image(systemName: "wifi.slash").opacity(1 - ramp(0.3, 0.5))
                }
            }
            .font(.system(size: size * 0.94, weight: .semibold))
            .frame(width: between(11, openSize * 1.3) * iconRoom)
            Text(verbatim: heading.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .minimumScaleFactor(0.88)
                .allowsTightening(true)
                .overlay(alignment: .trailing) {
                    ConsoleRepositoryLinkText(link: heading.link)
                        .fixedSize()
                        .alignmentGuide(.trailing) { $0[.leading] }
                        .opacity(ramp(0.5, 0.9))
                }
        }
        .font(.system(size: size, weight: .semibold))
        .foregroundStyle(
            isOffline
                ? Color(uiColor: .secondaryLabel)
                : Color(uiColor: .label).opacity(0.85).mix(with: Color(uiColor: .secondaryLabel), by: progress))
        .frame(maxWidth: between(Self.closedWidth, openWidth - (isOnline ? 0 : openSize * 7)))
        .fixedSize()
        .opacity(heading.isNamed ? 1 : ramp(0.4, 0.9))
        .visualEffect { [progress, openSize] content, proxy in
            let closedWidth = min(proxy.size.width * Self.closedSize / size, Self.closedWidth)
            let closed = CGPoint(x: (ConsoleRailLayout.width - closedWidth) / 2, y: Self.closedCenter)
            let open = CGPoint(x: 16, y: ConsoleRailLayout.headingHeight - 8 - openSize * 0.6)
            return content.offset(
                x: closed.x + (open.x - closed.x) * progress,
                y: closed.y + (open.y - closed.y) * progress - proxy.size.height / 2)
        }
    }

    private func between(_ closed: CGFloat, _ open: CGFloat) -> CGFloat {
        closed + (open - closed) * progress
    }

    private func ramp(_ start: CGFloat, _ end: CGFloat) -> CGFloat {
        min(max((progress - start) / (end - start), 0), 1)
    }
}

private struct ConsoleRailBlock: View {
    let height: CGFloat
    var closedTrim: CGFloat = 0
    let isTarget: Bool
    let expansion: ConsoleRailExpansion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        shape
            .fill(ConsoleRepositoryColors.block)
            .overlay {
                if isTarget { shape.strokeBorder(Color.accentColor, lineWidth: 2) }
            }
            .frame(
                width: expansion.between(
                    ConsoleRailLayout.width - ConsoleRailTab.leading * 2,
                    expansion.openWidth - ConsoleRailTab.leading - ConsoleRailTab.openInset),
                height: expansion.between(height - closedTrim, height))
            .offset(x: ConsoleRailTab.leading)
            .accessibilityHidden(true)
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
    let onSelect: (ConsoleWorkspaceEntry.ID?) -> Void
    let onToggleFolder: (ConsoleWorkspaceGroup.ID) -> Void
    let onOpenGroup: (ConsoleWorkspaceGroupRequest) -> Void
    let dockRoom: CGFloat
    let expansion: ConsoleRailExpansion
    let joint: ConsoleRailJoint
    @ViewBuilder let entryMenu: (ConsoleWorkspaceEntry) -> EntryMenu
    @ViewBuilder let folderMenu: (ConsoleWorkspaceGroup.ID, [Host.ID]) -> FolderMenu

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @State private var position = ScrollPosition()
    @State private var visible: ClosedRange<CGFloat> = 0...1
    @State private var dragged: ConsoleWorkspaceEntry.ID?
    @State private var drop: ConsoleRailDrop?
    @State private var dropEdge = 0

    private var isMeasured: Bool { visible.upperBound - visible.lowerBound > 1 }
    private var selectedCell: ConsoleRailLayout.CellID { selected.map { .entry($0) } ?? .all }

    var body: some View {
        let layout = ConsoleRailLayout(browser: browser, selected: selected)
        let isOpen = expansion.isOpen
        let selectedSpot = layout.spot(of: selectedCell) ?? .init(closed: 0, rise: 0)
        let cover = layout.cover(isOpen: isOpen)
        let waiting = layout.waiting(
            outside: min(visible.lowerBound + cover, visible.upperBound)...visible.upperBound, selected: selected,
            isOpen: isOpen)
        ScrollView {
            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(layout.blocks) { @Sendable block in
                        MainActorContent {
                            ConsoleRailBlock(
                                height: block.height, closedTrim: block.closedTrim,
                                isTarget: drop == .group(block.id), expansion: expansion)
                                .modifier(ConsoleRailPlacement(spot: block.spot, expansion: expansion))
                        }
                    }
                    if drop == .newGroup, let spot = layout.spot(of: .newGroup) {
                        ConsoleRailBlock(
                            height: ConsoleRailLayout.pitch + 3, isTarget: true, expansion: expansion)
                            .modifier(
                                ConsoleRailPlacement(
                                    spot: .init(closed: spot.closed - 2, rise: spot.rise), expansion: expansion))
                            .transition(.opacity)
                    }
                    if isSidebarColumn {
                        tabFill(in: layout, .black).compositingGroup().blendMode(.destinationOut)
                    }
                }
                .compositingGroup()
                tabFill(in: layout, ConsoleRepositoryColors.pane(inSidebar: isSidebarColumn))
                ForEach(layout.cells) { @Sendable cell in
                    MainActorContent {
                        cellView(cell)
                            .modifier(ConsoleRailPlacement(spot: cell.spot, expansion: expansion))
                            .transition(reduceMotion ? .identity : AnyTransition(ConsoleStaggeredFade()))
                    }
                }
                ForEach(layout.headings) { @Sendable heading in
                    MainActorContent {
                        ConsoleRailHeading(heading: heading, expansion: expansion)
                    }
                }
                if let first = layout.headings.first, first.isNamed,
                    visible.lowerBound > first.spot.y(isOpen: isOpen) + ConsoleRailBand.top
                {
                    Color.clear
                        .frame(height: ConsoleRailBand.height(at: isOpen ? 1 : 0))
                        .contentShape(Rectangle())
                        .onTapGesture {}
                        .accessibilityHidden(true)
                        .offset(y: visible.lowerBound)
                }
            }
            .modifier(
                ConsoleRailContentFrame(
                    end: layout.end, least: visible.upperBound - visible.lowerBound - 4,
                    expansion: expansion))
            .contentShape(Rectangle())
            .onDrop(
                of: [ConsoleRailDrop.type],
                delegate: ConsoleRailDropDelegate(
                    layout: layout, browser: browser, visible: visible, expansion: expansion,
                    dragged: $dragged, drop: $drop, edge: $dropEdge, perform: { perform($0) }))
            .animation(reduceMotion ? nil : ConsoleRailExpansion.slide, value: layout)
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: drop)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, offset in
            joint.scroll(to: offset)
        }
        .onScrollGeometryChange(for: ClosedRange<CGFloat>.self) { geometry in
            let top = geometry.contentOffset.y + geometry.contentInsets.top
            let height = geometry.visibleRect.height - geometry.contentInsets.top - geometry.contentInsets.bottom
            let steps = (top / 4).rounded() * 4
            return steps...max(steps, steps + (height / 4).rounded() * 4)
        } action: { _, range in
            visible = range
        }
        .onChange(of: selectedSpot.closed, initial: true) { old, new in
            withAnimation(reduceMotion || old == new ? nil : ConsoleRailExpansion.slide) { joint.select(new) }
        }
        .onChange(of: selectedCell, initial: true) { _, _ in
            reveal(selectedSpot.y(isOpen: isOpen), below: cover)
        }
        .overlay(alignment: .topLeading) {
            ConsoleRailWaitingChip(isAbove: true, isShown: isMeasured && waiting.above != nil) {
                jump(to: waiting.above, in: layout)
            }
            .padding(.top, cover)
        }
        .overlay(alignment: .bottomLeading) {
            ConsoleRailWaitingChip(isAbove: false, isShown: isMeasured && waiting.below != nil) {
                jump(to: waiting.below, in: layout)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if dockRoom > 0 {
                Color.clear
                    .frame(height: dockRoom)
                    .background {
                        VStack(spacing: 0) {
                            LinearGradient(
                                colors: [ConsoleRepositoryColors.shelf.opacity(0), ConsoleRepositoryColors.shelf],
                                startPoint: .top, endPoint: .bottom)
                                .frame(height: 20)
                            ConsoleRepositoryColors.shelf
                        }
                        .padding(.top, -14)
                        .ignoresSafeArea(.container, edges: [.bottom, .leading])
                    }
                    .allowsHitTesting(false)
            }
        }
        .frame(width: expansion.openWidth)
        .task(id: dropEdge) {
            guard dropEdge != 0 else { return }
            while !Task.isCancelled {
                let limit = max(0, layout.end.y(isOpen: isOpen) - (visible.upperBound - visible.lowerBound))
                position.scrollTo(y: min(max(0, visible.lowerBound + CGFloat(dropEdge) * 24), limit))
                try? await Task.sleep(for: .milliseconds(60))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workspaces")
        .accessibilityIdentifier("console.workspace-rail")
    }

    private func tabFill(in layout: ConsoleRailLayout, _ color: Color) -> some View {
        ConsoleRailTabFill(
            layout: layout, selected: selectedCell, color: color, expansion: expansion, joint: joint)
            .transaction { if reduceMotion { $0.animation = nil } }
    }

    @ViewBuilder
    private func cellView(_ cell: ConsoleRailLayout.Cell) -> some View {
        switch cell.item {
        case .all:
            Button { onSelect(nil) } label: {
                ConsoleRailCellLabel(
                    title: String(localized: "All"), name: String(localized: "All Agents"),
                    isSelected: selected == nil, isFirst: true, expansion: expansion
                ) {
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
        case .entry(let entry, let groupID):
            entryCell(entry, isGrouped: groupID != nil)
        case .newGroup:
            Button { onOpenGroup(.new()) } label: {
                ConsoleRailCellLabel(
                    title: String(localized: "New Group"), name: String(localized: "New Group…"),
                    isSelected: false, isQuiet: true, expansion: expansion
                ) {
                    ConsoleRailNewGroupIcon()
                }
            }
            .buttonStyle(ConsoleRailCellStyle())
            .hoverEffect(.highlight)
            .accessibilityIdentifier("console.workspace.new-group")
        }
    }

    private func entryCell(_ entry: ConsoleWorkspaceEntry, isGrouped: Bool) -> some View {
        let isSelected = entry.id == selected
        let isTarget = drop == .entry(entry.id)
        let isAvailable = drop == nil || dragged.map { id in
            entry.machineHostIDs.contains(id.hostID)
        } ?? true
        return Button { onSelect(entry.id) } label: {
            ConsoleRailCellLabel(
                title: entry.title, name: entry.title, detail: entry.places.contentSummary,
                isSelected: isSelected, isPinned: entry.isPinned, isDimmed: entry.link == .offline,
                status: entry.isOnline ? entry.urgentStatus : nil,
                surface: ConsoleRailSurface(isOnPane: isSelected, isInBlock: isGrouped), expansion: expansion
            ) {
                ConsoleRepositoryIconView(entry: entry, side: 44, console: console)
                    .opacity(entry.link == .offline ? 0.45 : 1)
            }
            .scaleEffect(isTarget ? 1.14 : 1)
            .opacity(isAvailable ? (drop != nil && dragged == entry.id ? 0.35 : 1) : 0.3)
        }
        .buttonStyle(ConsoleRailCellStyle())
        .hoverEffect(.highlight)
        .contentShape(
            .contextMenuPreview,
            ConsoleRailLift(isOpen: expansion.isOpen, isSelected: isSelected, isPinned: entry.isPinned))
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
            ConsoleRailCellLabel(
                title: folder.name, name: folder.name,
                detail: folder.isCollapsed ? folder.entries.map(\.title).joined(separator: ", ") : nil,
                isSelected: false, isCollapsed: folder.isCollapsed, status: status,
                surface: ConsoleRailSurface(isInBlock: true), expansion: expansion
            ) {
                ConsoleRailFolderIcon(entries: folder.entries, isAutomatic: folder.isAutomatic, console: console)
            }
        }
        .buttonStyle(ConsoleRailCellStyle())
        .hoverEffect(.highlight)
        .contentShape(.contextMenuPreview, ConsoleRailLift(isOpen: expansion.isOpen, isSelected: false))
        .contextMenu {
            folderMenu(folder.id, hostIDs)
        }
        .accessibilityLabel(Text(verbatim: folder.name))
        .accessibilityValue(
            [
                folder.isCollapsed ? String(localized: "Collapsed") : String(localized: "Expanded"),
                folder.isAutomatic ? String(localized: "Automatic group") : nil,
                status?.displayTitle,
            ].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(
            folder.isCollapsed
                ? String(localized: "Expands this Workspace Group.")
                : String(localized: "Collapses this Workspace Group."))
        .accessibilityIdentifier("console.workspace-group.\(folder.id.uuidString)")
    }

    private func reveal(_ y: CGFloat, below cover: CGFloat) {
        let height = visible.upperBound - visible.lowerBound
        guard height > ConsoleRailLayout.pitch else { return }
        let margin: CGFloat = 20
        let target: CGFloat
        let lead = cover > 0 ? cover : margin
        if y - lead < visible.lowerBound {
            target = max(0, y - lead)
        } else if y + ConsoleRailLayout.pitch + margin > visible.upperBound {
            target = y + ConsoleRailLayout.pitch + margin - height
        } else {
            return
        }
        withAnimation(reduceMotion ? nil : .snappy) { position.scrollTo(y: target) }
    }

    private func jump(to id: ConsoleRailLayout.CellID?, in layout: ConsoleRailLayout) {
        guard let id, let spot = layout.spot(of: id) else { return }
        reveal(spot.y(isOpen: expansion.isOpen), below: layout.cover(isOpen: expansion.isOpen))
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
                console.workspaceGroups.place(entry.memberIDs, in: group, hostIDs: entry.machineHostIDs)
            }
        case .ungroup:
            withAnimation(reduceMotion ? nil : .snappy) {
                console.workspaceGroups.place(entry.memberIDs, in: nil, hostIDs: entry.machineHostIDs)
            }
        case .nothing:
            break
        }
    }
}

private enum ConsoleRailIconSpot {
    static let side: CGFloat = 54
    static let openScale: CGFloat = 0.88
    static let openY: CGFloat = 5
    static let pin = CGRect(x: -1, y: -1, width: 18, height: 18)

    static func closedScale(isSelected: Bool) -> CGFloat { isSelected ? openScale : 0.82 }
    static func closedY(isSelected: Bool) -> CGFloat { isSelected ? openY : -1 }
}

private struct ConsoleRailLift: Shape {
    let isOpen: Bool
    let isSelected: Bool
    var isPinned = false

    func path(in rect: CGRect) -> Path {
        guard !isOpen else {
            return Path(
                roundedRect: rect.inset(
                    by: UIEdgeInsets(
                        top: ConsoleRailTab.inset, left: ConsoleRailTab.leading,
                        bottom: ConsoleRailTab.inset, right: ConsoleRailTab.openInset)),
                cornerRadius: 18, style: .continuous)
        }
        let scale = ConsoleRailIconSpot.closedScale(isSelected: isSelected)
        let side = ConsoleRailIconSpot.side * scale
        let center = CGPoint(
            x: ConsoleRailLayout.width / 2,
            y: ConsoleRailIconSpot.closedY(isSelected: isSelected) + ConsoleRailIconSpot.side / 2)
        let icon = Path(
            roundedRect: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side),
            cornerRadius: side * 0.306, style: .continuous)
        guard isPinned else { return icon }
        let pin = ConsoleRailIconSpot.pin.applying(
            CGAffineTransform(translationX: center.x - side / 2, y: center.y - side / 2)
                .scaledBy(x: scale, y: scale))
        return icon.union(Path(ellipseIn: pin))
    }
}

private struct ConsoleRailCellLabel<Icon: View>: View {
    let title: String
    let name: String
    var detail: String?
    let isSelected: Bool
    var isFirst = false
    var isPinned = false
    var isDimmed = false
    var isQuiet = false
    var isCollapsed: Bool?
    var status: AgentStatus?
    var surface: ConsoleRailSurface?
    let expansion: ConsoleRailExpansion
    @ViewBuilder let icon: () -> Icon

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                icon()
                    .background { surface?.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)) }
                ConsoleRepositoryRing(status: status, side: ConsoleRailIconSpot.side)
            }
            .frame(width: ConsoleRailIconSpot.side, height: ConsoleRailIconSpot.side)
            .overlay(alignment: .topLeading) {
                if isPinned {
                    ConsoleRailPinMark(surface: surface)
                        .opacity(1 - expansion.ramp(0, 0.3))
                }
            }
            .scaleEffect(
                expansion.between(
                    ConsoleRailIconSpot.closedScale(isSelected: isSelected), ConsoleRailIconSpot.openScale))
            .offset(
                x: (ConsoleRailLayout.width - ConsoleRailIconSpot.side) / 2,
                y: expansion.between(
                    ConsoleRailIconSpot.closedY(isSelected: isSelected)
                        - (isFirst && isSelected ? ConsoleRailTab.inset / 2 : 0),
                    ConsoleRailIconSpot.openY))
            Text(verbatim: title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(width: 62)
                .offset(x: (ConsoleRailLayout.width - 62) / 2, y: 47)
                .opacity(isSelected ? 0 : 1 - expansion.ramp(0, 0.3))
            fullName
                .frame(
                    width: expansion.openWidth - ConsoleRailLayout.width - 24,
                    height: ConsoleRailLayout.pitch, alignment: .leading)
                .offset(x: ConsoleRailLayout.width)
                .opacity(expansion.ramp(0.3, 0.9))
        }
        .frame(width: expansion.width, height: ConsoleRailLayout.pitch, alignment: .topLeading)
        .accessibilityShowsLargeContentViewer {
            Text(verbatim: name)
        }
    }

    private var fullName: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text(verbatim: name)
                    .font(.body.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isQuiet ? .secondary : .primary)
                if isPinned {
                    Image(systemName: "pin.fill")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                if let isCollapsed {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .animation(reduceMotion ? nil : .snappy) {
                            $0.rotationEffect(.degrees(isCollapsed ? -90 : 0))
                        }
                }
            }
            if let detail {
                Text(verbatim: detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .opacity(isDimmed ? 0.45 : 1)
    }
}

private struct ConsoleRailPinMark: View {
    let surface: ConsoleRailSurface?

    var body: some View {
        Image(systemName: "pin.fill")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: ConsoleRailIconSpot.pin.width, height: ConsoleRailIconSpot.pin.height)
            .background { surface?.clipShape(Circle()) }
            .offset(x: ConsoleRailIconSpot.pin.minX, y: ConsoleRailIconSpot.pin.minY)
            .accessibilityHidden(true)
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
    let isAutomatic: Bool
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
        .overlay(alignment: .bottomTrailing) {
            if isAutomatic {
                Image(systemName: "link")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(3)
                    .background(.thinMaterial, in: Circle())
                    .offset(x: 3, y: 3)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct ConsoleRailNewGroupIcon: View {
    private static let slot: CGFloat = 14
    private static let gap: CGFloat = 3.5

    var body: some View {
        VStack(spacing: Self.gap) {
            HStack(spacing: Self.gap) {
                emptySlot
                emptySlot
            }
            HStack(spacing: Self.gap) {
                emptySlot
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: Self.slot, height: Self.slot)
            }
        }
        .frame(width: 44, height: 44)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color(uiColor: .tertiaryLabel), lineWidth: 1.5)
        }
    }

    private var emptySlot: some View {
        RoundedRectangle(cornerRadius: Self.slot * 0.27, style: .continuous)
            .fill(ConsoleRepositoryColors.tile)
            .frame(width: Self.slot, height: Self.slot)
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
                        .frame(width: ConsoleRailLayout.width, height: 48)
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
        layout: ConsoleRailLayout, isOpen: Bool, browser: ConsoleWorkspaceBrowser
    ) -> Self {
        guard let entry = browser.entry(dragged) else { return .nothing }
        let current = browser.storedFolder(of: entry.id)?.id
        if let block = layout.block(at: y, isOpen: isOpen) {
            guard block.hostIDs == entry.machineHostIDs, !block.isAutomatic, block.id != current else {
                return .nothing
            }
            return .group(block.id)
        }
        switch layout.cell(at: y, isOpen: isOpen)?.item {
        case .newGroup:
            return .newGroup
        case .entry(let other, _):
            guard other.id != entry.id, other.machineHostIDs == entry.machineHostIDs else { return .nothing }
            return current == nil ? .entry(other.id) : .ungroup
        case nil where y >= layout.end.y(isOpen: isOpen) - 8:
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
    let expansion: ConsoleRailExpansion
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
        guard info.location.x <= expansion.width else { return dropExited(info: info) }
        let y = info.location.y
        let next = ConsoleRailDrop.resolve(
            dragged, at: y, layout: layout, isOpen: expansion.isOpen, browser: browser)
        if next != drop { drop = next }
        let nextEdge = y < visible.lowerBound + 36 ? -1 : y > visible.upperBound - 36 ? 1 : 0
        if nextEdge != edge { edge = nextEdge }
    }
}
