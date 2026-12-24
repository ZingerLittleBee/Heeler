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
    private var iconWidth = CardIconWidth()
    @Environment(\.displayScale) private var displayScale
    @Environment(\.isSidebarColumn) private var isSidebarColumn
    @Environment(\.workspaceCardMinRowHeight) private var minRowHeight

    init(
        placed: ConsoleWorkspaceCard.Placed, indent: Indent, top: CGFloat, bottom: CGFloat,
        isSelected: Bool = false, fillsShortestRow: Bool = true
    ) {
        self.placed = placed
        self.indent = indent
        self.top = top
        self.bottom = bottom
        self.isSelected = isSelected
        self.fillsShortestRow = fillsShortestRow
    }

    private typealias Metrics = ConsoleWorkspaceCardMetrics

    func body(content: Content) -> some View {
        content
            .frame(minHeight: fillsShortestRow ? max(0, minRowHeight - top - bottom) : nil)
            // A card's ends in the row rather than its insets, which the
            // list applies only after a fold animates.
            .padding(.top, placed.isFirst ? Metrics.endPadding : 0)
            .padding(.bottom, padsBottom ? Metrics.endPadding : 0)
            .listRowInsets(
                EdgeInsets(
                    top: top, leading: indent == .text ? iconWidth.textInset : Metrics.padding,
                    bottom: bottom, trailing: Metrics.padding))
            .listRowSeparator(.hidden)
            // A row opens its Agent; only a header's fold button points.
            .navigationLinkIndicatorVisibility(.hidden)
            .listRowBackground(
                Metrics.fill(inSidebar: isSidebarColumn)
                    // The selection shows only beside the sidebar, where
                    // the detail stays on stage; see `ConsoleRowSelection`.
                    .overlay(isSidebarColumn && isSelected ? ConsoleRowSelection.fill : Color.clear)
                    .overlay(alignment: .top) { rule }
                    .background { if isSidebarColumn { ListRowCellFocusHalo() } })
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
    var stashCount = 0
    var onStash: (() -> Void)?
    var iconColumn = CardIconWidth()

    /// Where the Stash button goes follows the Workspace name. It sits beside
    /// the collapse button while the whole name fits there. When it would
    /// not, the button moves under the collapse button, right-aligned: the
    /// name keeps its width and the card grows less than with a row of its
    /// own. When the name does not fit even then (the button is wider than
    /// the collapse button), the button takes its own row.
    var body: some View {
        if stashCount > 0, let onStash {
            ViewThatFits(in: .horizontal) {
                headerRow(showsInlineStash: true, subtitleSetsWidth: false)
                headerRow(showsInlineStash: false, stashBelowFold: onStash, subtitleSetsWidth: false)
                VStack(alignment: .leading, spacing: 0) {
                    headerRow(showsInlineStash: false)
                    StashPill(count: stashCount, action: onStash)
                        .padding(.leading, iconColumn.value + iconColumn.spacing)
                        .padding(.bottom, 4)
                }
            }
        } else {
            headerRow(showsInlineStash: false)
        }
    }

    /// `subtitleSetsWidth: false` keeps the subtitle, which truncates on
    /// purpose, out of the width a layout asks for, so `ViewThatFits` above
    /// decides by the name alone.
    private func headerRow(
        showsInlineStash: Bool,
        stashBelowFold: (() -> Void)? = nil,
        subtitleSetsWidth: Bool = true
    ) -> some View {
        let compactSubtitle = Self.abbreviatedSubtitle(subtitle)
        return HStack(alignment: .top, spacing: 8) {
            Button(action: onToggle) {
                HStack(alignment: .firstTextBaseline, spacing: iconColumn.spacing) {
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
                        Group {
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
                        .frame(
                            minWidth: subtitleSetsWidth ? nil : 0,
                            idealWidth: subtitleSetsWidth ? nil : 0,
                            maxWidth: subtitleSetsWidth ? nil : .infinity,
                            alignment: .leading)
                    }
                    Spacer(minLength: 0)
                }
                .lineLimit(1)
                .frame(minHeight: 44, alignment: .top)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(title), \(subtitle)"))
            .accessibilityValue(accessibilityValue)
            .accessibilityHint(
                card.isCollapsed
                    ? String(localized: "Expands this Workspace.")
                    : String(localized: "Collapses this Workspace."))
            .accessibilityAddTraits(.isHeader)
            if showsInlineStash, let onStash {
                StashPill(count: stashCount, action: onStash)
            }
            VStack(alignment: .trailing, spacing: 6) {
                Button(action: onToggle) {
                    ConsoleCardFoldButton(count: card.agents.count, isCollapsed: card.isCollapsed)
                }
                .buttonStyle(.plain)
                .accessibilityHidden(true)
                if let stashBelowFold {
                    StashPill(count: stashCount, action: stashBelowFold)
                }
            }
        }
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
