import SwiftUI
import HeelerCore
import HeelerDomain

/// Controls over an Agent or terminal. On a horizontal screen separate glass
/// pieces float over the terminal: Back at the leading end, the Agent's title
/// beside it, and at the far end a More menu that stays put. On an iPhone Duo
/// vertical bar, native toolbar items hold Back, the surface switch and More,
/// leaving only the optional title over the content.
///
/// Back is the way out of a detail pushed over the list, on an iPhone or in
/// a compact iPad window, which the edge swipe alone never showed (#396).
/// Beside an iPad's sidebar there is nothing to go back to, so the header
/// keeps only its menu.
///
/// The menu holds the screen's actions and the item that folds or unfolds
/// the header, each titled in one word. Actions are plain values rather than
/// views, so a screen can leave out the ones it cannot offer.
///
/// An Agent that has Chat also shows a button for the surface it is not
/// showing, Chat or its terminal, sharing the menu's capsule on a horizontal
/// header and joining the native side bar on iPhone Duo, so the other surface
/// stays one tap away while the title is folded.
///
/// Level with a horizontal detail column bar, the menu and surface button
/// move into it as `AgentDetailHeaderBarControls`: the bar sits above the
/// screen and takes every touch across its row, so controls drawn under it
/// could not be pressed.
struct AgentDetailHeader: View {
    static let controlSize: CGFloat = 44
    /// How much of the glass shows, the rest letting output through.
    static let glassOpacity: Double = 0.9
    /// Buttons sharing a capsule sit closer than standalone ones.
    static let capsuleButtonWidth: CGFloat = 36
    static let capsuleInset: CGFloat = (controlSize - capsuleButtonWidth) / 2

    /// Where the header's top edge sits. Beside an iPad's sidebar it lines
    /// up with the detail column's bar, level with the sidebar's buttons and
    /// Show Sidebar, even while output starts below the bar; elsewhere it
    /// rides just below the output's top. A bar's buttons fill a control's
    /// height from its top edge, with the bar's remaining height below
    /// them, so the header starts at that edge rather than centering.
    static func top(outputTop: CGFloat, barRow: NavigationBarBand?) -> CGFloat {
        guard let barRow, levelsWithBar(barRow) else { return outputTop + 4 }
        return barRow.top
    }

    /// Whether the header shares the bar's row, which then holds the
    /// header's trailing controls.
    static func levelsWithBar(_ barRow: NavigationBarBand?) -> Bool {
        guard let barRow else { return false }
        return barRow.bottom - barRow.top >= controlSize
    }

    let palette: TerminalThemePalette
    @Binding var isExpanded: Bool
    /// Nil where the detail stands beside the list rather than over it.
    let onBack: (() -> Void)?
    var backMenuAction: AgentDetailHeaderBackAction? = nil
    var actions: [AgentDetailHeaderAction] = []
    var agentActions: AgentComposerActions?
    /// Nil for a screen with one surface, such as a shell terminal.
    var surfaceSwitch: AgentDetailSurfaceSwitch?
    /// Nil for a screen that names nothing, such as a shell terminal.
    var title: AgentDetailHeaderTitle?
    /// Temporarily replaces the task title and reveals it even while folded,
    /// without changing the user's expansion preference or the other controls.
    var status: AgentDetailHeaderStatus?
    var recoverStatus: (() -> Void)?
    /// Chat's confirmed model and effort sit beside the launch folder.
    var sessionSettings: AgentSessionSettings?
    /// The whole title opens the native model menu when switching is supported.
    var sessionControls: AgentSessionControls?
    /// Where this header's actions live. A horizontal bar keeps their room
    /// clear so the expanded title stays centred. A vertical bar stands
    /// outside the content, so the title keeps room only for the sidebar
    /// toggle, which stays in the top bar's row while the sidebar is hidden.
    var controlPlacement = AgentDetailHeaderControlPlacement.floating
    var holdsControlRoom = false

    @State private var trailingWidth: CGFloat = 0
    @State private var trailingSafeInset: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.showsDetailSidebarToggle) private var showsSidebarToggle

    /// Both side slots are this wide while expanded, so the title sits at the
    /// header's centre rather than between controls of different widths.
    private var slotWidth: CGFloat {
        if holdsControlRoom || controlPlacement == .verticalToolbar {
            return Self.sharedCapsuleWidth
        }
        return controlPlacement == .horizontalToolbar
            ? barControlsWidth : max(trailingWidth, Self.controlSize)
    }

    static let sharedCapsuleWidth = capsuleWidth(buttons: 2)

    static func capsuleWidth(buttons: Int) -> CGFloat {
        buttons > 1 ? CGFloat(buttons) * capsuleButtonWidth + 2 * capsuleInset : controlSize
    }

    private var leadingSlotWidth: CGFloat { min(slotWidth, Self.sharedCapsuleWidth) }

    /// As wide as `AgentDetailHeaderTrailingControls` draws in the bar.
    private var barControlsWidth: CGFloat {
        Self.capsuleWidth(
            buttons: 1 + (surfaceSwitch == nil ? 0 : 1) + actions.count(where: \.showsInHeader))
    }

    private var showsTitle: Bool { isExpanded || status != nil }

    private var reservesSideSlots: Bool {
        controlPlacement != .verticalToolbar || showsSidebarToggle
    }

    private var trailingSlotWidth: CGFloat? {
        showsTitle && reservesSideSlots ? slotWidth : nil
    }

    var body: some View {
        let _ = PerfTrace.count("AgentDetailHeader.body")
        HStack(alignment: .top, spacing: 8) {
            leadingSlot
            if showsTitle, let title {
                titlePill(title)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
            } else {
                Spacer(minLength: 0)
            }
            trailingControls
                .frame(width: trailingSlotWidth, alignment: .trailing)
        }
        .animation(reduceMotion ? nil : .snappy, value: reservesSideSlots)
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.trailing } action: {
            trailingSafeInset = $0
        }
        .padding(.leading, trailingSafeInset)
        .foregroundStyle(palette.foreground)
        .agentCloseConfirmation(
            controlPlacement == .verticalToolbar ? agentActions?.closeConfirmation : nil)
        .headerActionConfirmation(
            controlPlacement == .verticalToolbar ? actions.lazy.compactMap(\.confirmation).first : nil)
    }

    @ViewBuilder
    private var leadingSlot: some View {
        if controlPlacement != .verticalToolbar, isExpanded, let onBack {
            AgentDetailHeaderButton(title: "Back", systemImage: "chevron.left", action: onBack)
                .headerGlass(in: .circle)
                .frame(width: leadingSlotWidth, alignment: .leading)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
        } else if trailingSlotWidth != nil {
            Color.clear.frame(width: leadingSlotWidth)
        }
    }

    private var resolvedBackMenuAction: AgentDetailHeaderBackAction? {
        if let backMenuAction { return backMenuAction }
        guard let onBack else { return nil }
        return AgentDetailHeaderBackAction(
            title: String(localized: "Back to Console"),
            perform: onBack)
    }

    @ViewBuilder
    private var trailingControls: some View {
        switch controlPlacement {
        case .horizontalToolbar, .verticalToolbar:
            if let trailingSlotWidth {
                Color.clear.frame(width: trailingSlotWidth, height: Self.controlSize)
            }
        case .floating where holdsControlRoom:
            Color.clear.frame(width: slotWidth, height: Self.controlSize)
        case .floating:
            AgentDetailHeaderTrailingControls(
                palette: palette, isExpanded: $isExpanded, actions: actions,
                agentActions: agentActions, surfaceSwitch: surfaceSwitch,
                backAction: resolvedBackMenuAction)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
                trailingWidth = $0
            }
        }
    }

    @ViewBuilder
    private func titlePill(_ title: AgentDetailHeaderTitle) -> some View {
        let modelChoices = (sessionControls?.modelChoices ?? []).map {
            HeaderMenuChoice(id: $0.id, title: $0.title)
        }
        let effortChoices = sessionControls?.effortChoices ?? []
        let selectedModelID = sessionControls.flatMap { controls in
            controls.modelChoices.first { controls.modelMatches(sessionSettings?.model, $0.id) }?.id
        } ?? ""
        let selectedEffort = sessionSettings?.effort ?? ""
        let offersModelMenu = !modelChoices.isEmpty
        let isDisabled = !(sessionControls?.isModelControlsEnabled ?? false) || status != nil
        let menuKey = TitlePillMenuContentKey(
            recovery: recoverStatus == nil ? nil : status?.recovery,
            hasMenu: offersModelMenu,
            isDisabled: isDisabled,
            modelChoices: modelChoices,
            effortChoices: effortChoices,
            selectedModelID: selectedModelID,
            selectedEffort: selectedEffort)
        let labelSnapshot = TitlePillLabelSnapshot(
            title: title,
            status: status,
            model: sessionSettings?.model,
            effort: sessionSettings?.effort,
            modelLine: sessionSettings?.modelLine,
            hasQueuedModelOrEffort: sessionControls?.hasQueuedModelOrEffort ?? false,
            offersModelMenu: offersModelMenu,
            foregroundColor: palette.foreground)
        let controls = sessionControls
        let recover = recoverStatus
        TitlePillHost(
            labelSnapshot: labelSnapshot,
            menuKey: menuKey,
            setModel: { controls?.setModel($0) },
            setEffort: { controls?.setEffort($0) },
            recover: { recover?() })
    }
}

struct AgentDetailHeaderStatus: Equatable, Sendable {
    enum Detail: Equatable, Sendable {
        case text(String)
        case retryCountdown(nextAttempt: Date?)
    }

    struct Recovery: Equatable, Sendable {
        var explanation: String
        var actionTitle: String
    }

    var title: String
    var systemImage: String?
    var detail: Detail?
    var recovery: Recovery?
}

private struct HeaderMenuChoice: Equatable, Sendable {
    var id: String
    var title: String
}

private struct TitlePillMenuContentKey: Equatable, Sendable {
    var recovery: AgentDetailHeaderStatus.Recovery?
    var hasMenu: Bool
    var isDisabled: Bool
    var modelChoices: [HeaderMenuChoice]
    var effortChoices: [String]
    var selectedModelID: String
    var selectedEffort: String
}

private struct TitlePillLabelSnapshot: Equatable, Sendable {
    var title: AgentDetailHeaderTitle
    var status: AgentDetailHeaderStatus?
    var model: String?
    var effort: String?
    var modelLine: String?
    var hasQueuedModelOrEffort: Bool
    var offersModelMenu: Bool
    var foregroundColor: Color
}

@MainActor
@Observable
private final class TitlePillLabelBox {
    var snapshot: TitlePillLabelSnapshot

    init(snapshot: TitlePillLabelSnapshot) {
        self.snapshot = snapshot
    }
}

@MainActor
private final class TitlePillActionBox {
    var setModel: @MainActor (String) -> Void
    var setEffort: @MainActor (String) -> Void
    var recover: @MainActor () -> Void

    init(
        setModel: @escaping @MainActor (String) -> Void,
        setEffort: @escaping @MainActor (String) -> Void,
        recover: @escaping @MainActor () -> Void
    ) {
        self.setModel = setModel
        self.setEffort = setEffort
        self.recover = recover
    }
}

private struct TitlePillHost: View {
    let labelSnapshot: TitlePillLabelSnapshot
    let menuKey: TitlePillMenuContentKey
    let setModel: @MainActor (String) -> Void
    let setEffort: @MainActor (String) -> Void
    let recover: @MainActor () -> Void

    @State private var labelBox: TitlePillLabelBox
    @State private var actionBox: TitlePillActionBox

    init(
        labelSnapshot: TitlePillLabelSnapshot,
        menuKey: TitlePillMenuContentKey,
        setModel: @escaping @MainActor (String) -> Void,
        setEffort: @escaping @MainActor (String) -> Void,
        recover: @escaping @MainActor () -> Void
    ) {
        self.labelSnapshot = labelSnapshot
        self.menuKey = menuKey
        self.setModel = setModel
        self.setEffort = setEffort
        self.recover = recover
        _labelBox = State(initialValue: TitlePillLabelBox(snapshot: labelSnapshot))
        _actionBox = State(
            initialValue: TitlePillActionBox(setModel: setModel, setEffort: setEffort, recover: recover))
    }

    var body: some View {
        let _ = actionBox.setModel = setModel
        let _ = actionBox.setEffort = setEffort
        let _ = actionBox.recover = recover
        let mark = AgentKindMark(kind: labelSnapshot.title.kind)
        let primary = labelSnapshot.status?.title ?? labelSnapshot.title.title
        let statusDetail: String? =
            if case .text(let detail)? = labelSnapshot.status?.detail { detail } else { nil }
        let subtitleParts = (statusDetail ?? labelSnapshot.title.connection).map { [$0] } ?? [
            mark.artwork == nil ? mark.label : nil,
            labelSnapshot.title.folder,
            labelSnapshot.modelLine,
            labelSnapshot.title.sessionID.map { "#\($0)" },
        ].compactMap { $0 }
        let largeContentText = subtitleParts.isEmpty
            ? primary : "\(primary)\n\(subtitleParts.joined(separator: " · "))"

        KeyedContent(key: menuKey) {
            TitlePillMenuBody(menuKey: menuKey, labelBox: labelBox, actionBox: actionBox)
        }
        .equatable()
        .modifier(TitlePillMenuAccessibility(
            isEnabled: menuKey.hasMenu && menuKey.recovery == nil,
            modelLine: labelSnapshot.modelLine,
            titleText: labelSnapshot.title.title))
        .accessibilityShowsLargeContentViewer {
            if let artwork = mark.artwork {
                Label {
                    Text(verbatim: largeContentText)
                } icon: {
                    Image(artwork.template)
                        .renderingMode(.template)
                }
            } else {
                Text(verbatim: largeContentText)
            }
        }
        .onChange(of: labelSnapshot) { _, next in
            labelBox.snapshot = next
        }
    }
}

private struct TitlePillMenuAccessibility: ViewModifier {
    let isEnabled: Bool
    let modelLine: String?
    let titleText: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .accessibilityLabel("Agent settings")
                .accessibilityValue(modelLine ?? String(localized: "Model"))
                .accessibilityHint("Select model and effort for \(titleText)")
                .accessibilityIdentifier("agent-header-model")
        } else {
            content
        }
    }
}

private struct TitlePillMenuBody: View {
    let menuKey: TitlePillMenuContentKey
    let labelBox: TitlePillLabelBox
    let actionBox: TitlePillActionBox

    var body: some View {
        if let recovery = menuKey.recovery {
            Menu {
                Section(recovery.explanation) {
                    Button(recovery.actionTitle, systemImage: "arrow.clockwise") { actionBox.recover() }
                }
            } label: {
                TitlePillLabelView(box: labelBox)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("agent-header-status")
        } else if menuKey.hasMenu {
            Menu {
                Menu("Model", systemImage: "cpu") {
                    Picker("Model", selection: Binding(
                        get: { menuKey.selectedModelID },
                        set: { actionBox.setModel($0) })
                    ) {
                        ForEach(menuKey.modelChoices, id: \.id) { choice in
                            Text(choice.title).tag(choice.id)
                        }
                    }
                    .labelsHidden()
                    .disabled(menuKey.isDisabled)
                }
                if !menuKey.effortChoices.isEmpty {
                    Menu("Effort", systemImage: "gauge.with.needle") {
                        Picker("Effort", selection: Binding(
                            get: { menuKey.selectedEffort },
                            set: { actionBox.setEffort($0) })
                        ) {
                            ForEach(menuKey.effortChoices, id: \.self) { level in
                                Text(level).tag(level)
                            }
                        }
                        .labelsHidden()
                        .disabled(menuKey.isDisabled)
                    }
                }
            } label: {
                TitlePillLabelView(box: labelBox)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .menuOrder(.fixed)
        } else {
            TitlePillLabelView(box: labelBox)
        }
    }
}

private struct TitlePillLabelView: View {
    let box: TitlePillLabelBox

    var body: some View {
        let snapshot = box.snapshot
        let title = snapshot.title
        let mark = AgentKindMark(kind: title.kind)
        let markSize: CGFloat = mark.artwork == AgentKindMark.artwork(for: .claude) ? 18 : 12
        let hasModel = !(snapshot.model ?? "").isEmpty
        let hasSessionID = title.sessionID != nil
        return VStack(spacing: 1) {
            HStack(spacing: 6) {
                if let status = snapshot.status {
                    if let systemImage = status.systemImage {
                        Image(systemName: systemImage)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(snapshot.foregroundColor.opacity(0.6))
                            .accessibilityHidden(true)
                    } else {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(snapshot.foregroundColor)
                            .accessibilityHidden(true)
                    }
                }
                Text(snapshot.status?.title ?? title.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(snapshot.foregroundColor)
                    .lineLimit(1)
            }
            Group {
                if let detail = snapshot.status?.detail {
                    switch detail {
                    case .text(let text): Text(verbatim: text)
                    case .retryCountdown(let nextAttempt): ChatRetryCountdown(nextAttempt: nextAttempt)
                    }
                } else if let connection = title.connection {
                    HStack(spacing: 4) {
                        Image(systemName: "desktopcomputer")
                            .accessibilityHidden(true)
                        Text(verbatim: connection)
                    }
                } else if title.folder != nil && (hasModel || hasSessionID) {
                    ViewThatFits(in: .horizontal) {
                        subtitleRow(
                            snapshot, mark: mark, markSize: markSize, includeFolder: true)
                        subtitleRow(
                            snapshot, mark: mark, markSize: markSize, includeFolder: false)
                    }
                } else {
                    subtitleRow(
                        snapshot, mark: mark, markSize: markSize, includeFolder: true)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(snapshot.foregroundColor.opacity(0.6))
            .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: AgentDetailHeader.controlSize, maxHeight: AgentDetailHeader.controlSize)
        .headerGlass(in: .capsule)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func subtitleRow(
        _ snapshot: TitlePillLabelSnapshot, mark: AgentKindMark, markSize: CGFloat,
        includeFolder: Bool
    ) -> some View {
        let title = snapshot.title
        return HStack(spacing: 4) {
            Group {
                if let artwork = mark.artwork {
                    Image(artwork.template)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                } else {
                    Text(verbatim: mark.monogram)
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                }
            }
            .frame(width: markSize, height: markSize)
            .frame(height: 12)
            .accessibilityHidden(true)
            let shownFolder = includeFolder ? title.folder : nil
            if let folder = shownFolder {
                Text(verbatim: "·")
                    .fixedSize()
                    .accessibilityHidden(true)
                Image(systemName: "folder")
                    .accessibilityHidden(true)
                Text(verbatim: folder)
                    .truncationMode(.middle)
            }
            if let rawModel = snapshot.model, !rawModel.isEmpty {
                Text(verbatim: "·")
                    .fixedSize()
                    .accessibilityHidden(true)
                if snapshot.hasQueuedModelOrEffort {
                    Image(systemName: "clock")
                        .font(.system(size: 10))
                        .accessibilityHidden(true)
                }
                Text(verbatim: AgentSessionSettings.modelTitle(rawModel))
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if let effort = snapshot.effort, !effort.isEmpty {
                    Text(verbatim: "·")
                        .fixedSize()
                        .accessibilityHidden(true)
                    Text(verbatim: effort)
                        .layoutPriority(2)
                }
            } else if snapshot.offersModelMenu {
                Text(verbatim: "·")
                    .fixedSize()
                    .accessibilityHidden(true)
                if snapshot.hasQueuedModelOrEffort {
                    Image(systemName: "clock")
                        .font(.system(size: 10))
                        .accessibilityHidden(true)
                }
                if let effort = snapshot.effort, !effort.isEmpty {
                    Text(verbatim: effort)
                        .fixedSize()
                        .layoutPriority(2)
                } else {
                    Text("Model")
                        .fixedSize()
                        .layoutPriority(2)
                }
            }
            if let sessionID = title.sessionID {
                Text(verbatim: "·")
                    .fixedSize()
                    .accessibilityHidden(true)
                Text(verbatim: "#\(sessionID)")
                    .truncationMode(.middle)
                    .layoutPriority(1)
                    .accessibilityLabel(Text("session \(sessionID)"))
            }
        }
    }
}

/// Where the detail header's actions are drawn. Vertical wins when a regular
/// detail also has a measured horizontal bar: the system has already moved
/// that bar to the display's side.
enum AgentDetailHeaderControlPlacement: Equatable {
    case floating
    case horizontalToolbar
    case verticalToolbar

    init(headerSharesBar: Bool, usesVerticalToolbar: Bool) {
        if usesVerticalToolbar {
            self = .verticalToolbar
        } else if headerSharesBar {
            self = .horizontalToolbar
        } else {
            self = .floating
        }
    }
}

/// `AgentDetailHeader`'s trailing controls as an item of a horizontal detail
/// column bar, beside Show Sidebar. The item draws the header's own capsule,
/// so it keeps the floating header's size rather than the bar's wider item
/// spacing.
struct AgentDetailHeaderBarControls: ToolbarContent {
    let palette: TerminalThemePalette
    @Binding var isExpanded: Bool
    var actions: [AgentDetailHeaderAction] = []
    var agentActions: AgentComposerActions?
    var surfaceSwitch: AgentDetailSurfaceSwitch?
    var backAction: AgentDetailHeaderBackAction? = nil

    var body: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            AgentDetailHeaderTrailingControls(
                palette: palette, isExpanded: $isExpanded, actions: actions,
                agentActions: agentActions, surfaceSwitch: surfaceSwitch,
                backAction: backAction)
        }
        .toolbarItemBackground(.hidden)
    }
}

struct PaneLayoutGlyph: View {
    let layout: PaneLayoutThumbnail
    let tint: Color

    private static let size = CGSize(width: 22, height: 17)
    private static let gap: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(layout.tiles, id: \.paneID) { @Sendable tile in
                MainActorContent {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(tile.isCurrent ? AnyShapeStyle(tint) : AnyShapeStyle(.primary.opacity(0.3)))
                        .frame(
                            width: max(2, tile.frame.width * Self.size.width - 2 * Self.gap),
                            height: max(2, tile.frame.height * Self.size.height - 2 * Self.gap))
                        .offset(
                            x: tile.frame.minX * Self.size.width + Self.gap,
                            y: tile.frame.minY * Self.size.height + Self.gap)
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
    }
}

private struct PaneWaitingBadge: View {
    let count: Int

    var body: some View {
        Text(verbatim: count > 9 ? "9+" : "\(count)")
            .font(.system(size: 9, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 3)
            .frame(minWidth: 14, minHeight: 14)
            .background(.blue, in: .capsule)
    }
}

struct AgentDetailHeaderTrailingControls: View {
    let palette: TerminalThemePalette
    @Binding var isExpanded: Bool
    let actions: [AgentDetailHeaderAction]
    var agentActions: AgentComposerActions?
    let surfaceSwitch: AgentDetailSurfaceSwitch?
    var backAction: AgentDetailHeaderBackAction? = nil

    @State private var menuPerformers = AgentDetailHeaderMenuPerformers()

    static let glyphFont = Font.system(size: 17)

    var body: some View {
        let shownActions = actions.filter(\.showsInHeader)
        if surfaceSwitch != nil || !shownActions.isEmpty {
            HStack(spacing: 0) {
                ForEach(shownActions) { @Sendable action in
                    MainActorContent { headerButton(action) }
                }
                if let surfaceSwitch {
                    AgentDetailSurfaceButton(control: surfaceSwitch)
                        .frame(
                            width: AgentDetailHeader.capsuleButtonWidth,
                            height: AgentDetailHeader.controlSize)
                        .contentShape(.rect)
                        .buttonStyle(.plain)
                }
                moreMenu(width: AgentDetailHeader.capsuleButtonWidth)
            }
            .padding(.horizontal, AgentDetailHeader.capsuleInset)
            .fixedSize()
            .headerGlass(in: .capsule)
            .foregroundStyle(palette.foreground)
        } else {
            moreMenu(width: AgentDetailHeader.controlSize)
                .headerGlass(in: .circle)
        }
    }

    private func headerButton(_ action: AgentDetailHeaderAction) -> some View {
        Button(action: action.perform) {
            Group {
                if let layout = action.layout, !layout.tiles.isEmpty {
                    PaneLayoutGlyph(layout: layout, tint: palette.accent)
                } else {
                    Image(systemName: action.systemImage)
                        .font(Self.glyphFont)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let waiting = action.layout?.waitingCount, waiting > 0 {
                    PaneWaitingBadge(count: waiting)
                        .offset(x: 6, y: 6)
                }
            }
            .frame(
                width: AgentDetailHeader.capsuleButtonWidth,
                height: AgentDetailHeader.controlSize)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(action.isDisabled)
        .accessibilityLabel(action.title)
        .accessibilityValue(
            action.layout.map { $0.waitingCount > 0 ? String(localized: "\($0.waitingCount) waiting") : "" } ?? "")
        .accessibilityIdentifier("agent-header-\(action.id)")
    }

    private func moreMenu(width: CGFloat) -> some View {
        let actions = actions.filter { !$0.showsInHeader }
        let key = AgentDetailHeaderMoreMenuKey(
            snapshot: AgentDetailHeaderMenuSnapshot(
                backAction: backAction, actions: actions, agentActions: agentActions,
                isExpanded: isExpanded),
            foreground: palette.foreground,
            width: width)
        let performers = menuPerformers
        performers.update(
            backAction: backAction, actions: actions, agentActions: agentActions)
        let expansion = $isExpanded
        return KeyedContent(key: key) {
            Menu {
                AgentDetailHeaderMenuItems(
                    snapshot: key.snapshot, performers: performers, isExpanded: expansion)
            } label: {
                Image(systemName: "ellipsis")
                    .font(Self.glyphFont)
                    .foregroundStyle(key.foreground)
                    .frame(width: key.width, height: AgentDetailHeader.controlSize)
                    .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel("More")
        }
        .equatable()
        .agentCloseConfirmation(agentActions?.closeConfirmation)
        .headerActionConfirmation(actions.lazy.compactMap(\.confirmation).first)
    }
}

private struct AgentDetailHeaderMenuSnapshot: Equatable, Sendable {
    struct BackAction: Equatable, Sendable {
        let title: String
        let isDisabled: Bool
    }

    struct Action: Equatable, Sendable {
        let index: Int
        let id: String
        let systemImage: String
        let subtitle: String?
        let showsInRow: Bool
        let isInTerminalMenu: Bool
        let role: ButtonRole?
        let isDisabled: Bool
    }

    let backAction: BackAction?
    let actions: [Action]
    let agent: AgentActionMenuSnapshot?
    let isExpanded: Bool

    @MainActor
    init(
        backAction: AgentDetailHeaderBackAction?,
        actions: [AgentDetailHeaderAction],
        agentActions: AgentComposerActions?,
        isExpanded: Bool
    ) {
        self.backAction = backAction.map {
            BackAction(title: $0.title, isDisabled: $0.isDisabled)
        }
        self.actions = actions.enumerated().map { item in
            Action(
                index: item.offset,
                id: item.element.id,
                systemImage: item.element.systemImage,
                subtitle: item.element.subtitle,
                showsInRow: item.element.showsInRow,
                isInTerminalMenu: item.element.isInTerminalMenu,
                role: item.element.role,
                isDisabled: item.element.isDisabled)
        }
        agent = agentActions.map {
            AgentActionMenuSnapshot(
                actions: $0,
                sections: AgentActionMenuPolicy.headerAgentSections)
        }
        self.isExpanded = isExpanded
    }
}

private struct AgentDetailHeaderMoreMenuKey: Equatable, Sendable {
    let snapshot: AgentDetailHeaderMenuSnapshot
    let foreground: Color
    let width: CGFloat
}

@MainActor
private final class AgentDetailHeaderMenuPerformers {
    let agent = AgentActionMenuDispatcher()
    private var actions: [AgentDetailHeaderAction] = []
    private var backAction: AgentDetailHeaderBackAction?

    func update(
        backAction: AgentDetailHeaderBackAction?,
        actions: [AgentDetailHeaderAction],
        agentActions: AgentComposerActions?
    ) {
        self.backAction = backAction
        self.actions = actions
        agent.update(actions: agentActions)
    }

    func performBack() {
        backAction?.perform()
    }

    func title(of entry: AgentDetailHeaderMenuSnapshot.Action) -> LocalizedStringKey? {
        action(for: entry)?.title
    }

    func perform(_ entry: AgentDetailHeaderMenuSnapshot.Action) {
        action(for: entry)?.perform()
    }

    private func action(for entry: AgentDetailHeaderMenuSnapshot.Action) -> AgentDetailHeaderAction? {
        guard actions.indices.contains(entry.index), actions[entry.index].id == entry.id else { return nil }
        return actions[entry.index]
    }
}

/// The one-tap swap to the Agent surface not showing. Its Label gives a
/// native toolbar both a symbol and the title it needs for expanded forms;
/// the horizontal custom capsule applies its own frame and plain style.
private struct AgentDetailSurfaceButton: View {
    let control: AgentDetailSurfaceSwitch

    var body: some View {
        let target = control.other
        Button {
            control.select(target)
        } label: {
            Label {
                Text(target.showTitle)
            } icon: {
                AgentDetailSurfaceGlyph(glyph: target.showGlyph)
            }
            .labelStyle(.iconOnly)
        }
        .accessibilityHint(target.showAccessibilityHint)
    }
}

/// A surface's existing symbol, shared by the custom horizontal capsule and
/// the native vertical toolbar item.
private struct AgentDetailSurfaceGlyph: View {
    let glyph: AgentGlyph

    @ViewBuilder
    var body: some View {
        switch glyph {
        case .symbol(let name):
            Image(systemName: name)
                .font(AgentDetailHeaderTrailingControls.glyphFont)
        case .codeBubble:
            // Flattened because a native toolbar extracts a Label's symbol
            // representation and would discard an overlay on an SF Symbol.
            Image(uiImage: CodeBubbleGlyph.image(pointSize: 17))
        }
    }
}

/// The More menu's items: the screen's actions, then the item that folds
/// or unfolds the header.
private struct AgentDetailHeaderMenuItems: View {
    let snapshot: AgentDetailHeaderMenuSnapshot
    let performers: AgentDetailHeaderMenuPerformers
    @Binding var isExpanded: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let rowActions = snapshot.actions.filter(\.showsInRow)
        if !rowActions.isEmpty {
            ControlGroup {
                ForEach(rowActions, id: \.index) { @Sendable entry in
                    MainActorContent { AgentDetailHeaderMenuButton(entry: entry, performers: performers) }
                }
            }
        }
        if let backAction = snapshot.backAction {
            Button {
                performers.performBack()
            } label: {
                Label(backAction.title, systemImage: "chevron.left")
            }
            .disabled(backAction.isDisabled)
        }
        ForEach(snapshot.actions.filter { !$0.showsInRow && !$0.isInTerminalMenu }, id: \.index) { @Sendable entry in
            MainActorContent { AgentDetailHeaderMenuButton(entry: entry, performers: performers) }
        }
        let terminalActions = snapshot.actions.filter(\.isInTerminalMenu)
        if !terminalActions.isEmpty {
            Menu {
                ForEach(terminalActions, id: \.index) { @Sendable entry in
                    MainActorContent { AgentDetailHeaderMenuButton(entry: entry, performers: performers) }
                }
            } label: {
                Label("Terminal", systemImage: "ellipsis.circle")
            }
        }
        if let agent = snapshot.agent, !agent.groups.isEmpty {
            Menu {
                AgentActionMenuContent(snapshot: agent, dispatcher: performers.agent)
            } label: {
                Label("Agent", systemImage: "ellipsis.circle")
            }
        }
        Button(
            snapshot.isExpanded ? "Collapse" : "Expand",
            systemImage: snapshot.isExpanded
                ? "menubar.arrow.up.rectangle" : "inset.filled.topthird.rectangle"
        ) {
            withAnimation(reduceMotion ? nil : .snappy) {
                isExpanded = !snapshot.isExpanded
            }
        }
    }
}

private struct AgentDetailHeaderMenuButton: View {
    let entry: AgentDetailHeaderMenuSnapshot.Action
    let performers: AgentDetailHeaderMenuPerformers

    var body: some View {
        if let title = performers.title(of: entry) {
            Button(role: entry.role) {
                performers.perform(entry)
            } label: {
                Label(title, systemImage: entry.systemImage)
                if let subtitle = entry.subtitle {
                    Text(verbatim: subtitle)
                }
            }
            .disabled(entry.isDisabled)
        }
    }
}

#if compiler(>=6.4)
@available(iOS 27.1, *)
private struct AgentDetailHeaderVerticalBarControls: ToolbarContent {
    @Binding var isExpanded: Bool
    let actions: [AgentDetailHeaderAction]
    let agentActions: AgentComposerActions?
    let surfaceSwitch: AgentDetailSurfaceSwitch?
    let onBack: (() -> Void)?

    var body: some ToolbarContent {
        if let onBack {
            ToolbarItem(placement: .cancellationAction) {
                Button("Back", systemImage: "chevron.left", action: onBack)
            }
            .visibilityPriority(.high)
        }
        if let surfaceSwitch {
            ToolbarItem(placement: .primaryAction) {
                AgentDetailSurfaceButton(control: surfaceSwitch)
            }
            // The code bubble is a small custom symbol which supports the
            // vertical representation even though SwiftUI cannot infer it.
            .axisBehavior(.verticalPreferred)
            .visibilityPriority(.high)
        }
        ToolbarOverflowMenu {
            AgentDetailHeaderOverflowItems(
                actions: actions, agentActions: agentActions, isExpanded: $isExpanded)
        }
    }
}

private struct AgentDetailHeaderOverflowItems: View {
    let actions: [AgentDetailHeaderAction]
    let agentActions: AgentComposerActions?
    @Binding var isExpanded: Bool

    @State private var performers = AgentDetailHeaderMenuPerformers()

    var body: some View {
        let _ = performers.update(backAction: nil, actions: actions, agentActions: agentActions)
        AgentDetailHeaderMenuItems(
            snapshot: AgentDetailHeaderMenuSnapshot(
                backAction: nil, actions: actions, agentActions: agentActions,
                isExpanded: isExpanded),
            performers: performers,
            isExpanded: $isExpanded)
    }
}
#endif

/// The task title and launch folder; Chat adds its live model separately.
struct AgentDetailHeaderTitle: Equatable, Sendable {
    let title: String
    let kind: String
    let directory: String?
    var connection: String?
    var sessionID: String?

    var folder: String? { directory.map(RemoteHostPath.lastComponent(of:)) }
}

extension AgentDetailHeaderTitle {
    /// The task title as the Console list shows it, the harness's kind for
    /// its mark, and the directory its program runs in (`agent.cwd`). Keep
    /// the home folder's name rather than shortening it to `~`.
    init(_ agent: ConsoleAgent, sessionID: String? = nil) {
        self.init(
            title: AgentTerminalDisplayTitle.title(for: agent),
            kind: agent.agent.kind,
            directory: agent.agent.cwd.isEmpty ? nil : agent.agent.cwd,
            sessionID: sessionID?.isEmpty == false ? sessionID : nil)
    }

    init(hostName: String, serverKind: ServerKind?) {
        self.init(
            title: hostName, kind: "", directory: nil,
            connection: serverKind?.displayName ?? String(localized: "Host"))
    }
}

/// The surface an Agent detail shows, and how to swap it, for
/// `AgentDetailHeader`'s surface button. Main-actor isolated, and so
/// Sendable, for the same reason as `AgentDetailHeaderAction`.
@MainActor
struct AgentDetailSurfaceSwitch {
    let current: AgentDetailSurface
    let select: (AgentDetailSurface) -> Void

    /// The surface the header's button brings up.
    var other: AgentDetailSurface {
        switch current {
        case .chat: .terminal
        case .terminal: .chat
        }
    }
}

@MainActor
struct AgentDetailHeaderBackAction {
    let title: String
    var isDisabled = false
    let perform: () -> Void
}

@MainActor
struct AgentDetailHeaderAction: Identifiable {
    nonisolated let id: String
    let title: LocalizedStringKey
    let systemImage: String
    var subtitle: String?
    var showsInRow = false
    var showsInHeader = false
    var layout: PaneLayoutThumbnail?
    var isInTerminalMenu = false
    var role: ButtonRole?
    var isDisabled = false
    var confirmation: AgentDetailHeaderConfirmation?
    let perform: () -> Void
}

@MainActor
struct AgentDetailHeaderConfirmation {
    let title: LocalizedStringKey
    let confirmLabel: LocalizedStringKey
    let message: String
    let isPresented: Binding<Bool>
    let confirm: () -> Void
}

private extension View {
    @ViewBuilder
    func headerActionConfirmation(_ confirmation: AgentDetailHeaderConfirmation?) -> some View {
        if let confirmation {
            confirmationDialog(
                confirmation.title,
                isPresented: confirmation.isPresented,
                titleVisibility: .visible
            ) {
                Button(confirmation.confirmLabel, role: .destructive) { confirmation.confirm() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(confirmation.message)
            }
        } else {
            self
        }
    }
}

/// An icon button inside `AgentDetailHeader`. It has no surface of its own:
/// the header puts it on a glass circle.
struct AgentDetailHeaderButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: AgentDetailHeader.controlSize, height: AgentDetailHeader.controlSize)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

struct DetailHeaderNavigationBarStyle: Equatable {
    let visibility: Visibility
    let backgroundVisibility: Visibility
    let usesClearBackground: Bool

    static func resolve(
        placement: AgentDetailHeaderControlPlacement,
        usesLiquidGlassBars: Bool
    ) -> Self {
        if usesLiquidGlassBars {
            return Self(
                visibility: .visible,
                backgroundVisibility: .visible,
                usesClearBackground: true)
        }
        return Self(
            visibility: placement == .floating ? .hidden : .visible,
            backgroundVisibility: .hidden,
            usesClearBackground: false)
    }
}

extension View {
    @ViewBuilder
    func detailHeaderNavigationBar(
        _ placement: AgentDetailHeaderControlPlacement
    ) -> some View {
        let usesLiquidGlassBars: Bool = {
            if #available(iOS 26, *) {
                return true
            }
            return false
        }()
        let style = DetailHeaderNavigationBarStyle.resolve(
            placement: placement,
            usesLiquidGlassBars: usesLiquidGlassBars)
        if style.usesClearBackground {
            self
                .navigationBarBackButtonHidden(true)
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Color.clear, for: .navigationBar)
                .toolbarBackground(style.backgroundVisibility, for: .navigationBar)
                .toolbar(style.visibility, for: .navigationBar)
        } else {
            self
                .navigationBarBackButtonHidden(true)
                .navigationTitle("")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(style.backgroundVisibility, for: .navigationBar)
                .toolbar(style.visibility, for: .navigationBar)
        }
    }

    /// Puts `AgentDetailHeader`'s controls in their resolved bar. A horizontal
    /// bar keeps the existing custom capsule; a vertical bar uses native
    /// toolbar items and the system overflow menu.
    ///
    /// `onBack` puts Back in the bar as well, for a screen whose header
    /// leaves it out. On iPhone Duo the system draws the bar along the
    /// display's side, Back first, where the floating one would sit at the
    /// top across the screen from the bar.
    func detailHeaderBarControls(
        _ placement: AgentDetailHeaderControlPlacement,
        palette: TerminalThemePalette,
        isExpanded: Binding<Bool>,
        actions: [AgentDetailHeaderAction],
        agentActions: AgentComposerActions? = nil,
        surfaceSwitch: AgentDetailSurfaceSwitch? = nil,
        onBack: (() -> Void)? = nil,
        backMenuAction: AgentDetailHeaderBackAction? = nil
    ) -> some View {
        toolbar {
            #if compiler(>=6.4)
            if #available(iOS 27.1, *), placement == .verticalToolbar {
                AgentDetailHeaderVerticalBarControls(
                    isExpanded: isExpanded, actions: actions, agentActions: agentActions,
                    surfaceSwitch: surfaceSwitch, onBack: onBack)
            } else if placement == .horizontalToolbar {
                AgentDetailHeaderBarControls(
                    palette: palette, isExpanded: isExpanded, actions: actions,
                    agentActions: agentActions, surfaceSwitch: surfaceSwitch,
                    backAction: backMenuAction)
            }
            #else
            if placement == .horizontalToolbar {
                AgentDetailHeaderBarControls(
                    palette: palette, isExpanded: isExpanded, actions: actions,
                    agentActions: agentActions, surfaceSwitch: surfaceSwitch,
                    backAction: backMenuAction)
            }
            #endif
        }
    }

    /// Agent and terminal details are task-oriented: when their native side
    /// controls compete with tabs, keep the controls and compact the tabs.
    @ViewBuilder
    func prioritizesVerticalDetailToolbar() -> some View {
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            toolbarVerticalCompressionBehavior(.prefersToolbarItems)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Publishes `usesVerticalToolbar` for the screens below, from the
    /// system's vertical bar edge where the SDK and system have one. Behind
    /// a compiler check so Xcode 26 still builds it.
    @ViewBuilder
    func readsVerticalToolbar() -> some View {
        #if compiler(>=6.4)
        if #available(iOS 27.1, *) {
            modifier(VerticalToolbarReader())
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Liquid Glass where the system has it, a blur before that. The glass
    /// sits behind the icons at part strength, so the output under the
    /// buttons still shows through while the icons stay solid. Chat's
    /// floating buttons share it at their own strength.
    func headerGlass(
        in shape: some Shape, opacity: Double = AgentDetailHeader.glassOpacity
    ) -> some View {
        background {
            Group {
                if #available(iOS 26, *) {
                    Color.clear.glassEffect(.regular, in: shape)
                } else {
                    shape.fill(.ultraThinMaterial)
                }
            }
            .opacity(opacity)
        }
        .contentShape(shape)
    }
}

extension EnvironmentValues {
    /// Whether the system draws this screen's bars along the display's side,
    /// as iPhone Duo does on its outer display and on its inner one in
    /// landscape. A detail's Back, surface switch and More controls then move
    /// from its floating header into the bar.
    @Entry var usesVerticalToolbar = false
}

#if compiler(>=6.4)
@available(iOS 27.1, *)
private struct VerticalToolbarReader: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    func body(content: Content) -> some View {
        content.environment(\.usesVerticalToolbar, toolbarVerticalEdge != nil)
    }
}
#endif
