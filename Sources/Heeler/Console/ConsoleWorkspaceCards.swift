import SwiftUI
import UIKit
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

/// The Agents list's By Workspace cards: an inset grouped list, one section
/// per card, as the Terminals list's By Workspace cards. The list keeps the
/// other presentations' page, so the cards take a quiet gray.
enum ConsoleWorkspaceCardMetrics {
    /// From the card's edge to its icons.
    static let padding: CGFloat = 16
    /// From the list edge to the card when a plain list draws cards itself
    /// (`By Host & Workspace`), matching `TerminalCardRow.margin`.
    static let margin: CGFloat = 16
    /// Continuous corner radius of a plain-list card slice.
    static let cornerRadius: CGFloat = 20
    /// Vertical gap outside each end of a plain-list card (`6 + 6 == gap`).
    static let cardVerticalInset: CGFloat = 6
    /// More room at a card's rounded ends, so the content there clears
    /// the corners' curve.
    static let endPadding: CGFloat = 8
    /// The icon column at the default text size, as wide as its Agents'
    /// avatars; it grows with the text.
    static let iconWidth: CGFloat = 28
    static let iconSpacing: CGFloat = 12
    /// Between cards.
    static let gap: CGFloat = 12

    /// A quiet gray card on the list's own background. Beside the sidebar's
    /// glass, the Terminals cards' fill.
    static func fill(inSidebar: Bool) -> Color {
        inSidebar ? ListCard.fill(inSidebar: true) : Color(uiColor: .secondarySystemBackground)
    }
}

extension EnvironmentValues {
    /// The shortest row of the list the cards sit in, which a card's rows
    /// keep themselves (see `ConsoleWorkspaceCardRow`).
    @Entry var workspaceCardMinRowHeight: CGFloat = 44
}

/// The icon column's width, scaled with the text it sits beside, and the
/// gap after it. A view without its own initializer holds it in an
/// internal property: with Xcode 26's Swift, a private one makes the view's
/// memberwise initializer private.
struct CardIconWidth: DynamicProperty {
    @ScaledMetric(relativeTo: .subheadline) private var iconWidth = ConsoleWorkspaceCardMetrics.iconWidth

    var value: CGFloat { iconWidth }

    var spacing: CGFloat { ConsoleWorkspaceCardMetrics.iconSpacing }

    /// From the card's edge to its text, past the icon column.
    var textInset: CGFloat { ConsoleWorkspaceCardMetrics.padding + value + spacing }
}

/// One row of a card. The list rounds the card's ends and clips a swiped
/// row to them; the row draws the card's fill, the selection beside the
/// sidebar, and its rule above.
struct ConsoleWorkspaceCardRow: ViewModifier {
    enum Indent {
        /// The row starts at the icon column.
        case icon
        /// The row starts at the text column, as a collapsed card's summary
        /// does; Agent rows start at the icon column, which holds their mark.
        case text
    }

    let placed: ConsoleWorkspaceCard.Placed
    let indent: Indent
    let top: CGFloat
    let bottom: CGFloat
    var isSelected = false
    /// Whether the row is at least the list's shortest row, centered in it
    /// as the list would center it; a summary fits its content instead.
    var fillsShortestRow = true
    /// True inside a plain list (`By Host & Workspace`), where each row draws
    /// its own rounded card slice so Host headers can pin above it.
    var drawsOwnCard = false
    private var iconWidth = CardIconWidth()
    @Environment(\.displayScale) private var displayScale
    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @Environment(\.workspaceCardMinRowHeight) private var minRowHeight

    init(
        placed: ConsoleWorkspaceCard.Placed, indent: Indent, top: CGFloat, bottom: CGFloat,
        isSelected: Bool = false, fillsShortestRow: Bool = true, drawsOwnCard: Bool = false
    ) {
        self.placed = placed
        self.indent = indent
        self.top = top
        self.bottom = bottom
        self.isSelected = isSelected
        self.fillsShortestRow = fillsShortestRow
        self.drawsOwnCard = drawsOwnCard
    }

    private typealias Metrics = ConsoleWorkspaceCardMetrics

    func body(content: Content) -> some View {
        let topOuter: CGFloat = drawsOwnCard && placed.isFirst ? Metrics.cardVerticalInset : 0
        let bottomOuter: CGFloat = drawsOwnCard && placed.isLast ? Metrics.cardVerticalInset : 0
        let sideMargin: CGFloat = drawsOwnCard ? Metrics.margin : 0
        content
            .frame(minHeight: fillsShortestRow ? max(0, minRowHeight - top - bottom) : nil)
            // A card's ends in the row rather than its insets, which the
            // list applies only after a fold animates.
            .padding(.top, placed.isFirst ? Metrics.endPadding : 0)
            .padding(.bottom, padsBottom ? Metrics.endPadding : 0)
            .listRowInsets(
                EdgeInsets(
                    top: top + topOuter,
                    leading: sideMargin + (indent == .text ? iconWidth.textInset : Metrics.padding),
                    bottom: bottom + bottomOuter,
                    trailing: sideMargin + Metrics.padding))
            .listRowSeparator(.hidden)
            // A row opens its Agent; only a header's fold button points.
            .navigationLinkIndicatorVisibility(.hidden)
            .listRowBackground(rowBackground(topOuter: topOuter, bottomOuter: bottomOuter))
    }

    @ViewBuilder
    private func rowBackground(topOuter: CGFloat, bottomOuter: CGFloat) -> some View {
        if drawsOwnCard {
            let topRadius: CGFloat = placed.isFirst ? Metrics.cornerRadius : 0
            let bottomRadius: CGFloat = placed.isLast ? Metrics.cornerRadius : 0
            let slice = UnevenRoundedRectangle(
                topLeadingRadius: topRadius, bottomLeadingRadius: bottomRadius,
                bottomTrailingRadius: bottomRadius, topTrailingRadius: topRadius,
                style: .continuous)
            slice
                .fill(Metrics.fill(inSidebar: isSidebarColumn))
                .background { if isSidebarColumn { ListRowFocusHalo(shape: slice) } }
                .overlay {
                    if isSidebarColumn && isSelected {
                        slice.fill(ConsoleRowSelection.fill)
                    }
                }
                .overlay(alignment: .top) { rule }
                .padding(
                    EdgeInsets(
                        top: topOuter, leading: Metrics.margin,
                        bottom: bottomOuter, trailing: Metrics.margin))
        } else {
            Metrics.fill(inSidebar: isSidebarColumn)
                // The selection shows only beside the sidebar, where
                // the detail stays on stage; see `ConsoleRowSelection`.
                .overlay(isSidebarColumn && isSelected ? ConsoleRowSelection.fill : Color.clear)
                .overlay(alignment: .top) { rule }
                .background { if isSidebarColumn { ListRowCellFocusHalo() } }
        }
    }

    /// A card's last row, unless it is a header: a card's header ends it
    /// only while folded with nothing to summarize, a worktree's only
    /// while that worktree is folded, and room either gained then would
    /// move it as it folds. Each sits clear of the corners as it is.
    private var padsBottom: Bool {
        switch placed.row {
        case .header, .checkout: false
        case .summary, .agent: placed.isLast
        }
    }

    @ViewBuilder
    private var rule: some View {
        if placed.rule == .full {
            Rectangle()
                .fill(Color(uiColor: .separator))
                .frame(height: 1 / displayScale)
        }
    }
}

struct ConsoleFoldReveal: ViewModifier {
    let isLeaving: Bool
    let isRevealing: Bool
    let delay: Double
    @State private var isPlaced = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isHidden = isRevealing && !isPlaced
        content
            .opacity(isHidden || isLeaving ? 0 : 1)
            .offset(y: isHidden && !reduceMotion ? -10 : 0)
            .onAppear {
                guard isRevealing else {
                    isPlaced = true
                    return
                }
                if reduceMotion {
                    isPlaced = true
                } else {
                    withAnimation(.snappy(duration: 0.35).delay(delay)) { isPlaced = true }
                }
            }
    }
}

/// The card's icon column: a folder for what expands, a closed book for a
/// repository's main checkout, and a branch for a linked worktree.
struct ConsoleWorkspaceCardIcon: View {
    let systemName: String
    private var width = CardIconWidth()

    static let folder = "folder"

    init(systemName: String) {
        self.systemName = systemName
    }

    init(checkout: RepositoryCheckout?) {
        self.init(systemName: Self.systemName(for: checkout))
    }

    static func systemName(for checkout: RepositoryCheckout?) -> String {
        checkout?.isLinkedWorktree == true ? "arrow.triangle.branch" : "book.closed"
    }

    var body: some View {
        Image(systemName: systemName)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(width: width.value)
            .accessibilityHidden(true)
    }
}

/// A checkout's title, then its branch or state in a quieter face; the
/// branch truncates first. VoiceOver hears what the icon shows. `isQuiet`
/// beside Agent titles, which keep the primary color.
struct ConsoleCheckoutTitleText: View {
    let title: ConsoleCheckoutTitle
    let font: Font
    var detailFont: Font = .footnote
    var isQuiet = false

    private var titleStyle: AnyShapeStyle {
        if title.isPending { return AnyShapeStyle(.tertiary) }
        return isQuiet ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: title.title)
                .font(font)
                .foregroundStyle(titleStyle)
                .layoutPriority(1)
            if let detail = title.detail {
                Text(verbatim: detail)
                    .font(detailFont)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: title.accessibilityLabel))
    }
}

/// One checkout in a collapsed repository's summary.
struct ConsoleCheckoutSummary: Identifiable, Sendable {
    let id: ConsoleWorkspaceSection.ID
    let title: ConsoleCheckoutTitle
    let checkout: RepositoryCheckout?
    let agents: [ConsoleAgent]

    /// "iOS App, worktree, branch attach-polish, 2 Agents, 1 working, 1 done".
    var accessibilityText: String {
        let count = agents.count == 1 ? String(localized: "1 Agent") : String(localized: "\(agents.count) Agents")
        return [title.accessibilityLabel, count,
                ConsoleHostSectionHeaderPresentation.statusText(
                    items: ConsoleHostAgentStatusCounts(agents: agents).items)]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

/// A card's header: what it holds, where, how many Agents, and the chevron
/// that collapses it. Collapsed, it says who needs the user and, for a
/// repository, in which checkout.
struct ConsoleWorkspaceCardHeader: View {
    let card: ConsoleWorkspaceCard
    let title: String
    let subtitle: String
    let checkouts: [ConsoleCheckoutSummary]
    var isPinned = false
    let onToggle: () -> Void
    var iconColumn = CardIconWidth()

    var body: some View {
        let compactSubtitle = subtitle.isEmpty ? "" : Self.abbreviatedSubtitle(subtitle)
        Button(action: onToggle) {
            HStack(alignment: subtitle.isEmpty ? .center : .firstTextBaseline, spacing: iconColumn.spacing) {
                ConsoleWorkspaceCardIcon(systemName: ConsoleWorkspaceCardIcon.folder)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(verbatim: title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                        if isPinned {
                            Image(systemName: "pin.fill")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .layoutPriority(1)
                                .accessibilityHidden(true)
                        }
                    }
                    if !subtitle.isEmpty {
                        if compactSubtitle != subtitle {
                            ViewThatFits(in: .horizontal) {
                                Text(verbatim: subtitle)
                                    .fixedSize()
                                Text(verbatim: compactSubtitle)
                                    .truncationMode(.middle)
                            }
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                        } else {
                            Text(verbatim: subtitle)
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                                .truncationMode(.middle)
                        }
                    }
                }
                Spacer(minLength: 0)
                ConsoleCardFoldButton(count: card.agents.count, isCollapsed: card.isCollapsed)
            }
            .lineLimit(1)
            .frame(minHeight: 44, alignment: subtitle.isEmpty ? .center : .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: subtitle.isEmpty ? title : "\(title), \(subtitle)"))
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(card.isCollapsed ? String(localized: "Expands this Workspace.") : String(localized: "Collapses this Workspace."))
        .accessibilityAddTraits(.isHeader)
        .textCase(nil)
    }

    private static func abbreviatedSubtitle(_ subtitle: String) -> String {
        let separator = " · "
        if let range = subtitle.range(of: separator) {
            let prefix = String(subtitle[..<range.upperBound])
            let path = String(subtitle[range.upperBound...])
            return prefix + abbreviatedPath(path)
        }
        return abbreviatedPath(subtitle)
    }

    private static func abbreviatedPath(_ path: String) -> String {
        let sep: Character = path.contains("\\") && !path.contains("/") ? "\\" : "/"
        guard path.contains(sep) else { return path }
        let parts = path.split(separator: sep, omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 2 else { return path }
        var result: [String] = []
        result.reserveCapacity(parts.count)
        for (index, part) in parts.enumerated() {
            if index == 0 || index == parts.count - 1 || part.isEmpty || part == "~" || part.hasSuffix(":") {
                result.append(part)
            } else if let first = part.first {
                result.append(String(first))
            } else {
                result.append(part)
            }
        }
        return result.joined(separator: String(sep))
    }

    /// Collapsed, the summary's lines as well, which the eye reads off the
    /// row below.
    private var accessibilityValue: String {
        let head = [isPinned ? String(localized: "Pinned") : nil, card.accessibilityValue]
            .compactMap { $0 }
            .joined(separator: ", ")
        return ([head] + checkouts.map(\.accessibilityText)).joined(separator: "; ")
    }
}

/// Under a collapsed card's header: who needs the user and, for a
/// repository, in which checkout. It folds the card open like its header,
/// which reads it to VoiceOver.
struct ConsoleWorkspaceCardSummary: View {
    let card: ConsoleWorkspaceCard
    let checkouts: [ConsoleCheckoutSummary]
    let onToggle: () -> Void

    var body: some View {
        let items = ConsoleHostAgentStatusCounts(agents: card.agents).items
        Button(action: onToggle) {
            VStack(alignment: .leading, spacing: 6) {
                if !items.isEmpty {
                    ConsoleHostStatusCountPills(items: items, wraps: true)
                }
                ForEach(checkouts) { @Sendable checkout in
                    MainActorContent { ConsoleCheckoutSummaryLine(summary: checkout) }
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHidden(true)
    }
}

private struct ConsoleCheckoutSummaryLine: View {
    let summary: ConsoleCheckoutSummary
    @ScaledMetric(relativeTo: .caption2) private var iconWidth: CGFloat = 14

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: ConsoleWorkspaceCardIcon.systemName(for: summary.checkout))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(width: iconWidth)
            ConsoleCheckoutTitleText(title: summary.title, font: .footnote, detailFont: .caption)
            Spacer(minLength: 8)
            ConsoleAgentStatusDots(statuses: summary.agents.map(\.agent.status))
        }
    }
}

private struct ConsoleAgentStatusDots: View {
    let statuses: [AgentStatus]
    private static let maximumDots = 5

    var body: some View {
        let visible = Array(statuses.prefix(Self.maximumDots))
        let overflow = max(0, statuses.count - Self.maximumDots)
        HStack(spacing: 3) {
            ForEach(Array(visible.enumerated()), id: \.offset) { @Sendable _, status in
                Circle()
                    .fill(Color(status.inkUIColor))
                    .frame(width: 7, height: 7)
            }
            if overflow > 0 {
                Text(verbatim: "+\(overflow)")
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}

/// A checkout with several Agents inside a repository's card. A worktree
/// collapses on its own; the main checkout folds with its card.
struct ConsoleCheckoutHeader: View {
    let section: ConsoleWorkspaceSection
    let title: ConsoleCheckoutTitle
    let onToggle: (() -> Void)?
    var iconColumn = CardIconWidth()

    var body: some View {
        if let onToggle {
            Button(action: onToggle) { label }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: title.accessibilityLabel))
                .accessibilityValue(section.accessibilityValue)
                .accessibilityHint(
                    section.isCollapsed ? "Expands this worktree." : "Collapses this worktree.")
                .accessibilityAddTraits(.isHeader)
        } else {
            label
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: title.accessibilityLabel))
                .accessibilityValue(
                    section.agents.count == 1 ? "1 Agent" : "\(section.agents.count) Agents")
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: iconColumn.spacing) {
            ConsoleWorkspaceCardIcon(checkout: section.checkout)
            ConsoleCheckoutTitleText(title: title, font: .subheadline.weight(.semibold), isQuiet: true)
            Spacer(minLength: 8)
            if section.isCollapsed {
                ConsoleAgentStatusDots(statuses: section.agents.map(\.agent.status))
                    // Centered on the count's digits rather than sitting
                    // on their baseline.
                    .alignmentGuide(.firstTextBaseline) { $0.height + 1 }
            }
            Text("\(section.agents.count)")
                .font(.subheadline)
                .foregroundStyle(Color.secondary)
            if onToggle != nil {
                ConsoleFoldChevron(isCollapsed: section.isCollapsed)
            }
        }
        // A whole fold target, as a header's tap area should be.
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

/// A card header's fold button: the card's Agent count and a chevron on one
/// capsule, which reads as a control where a worktree's bare chevron does
/// not.
private struct ConsoleCardFoldButton: View {
    let count: Int
    let isCollapsed: Bool
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 24

    var body: some View {
        HStack(spacing: 6) {
            Text("\(count)")
                .font(.subheadline)
                .monospacedDigit()
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.bold))
                .modifier(ConsoleFoldTurn(isCollapsed: isCollapsed))
        }
        .foregroundStyle(Color.secondary)
        .padding(.leading, 10)
        .padding(.trailing, 9)
        .frame(minHeight: height)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }
}

/// A worktree's fold state: a bare chevron, quieter than its card's button,
/// in a column that grows with the text so the count beside it stays put.
private struct ConsoleFoldChevron: View {
    let isCollapsed: Bool
    @ScaledMetric(relativeTo: .footnote) private var width: CGFloat = 24

    var body: some View {
        Image(systemName: "chevron.down")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Color.secondary)
            .modifier(ConsoleFoldTurn(isCollapsed: isCollapsed))
            .frame(width: width)
    }
}

/// A fold chevron's turn, animated by its own value: a card header's row
/// stays in place through a fold and does not carry the fold's animation.
private struct ConsoleFoldTurn: ViewModifier {
    let isCollapsed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(isCollapsed ? -90 : 0))
            .animation(reduceMotion ? nil : .snappy, value: isCollapsed)
    }
}

// MARK: - Custom per-Host Workspace groups

/// Collapsible subheader for a user-defined Workspace group inside an
/// expanded Host section, shared by the Agents (`By Host & Workspace`) and
/// Terminals (`By Host`) lists.
struct ConsoleWorkspaceGroupHeaderView: View {
    let name: String
    let isCollapsed: Bool
    let countText: String?
    var statusItems: [ConsoleHostAgentStatusCount] = []
    var runningBadgeText: String? = nil
    let accessibilityValue: String
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                Image(systemName: isCollapsed ? "folder" : "folder.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(verbatim: name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if isCollapsed, !statusItems.isEmpty {
                    ConsoleHostStatusCountPills(items: statusItems)
                        .accessibilityHidden(true)
                }
                if isCollapsed, let runningBadgeText {
                    TerminalRunningBadge(text: runningBadgeText, isCommand: false)
                        .fixedSize()
                }
                Spacer(minLength: 0)
                if let countText {
                    Text(verbatim: countText)
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                }
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .modifier(ConsoleFoldTurn(isCollapsed: isCollapsed))
                    .frame(width: 12, alignment: .center)
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(
            isCollapsed
                ? String(localized: "Expands this Workspace Group.")
                : String(localized: "Collapses this Workspace Group."))
        .accessibilityAddTraits(.isHeader)
        .textCase(nil)
    }
}

/// Quiet divider label shown before ungrouped Workspaces inside a Host
/// section only when that Host also displays at least one custom group.
struct ConsoleWorkspaceUngroupedHeaderView: View {
    var body: some View {
        Text("Ungrouped")
            .font(.footnote.weight(.medium))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 2, trailing: 20))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .selectionDisabled()
            .accessibilityAddTraits(.isHeader)
    }
}

/// Context-menu submenu letting the user assign or unassign a Workspace from
/// its Host's custom Workspace groups.
struct ConsoleWorkspaceGroupAssignmentMenu: View {
    let hostIDs: [Host.ID]
    let memberIDs: [ConsoleWorkspaceSection.ID]
    let workspaceTitle: String
    let workspaceSubtitle: String?
    let store: ConsoleWorkspaceGroupStore
    let onOpenSheet: (ConsoleWorkspaceGroupsSheetRequest) -> Void

    var body: some View {
        let hostGroups = store.groups(for: hostIDs)
        let current = store.group(containing: memberIDs, on: hostIDs)
        Menu("Workspace Group", systemImage: "folder") {
            ForEach(hostGroups) { @Sendable group in
                MainActorContent {
                    let isSelected = current?.id == group.id
                    Button {
                        if isSelected {
                            store.remove(memberIDs, fromGroupsOn: hostIDs)
                        } else {
                            store.assign(memberIDs, to: group.id, hostIDs: hostIDs)
                        }
                    } label: {
                        if isSelected {
                            Label {
                                Text(verbatim: group.name)
                            } icon: {
                                Image(systemName: "checkmark")
                            }
                        } else {
                            Text(verbatim: group.name)
                        }
                    }
                }
            }
            if current != nil {
                Button("Remove from Group", systemImage: "folder.badge.minus") {
                    store.remove(memberIDs, fromGroupsOn: hostIDs)
                }
            }
            if !hostGroups.isEmpty {
                Divider()
            }
            Button("New Group…", systemImage: "folder.badge.plus") {
                let choice = ConsoleWorkspaceGroupChoice(
                    id: memberIDs.first ?? ConsoleWorkspaceSection.ID(hostID: hostIDs.first ?? UUID(), workspaceID: ""),
                    title: workspaceTitle,
                    subtitle: workspaceSubtitle,
                    memberIDs: memberIDs)
                onOpenSheet(.create(hostIDs: hostIDs, preselectedWorkspace: choice))
            }
            if !hostGroups.isEmpty {
                Button("Manage Groups…", systemImage: "slider.horizontal.3") {
                    onOpenSheet(.manage(hostIDs: hostIDs))
                }
            }
        }
    }
}

/// One Workspace entry offered in the Manage / New Workspace Group sheet.
struct ConsoleWorkspaceGroupChoice: Identifiable, Hashable, Sendable {
    let id: ConsoleWorkspaceSection.ID
    let title: String
    let subtitle: String?
    let memberIDs: [ConsoleWorkspaceSection.ID]

    /// Collects all known live and saved Workspaces for a Host's Server
    /// records, collapsing linked worktrees of the same repository on a Server
    /// into one entry so assigning it covers the whole repository card.
    @MainActor
    static func choices(for hostIDs: [Host.ID], console: ConsoleStore) -> [Self] {
        let hostSet = Set(hostIDs)
        var result: [Self] = []

        for hostID in hostIDs {
            var order: [String] = []
            var seen: Set<String> = []
            var labelByID: [String: String] = [:]
            var checkoutByID: [String: RepositoryCheckout] = [:]
            var directoryByID: [String: String] = [:]

            func record(
                workspaceID: String,
                label: String?,
                checkout: RepositoryCheckout?,
                directory: String?
            ) {
                guard !workspaceID.isEmpty else { return }
                if seen.insert(workspaceID).inserted {
                    order.append(workspaceID)
                }
                if labelByID[workspaceID] == nil,
                    let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !trimmed.isEmpty
                {
                    labelByID[workspaceID] = trimmed
                }
                if checkoutByID[workspaceID] == nil, let checkout {
                    checkoutByID[workspaceID] = checkout
                }
                if directoryByID[workspaceID] == nil,
                    let dir = directory?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !dir.isEmpty
                {
                    directoryByID[workspaceID] = dir
                }
            }

            let openWorkspaces = (console.workspacesByHost[hostID] ?? []).sorted { $0.order < $1.order }
            for ws in openWorkspaces {
                record(workspaceID: ws.id, label: ws.label, checkout: ws.checkout, directory: ws.launchDirectory)
            }
            for agent in console.chatDisplayAgents where agent.hostID == hostID {
                record(
                    workspaceID: agent.agent.workspaceID,
                    label: agent.workspaceLabel,
                    checkout: agent.repositoryCheckout,
                    directory: agent.directory)
            }
            for saved in console.savedWorkspaceStructures[hostID] ?? [] {
                record(workspaceID: saved.id, label: saved.label, checkout: saved.checkout, directory: nil)
            }
            for terminal in console.terminals where terminal.hostID == hostID {
                record(
                    workspaceID: terminal.workspaceID,
                    label: terminal.workspaceLabel,
                    checkout: nil,
                    directory: terminal.displayCwd)
            }

            // Group linked worktrees with their main checkout / repo key.
            var emittedRepos: Set<String> = []
            var repoWorkspaces: [String: [String]] = [:]
            for wsID in order {
                if let repoKey = checkoutByID[wsID]?.repoKey {
                    repoWorkspaces[repoKey, default: []].append(wsID)
                }
            }

            for wsID in order {
                if let checkout = checkoutByID[wsID] {
                    guard emittedRepos.insert(checkout.repoKey).inserted else { continue }
                    let groupedIDs = repoWorkspaces[checkout.repoKey] ?? [wsID]
                    let primaryID = groupedIDs.first { checkoutByID[$0]?.isLinkedWorktree != true } ?? wsID
                    var members: [ConsoleWorkspaceSection.ID] = [
                        ConsoleWorkspaceSection.ID(hostID: hostID, workspaceID: primaryID),
                        ConsoleWorkspaceSection.ID(
                            hostID: hostID,
                            workspaceID: ConsoleListPresentationStore.repositoryWorkspaceID(checkout.repoKey)),
                    ]
                    var memberSeen = Set(members)
                    for memberWS in groupedIDs {
                        let member = ConsoleWorkspaceSection.ID(hostID: hostID, workspaceID: memberWS)
                        if memberSeen.insert(member).inserted {
                            members.append(member)
                        }
                    }
                    let title = checkout.repoName.isEmpty
                        ? (labelByID[primaryID] ?? primaryID)
                        : checkout.repoName
                    let subtitle: String? =
                        groupedIDs.count > 1
                        ? String(localized: "\(groupedIDs.count) checkouts")
                        : directoryByID[primaryID] ?? checkout.repoRoot
                    result.append(Self(
                        id: ConsoleWorkspaceSection.ID(hostID: hostID, workspaceID: primaryID),
                        title: title,
                        subtitle: subtitle,
                        memberIDs: members))
                } else {
                    let sectionID = ConsoleWorkspaceSection.ID(hostID: hostID, workspaceID: wsID)
                    let title = labelByID[wsID] ?? wsID
                    result.append(Self(
                        id: sectionID,
                        title: title,
                        subtitle: directoryByID[wsID],
                        memberIDs: [sectionID]))
                }
            }
        }

        // Preserve any extra workspaces on hosts in `hostSet` not duplicated.
        var seenChoiceIDs: Set<ConsoleWorkspaceSection.ID> = []
        return result.filter { hostSet.contains($0.id.hostID) && seenChoiceIDs.insert($0.id).inserted }
    }
}

struct ConsoleWorkspaceGroupsSheetRequest: Identifiable, Equatable {
    enum Mode: Equatable {
        case manage(hostIDs: [Host.ID]?)
        case create(hostIDs: [Host.ID], preselectedWorkspace: ConsoleWorkspaceGroupChoice?)
        case edit(groupID: ConsoleWorkspaceGroup.ID, hostIDs: [Host.ID])
    }

    let id = UUID()
    let mode: Mode

    static func manage(hostIDs: [Host.ID]? = nil) -> Self {
        Self(mode: .manage(hostIDs: hostIDs))
    }

    static func create(
        hostIDs: [Host.ID],
        preselectedWorkspace: ConsoleWorkspaceGroupChoice? = nil
    ) -> Self {
        Self(mode: .create(hostIDs: hostIDs, preselectedWorkspace: preselectedWorkspace))
    }

    static func edit(groupID: ConsoleWorkspaceGroup.ID, hostIDs: [Host.ID]) -> Self {
        Self(mode: .edit(groupID: groupID, hostIDs: hostIDs))
    }
}

/// Manages user-defined Workspace groups per Host: create, rename, delete,
/// reorder, and assign Workspaces to groups.
struct ConsoleWorkspaceGroupsSheet: View {
    let request: ConsoleWorkspaceGroupsSheetRequest
    let hosts: [HostMachine]
    let console: ConsoleStore
    let store: ConsoleWorkspaceGroupStore

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            switch request.mode {
            case .manage(let scopedHostIDs):
                ManageWorkspaceGroupsView(
                    hosts: scopedHosts(for: scopedHostIDs),
                    console: console,
                    store: store,
                    onDone: { dismiss() })
            case .create(let hostIDs, let preselected):
                CreateWorkspaceGroupView(
                    hosts: hosts,
                    initialHostIDs: hostIDs,
                    preselectedWorkspace: preselected,
                    console: console,
                    store: store,
                    onDone: { dismiss() })
            case .edit(let groupID, let hostIDs):
                if let group = store.group(with: groupID) {
                    EditWorkspaceGroupView(
                        group: group,
                        hostName: hostName(for: hostIDs),
                        hostIDs: hostIDs,
                        console: console,
                        store: store,
                        showsDoneButton: true,
                        onDeleted: { dismiss() },
                        onDone: { dismiss() })
                } else {
                    ContentUnavailableView("Group Not Found", systemImage: "folder")
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { dismiss() }
                            }
                        }
                }
            }
        }
    }

    private func scopedHosts(for hostIDs: [Host.ID]?) -> [HostMachine] {
        guard let hostIDs, !hostIDs.isEmpty else { return hosts }
        let set = Set(hostIDs)
        let matching = hosts.filter { machine in
            machine.members.contains { set.contains($0.id) }
        }
        return matching.isEmpty ? hosts : matching
    }

    private func hostName(for hostIDs: [Host.ID]) -> String {
        let set = Set(hostIDs)
        return hosts.first { $0.members.contains { set.contains($0.id) } }?.name
            ?? String(localized: "Host")
    }
}

private struct ManageWorkspaceGroupsView: View {
    let hosts: [HostMachine]
    let console: ConsoleStore
    let store: ConsoleWorkspaceGroupStore
    let onDone: () -> Void

    @State private var creatingForHost: HostMachine?

    private func serverIDs(of host: HostMachine) -> [Host.ID] {
        let active = host.servers.map(\.id)
        return active.isEmpty ? host.members.map(\.id) : active
    }

    var body: some View {
        List {
            if hosts.isEmpty {
                ContentUnavailableView(
                    "No Hosts",
                    systemImage: "server.rack",
                    description: Text("Add a Host before creating Workspace groups."))
            } else {
                ForEach(hosts) { @Sendable host in
                    MainActorContent {
                        let hostIDs = serverIDs(of: host)
                        let hostGroups = store.groups(for: hostIDs)
                        Section {
                            if hostGroups.isEmpty {
                                Text("No workspace groups yet.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(hostGroups) { @Sendable group in
                                    MainActorContent {
                                        NavigationLink {
                                            EditWorkspaceGroupView(
                                                group: group,
                                                hostName: host.name,
                                                hostIDs: hostIDs,
                                                console: console,
                                                store: store,
                                                showsDoneButton: false)
                                        } label: {
                                            HStack(spacing: 10) {
                                                Image(systemName: "folder")
                                                    .foregroundStyle(.secondary)
                                                Text(verbatim: group.name)
                                                    .lineLimit(1)
                                                Spacer(minLength: 8)
                                                let assignedCount = assignedChoiceCount(for: group, on: hostIDs)
                                                if assignedCount > 0 {
                                                    Text("\(assignedCount)")
                                                        .font(.subheadline)
                                                        .monospacedDigit()
                                                        .foregroundStyle(.secondary)
                                                }
                                            }
                                        }
                                    }
                                }
                                .onDelete { offsets in
                                    for index in offsets where hostGroups.indices.contains(index) {
                                        store.deleteGroup(hostGroups[index].id)
                                    }
                                }
                                .onMove { source, destination in
                                    store.moveGroups(on: hostIDs, fromOffsets: source, toOffset: destination)
                                }
                            }
                            Button {
                                creatingForHost = host
                            } label: {
                                Label("New Group", systemImage: "folder.badge.plus")
                            }
                        } header: {
                            Label {
                                Text(verbatim: host.name)
                            } icon: {
                                Image(systemName: host.icon.symbolName)
                            }
                            .textCase(nil)
                        }
                    }
                }
            }
        }
        .navigationTitle("Workspace Groups")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !store.groups.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    EditButton()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", action: onDone)
            }
        }
        .sheet(item: $creatingForHost) { host in
            NavigationStack {
                CreateWorkspaceGroupView(
                    hosts: [host],
                    initialHostIDs: serverIDs(of: host),
                    preselectedWorkspace: nil,
                    console: console,
                    store: store,
                    onDone: { creatingForHost = nil })
            }
        }
    }

    private func assignedChoiceCount(for group: ConsoleWorkspaceGroup, on hostIDs: [Host.ID]) -> Int {
        let choices = ConsoleWorkspaceGroupChoice.choices(for: hostIDs, console: console)
        let coveredIDs = Set(choices.flatMap(\.memberIDs))
        let liveMatched = choices.count { choice in
            store.group(containing: choice.memberIDs, on: hostIDs)?.id == group.id
        }
        let offlineMatched = group.workspaceIDs.count { id in
            !coveredIDs.contains(id) && !id.workspaceID.hasPrefix("repository:")
        }
        return liveMatched + offlineMatched
    }
}

private struct CreateWorkspaceGroupView: View {
    let hosts: [HostMachine]
    let initialHostIDs: [Host.ID]
    let preselectedWorkspace: ConsoleWorkspaceGroupChoice?
    let console: ConsoleStore
    let store: ConsoleWorkspaceGroupStore
    let onDone: () -> Void

    @State private var name = ""
    @State private var selectedHostConnection: HostMachine.Connection?
    @State private var selectedChoiceIDs: Set<ConsoleWorkspaceSection.ID>
    @FocusState private var isNameFocused: Bool

    init(
        hosts: [HostMachine],
        initialHostIDs: [Host.ID],
        preselectedWorkspace: ConsoleWorkspaceGroupChoice?,
        console: ConsoleStore,
        store: ConsoleWorkspaceGroupStore,
        onDone: @escaping () -> Void
    ) {
        self.hosts = hosts
        self.initialHostIDs = initialHostIDs
        self.preselectedWorkspace = preselectedWorkspace
        self.console = console
        self.store = store
        self.onDone = onDone
        let initialConnection: HostMachine.Connection? =
            if !initialHostIDs.isEmpty {
                hosts.first { host in
                    host.members.contains { initialHostIDs.contains($0.id) }
                }?.id ?? hosts.first?.id
            } else {
                hosts.first?.id
            }
        _selectedHostConnection = State(initialValue: initialConnection)
        _selectedChoiceIDs = State(
            initialValue: preselectedWorkspace.map { [$0.id] } ?? [])
    }

    private var activeHostIDs: [Host.ID] {
        if let connection = selectedHostConnection,
            let host = hosts.first(where: { $0.id == connection })
        {
            let active = host.servers.map(\.id)
            return active.isEmpty ? host.members.map(\.id) : active
        }
        if !initialHostIDs.isEmpty {
            return initialHostIDs
        }
        if let first = hosts.first {
            let active = first.servers.map(\.id)
            return active.isEmpty ? first.members.map(\.id) : active
        }
        return []
    }

    private var availableChoices: [ConsoleWorkspaceGroupChoice] {
        var choices = ConsoleWorkspaceGroupChoice.choices(for: activeHostIDs, console: console)
        if let preselectedWorkspace, !choices.contains(where: { $0.id == preselectedWorkspace.id }) {
            choices.insert(preselectedWorkspace, at: 0)
        }
        return choices
    }

    private var canCreate: Bool {
        ConsoleWorkspaceGroup.normalizedName(name) != nil && !activeHostIDs.isEmpty
    }

    var body: some View {
        Form {
            Section {
                TextField("Group name", text: $name)
                    .focused($isNameFocused)
                    .submitLabel(.done)
                    .onSubmit {
                        if canCreate { create() }
                    }
            } footer: {
                Text("Organizes Workspaces under this Host in Agents and Terminals.")
            }

            if initialHostIDs.isEmpty, hosts.count > 1 {
                Section("Host") {
                    Picker("Host", selection: $selectedHostConnection) {
                        ForEach(hosts) { @Sendable host in
                            Label {
                                Text(verbatim: host.name)
                            } icon: {
                                Image(systemName: host.icon.symbolName)
                            }
                            .tag(Optional(host.id))
                        }
                    }
                }
            }

            let choices = availableChoices
            if !choices.isEmpty {
                Section("Workspaces") {
                    ForEach(choices) { @Sendable choice in
                        MainActorContent {
                            let isSelected = selectedChoiceIDs.contains(choice.id)
                            Button {
                                if !selectedChoiceIDs.insert(choice.id).inserted {
                                    selectedChoiceIDs.remove(choice.id)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: choice.title)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if let subtitle = choice.subtitle, !subtitle.isEmpty {
                                            Text(verbatim: subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    if isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.tint)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .navigationTitle("New Workspace Group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", action: onDone)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create", action: create)
                    .disabled(!canCreate)
            }
        }
        .onAppear {
            isNameFocused = true
        }
        .onChange(of: selectedHostConnection) { old, next in
            if old != nil, old != next {
                selectedChoiceIDs.removeAll()
            }
        }
    }

    private func create() {
        let selectedMembers = availableChoices
            .filter { selectedChoiceIDs.contains($0.id) }
            .flatMap(\.memberIDs)
        guard store.createGroup(
            name: name,
            hostIDs: activeHostIDs,
            workspaceIDs: selectedMembers) != nil
        else { return }
        onDone()
    }
}

private struct EditWorkspaceGroupView: View {
    let group: ConsoleWorkspaceGroup
    let hostName: String
    let hostIDs: [Host.ID]
    let console: ConsoleStore
    let store: ConsoleWorkspaceGroupStore
    var showsDoneButton: Bool
    var onDeleted: (() -> Void)? = nil
    var onDone: (() -> Void)? = nil

    @State private var name: String
    @Environment(\.dismiss) private var dismiss

    init(
        group: ConsoleWorkspaceGroup,
        hostName: String,
        hostIDs: [Host.ID],
        console: ConsoleStore,
        store: ConsoleWorkspaceGroupStore,
        showsDoneButton: Bool,
        onDeleted: (() -> Void)? = nil,
        onDone: (() -> Void)? = nil
    ) {
        self.group = group
        self.hostName = hostName
        self.hostIDs = hostIDs
        self.console = console
        self.store = store
        self.showsDoneButton = showsDoneButton
        self.onDeleted = onDeleted
        self.onDone = onDone
        _name = State(initialValue: group.name)
    }

    private var currentGroup: ConsoleWorkspaceGroup {
        store.group(with: group.id) ?? group
    }

    var body: some View {
        let choices = ConsoleWorkspaceGroupChoice.choices(for: hostIDs, console: console)
        let activeGroup = currentGroup
        Form {
            Section {
                TextField("Group name", text: $name)
                    .submitLabel(.done)
                    .onSubmit(commitRename)
                    .onChange(of: name) { _, newValue in
                        if let normalized = ConsoleWorkspaceGroup.normalizedName(newValue),
                            normalized != activeGroup.name
                        {
                            store.renameGroup(group.id, to: normalized)
                        }
                    }
            } header: {
                Text(verbatim: hostName)
                    .textCase(nil)
            }

            Section("Workspaces") {
                if choices.isEmpty {
                    Text("No active Workspaces on this Host.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(choices) { @Sendable choice in
                        MainActorContent {
                            let assignedGroup = store.group(containing: choice.memberIDs, on: hostIDs)
                            let isInThisGroup = assignedGroup?.id == group.id
                            Button {
                                if isInThisGroup {
                                    store.remove(choice.memberIDs, fromGroupsOn: hostIDs)
                                } else {
                                    store.assign(choice.memberIDs, to: group.id, hostIDs: hostIDs)
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(verbatim: choice.title)
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if let other = assignedGroup, other.id != group.id {
                                            Text("In \(other.name)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        } else if let subtitle = choice.subtitle, !subtitle.isEmpty {
                                            Text(verbatim: subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    if isInThisGroup {
                                        Image(systemName: "checkmark")
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.tint)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            Section {
                Button("Delete Group", role: .destructive) {
                    store.deleteGroup(group.id)
                    if let onDeleted {
                        onDeleted()
                    } else {
                        dismiss()
                    }
                }
            } footer: {
                Text("Deleting a group leaves its Workspaces ungrouped.")
            }
        }
        .navigationTitle("Edit Group")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        commitRename()
                        if let onDone {
                            onDone()
                        } else {
                            dismiss()
                        }
                    }
                }
            }
        }
        .onDisappear(perform: commitRename)
    }

    private func commitRename() {
        _ = store.renameGroup(group.id, to: name)
    }
}
