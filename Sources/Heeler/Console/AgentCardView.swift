import SwiftUI
import UIKit
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

/// The shared Agent Row Layout leads each card, after the Agent's program
/// mark inside a ring that shows its status; Heeler Pin follows Row 1, and
/// each row's right side ends its line (`AgentCardLines`): by default the
/// Host name ends Row 1 and the Checkout's Changes totals end Row 2. On a
/// Workspace card Row 1 reads one way whether the Agent
/// shares its checkout's or stands under the title alone: a size under a
/// list row's, in the regular weight beside the card's semibold titles.
/// Fields retain their emphasis using accessible semantic colors; plugin
/// colors and weights do not replace app typography.
struct AgentCardView: View {
    let agent: ConsoleAgent
    var layout: AgentRowLayout = .heelerDefault
    var isPinned: Bool = false
    /// The Agents list's read of this Agent's Checkout; nil where the card
    /// is only a preview.
    var changes: ChangesStore? = nil
    /// Totals shown in place of a read, for the Agent List Fields preview.
    var sampleChanges: ChangesBadge? = nil
    /// The program name after Row 1 when another row reads the same; see
    /// `AgentTitleQualifier`.
    var qualifier: String? = nil
    /// Set for a saved Chat entry point, which lists in an unproven Host's
    /// place: its Host's readiness, since the entry has no status of its own.
    var saved: HostReadiness? = nil
    /// Fields the surrounding card already shows.
    var hiddenTokens: Set<AgentRowToken> = []
    /// Where the card stands for its checkout or Workspace: Row 1 gives way
    /// to that title, and every row of the layout follows it.
    var heading: AgentCardHeading? = nil
    /// False where a header above the card names the Host.
    var showsHost = true
    /// Where the Agent's mark goes.
    var lead = AgentCardLead.row
    /// Precomputed presentation from the list row's memoization key so the row
    /// avoids running `AgentRowRenderer` twice per pass.
    var precomputedPresentation: AgentCardPresentation? = nil

    var cardColumn = CardIconWidth()

    /// A list row's avatar and the gap after it.
    private static let rowAvatarDiameter: CGFloat = 34
    private static let rowLeadSpacing: CGFloat = 12
    /// Row 1 on a Workspace card.
    fileprivate static let cardTitleFont = Font.subheadline

    private var totalsSource: ChangesRowTotals.Source? {
        if let changes { .store(changes) } else { sampleChanges.map { .sample($0) } }
    }

    private var presentation: AgentCardPresentation {
        precomputedPresentation
            ?? AgentCardPresentation(agent: agent, layout: layout, hiding: hiddenTokens, leadsWithMark: true)
    }

    private var mark: AgentKindMark { AgentKindMark(kind: agent.agent.kind) }

    /// A saved entry has no status of its own, and a status without a title
    /// has no capsule.
    private var showsStatusBadge: Bool { agent.agent.status.displayTitle != nil }

    var body: some View {
        let _ = PerfTrace.count("AgentCardView.body")
        let presentation = presentation
        let lines = resolvedLines(for: presentation)
        // The ring says the status unless the row's capsule does.
        let speaksStatus = !lines.places(.statusBadge)
        Group {
            if let heading, lead == .card {
                // A card of its own: its checkout's symbol on the heading's
                // line, and the mark beside the Agent's own lines below it.
                VStack(alignment: .leading, spacing: 6) {
                    // Centered on the heading's line, not on its baseline:
                    // the line's baseline can come from the pin beside the
                    // title, which lifts the symbol above the title.
                    HStack(alignment: .center, spacing: cardColumn.spacing) {
                        ConsoleWorkspaceCardIcon(systemName: heading.systemImage)
                        titleLine(presentation, trailing: lines.title)
                    }
                    HStack(alignment: .center, spacing: cardColumn.spacing) {
                        markView(side: cardColumn.value, speaksStatus: speaksStatus)
                        VStack(alignment: .leading, spacing: 6) {
                            detailLineViews(
                                lines.details,
                                titleLine: lines.details.firstIndex { !$0.leading.isEmpty })
                        }
                    }
                }
            } else {
                HStack(alignment: .center, spacing: lead == .card ? cardColumn.spacing : Self.rowLeadSpacing) {
                    markView(side: leadSide, speaksStatus: speaksStatus)
                    VStack(alignment: .leading, spacing: 6) {
                        titleLine(presentation, trailing: lines.title)
                        detailLineViews(lines.details)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        // Terminal blank rows become bounded extra card spacing on a phone.
        .padding(.bottom, CGFloat(min(layout.rowGap, 3)) * 8)
    }

    private var leadSide: CGFloat {
        switch lead {
        case .row: Self.rowAvatarDiameter
        case .card: cardColumn.value
        }
    }

    /// The avatar, which VoiceOver reads first as the program and, where
    /// `speaksStatus`, the status.
    private func markView(side: CGFloat, speaksStatus: Bool) -> some View {
        let mark = mark
        let status = agent.agent.status
        let spoken = speaksStatus ? status.displayTitle : nil
        return AgentStatusAvatar(mark: mark, status: status, diameter: side)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: [mark.label, spoken].compactMap { $0 }.joined(separator: ", ")))
    }

    /// Row 1, or the heading in its place, with the pin, its right side,
    /// and a saved entry's badge after it.
    private func titleLine(
        _ presentation: AgentCardPresentation, trailing: [AgentCardTrailing]
    ) -> some View {
        // Centered, not baseline-aligned: the status capsule is smaller
        // type with padding, so baseline alignment drops it below Row 1.
        HStack(alignment: .center) {
            if let heading {
                ConsoleCheckoutTitleText(title: heading.title, font: heading.font, isQuiet: !heading.isProminent)
            } else {
                AgentCardTitle(
                    tokens: presentation.rows.first ?? [], qualifier: qualifier, isSaved: saved != nil,
                    isOnCard: lead == .card)
            }
            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .layoutPriority(1)
                    .accessibilityLabel("Pinned")
            }
            Spacer(minLength: 8)
            if !trailing.isEmpty { trailingView(trailing) }
            if saved != nil {
                SavedChatBadge()
                    .fixedSize()
            }
        }
        .modifier(AgentTitleLineMinHeight())
    }

    /// Whether the totals have anything to show; a line that would hold
    /// only them appears only then.
    private var showsTotals: Bool {
        totalsSource.map { ChangesRowTotals(source: $0).hasTotals } ?? false
    }

    private func resolvedLines(for presentation: AgentCardPresentation) -> AgentCardLines {
        let headingTakesTitle = heading != nil
        let showsBadge = showsStatusBadge
        guard totalsSource != nil,
            presentation.trailing.contains(where: { $0.contains(.changes) })
        else {
            return AgentCardLines(
                presentation: presentation, headingTakesTitle: headingTakesTitle,
                showsHost: showsHost, showsTotals: false, showsStatusBadge: showsBadge)
        }
        let withTotals = AgentCardLines(
            presentation: presentation, headingTakesTitle: headingTakesTitle,
            showsHost: showsHost, showsTotals: true, showsStatusBadge: showsBadge)
        if Self.canDeferTotalsObservation(in: withTotals) || showsTotals {
            return withTotals
        }
        return AgentCardLines(
            presentation: presentation, headingTakesTitle: headingTakesTitle,
            showsHost: showsHost, showsTotals: false, showsStatusBadge: showsBadge)
    }

    private static func canDeferTotalsObservation(in lines: AgentCardLines) -> Bool {
        if lines.title.contains(.changes), lines.title != [.changes] {
            return false
        }
        for line in lines.details where line.trailing.contains(.changes) {
            guard !line.leading.isEmpty, line.trailing == [.changes] else { return false }
        }
        return true
    }

    @ViewBuilder
    func detailLineViews(
        _ lines: [AgentCardLines.Line], titleLine: Int? = nil
    ) -> some View {
        if lines.count <= 3 {
            if !lines.isEmpty {
                detailLineRow(lines[0], isTitle: titleLine == 0)
            }
            if lines.count > 1 {
                detailLineRow(lines[1], isTitle: titleLine == 1)
            }
            if lines.count > 2 {
                detailLineRow(lines[2], isTitle: titleLine == 2)
            }
        } else {
            ForEach(Array(lines.enumerated()), id: \.offset) { @Sendable index, line in
                let isTitle = index == titleLine
                MainActorContent {
                    detailLineRow(line, isTitle: isTitle)
                }
            }
        }
    }

    private func detailLineRow(_ line: AgentCardLines.Line, isTitle: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !line.leading.isEmpty {
                AgentRowText(tokens: line.leading, isSecondary: !isTitle || saved != nil)
                    .font(isTitle ? Self.cardTitleFont : .caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if !line.trailing.isEmpty {
                Spacer(minLength: line.leading.isEmpty ? 0 : 8)
                trailingView(line.trailing, isOwnLine: line.leading.isEmpty)
            }
        }
    }

    @ViewBuilder
    private func trailingView(_ entries: [AgentCardTrailing], isOwnLine: Bool = false) -> some View {
        if entries.count == 1, let entry = entries.first {
            trailingEntry(entry)
                .layoutPriority(1)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                trailingEntryViews(entries, isOwnLine: isOwnLine)
            }
            .layoutPriority(1)
        }
    }

    @ViewBuilder
    func trailingEntryViews(
        _ entries: [AgentCardTrailing], isOwnLine: Bool = false
    ) -> some View {
        if entries.count <= 3 {
            if !entries.isEmpty {
                trailingEntryItem(entries[0], index: 0, entries: entries, isOwnLine: isOwnLine)
            }
            if entries.count > 1 {
                trailingEntryItem(entries[1], index: 1, entries: entries, isOwnLine: isOwnLine)
            }
            if entries.count > 2 {
                trailingEntryItem(entries[2], index: 2, entries: entries, isOwnLine: isOwnLine)
            }
        } else {
            ForEach(Array(entries.enumerated()), id: \.offset) { @Sendable index, entry in
                MainActorContent {
                    trailingEntryItem(entry, index: index, entries: entries, isOwnLine: isOwnLine)
                }
            }
        }
    }

    private func trailingEntryItem(
        _ entry: AgentCardTrailing, index: Int, entries: [AgentCardTrailing], isOwnLine: Bool
    ) -> some View {
        let followsText = index > 0 && entries[index - 1].isText && entry.isText
        let priority: Double = switch entry {
        case .fields: 0
        case .host: isOwnLine ? 0 : 1
        case .statusBadge, .changes: 1
        }
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            if followsText {
                Text(verbatim: RenderedToken.separator.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            trailingEntry(entry)
        }
        .padding(.leading, index > 0 && !followsText ? 8 : 0)
        .layoutPriority(priority)
    }

    @ViewBuilder
    private func trailingEntry(_ entry: AgentCardTrailing) -> some View {
        switch entry {
        case .fields(let tokens):
            AgentRowText(tokens: tokens, isSecondary: true)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .host:
            hostText
        case .statusBadge:
            // Whole at any text size; the line's text truncates instead.
            AgentStatusBadge(status: agent.agent.status)
                .fixedSize()
        case .changes:
            if let totalsSource { ChangesRowTotals(source: totalsSource) }
        }
    }

    private var hostText: some View {
        Text(verbatim: agent.hostName)
            .font(.caption)
            .foregroundStyle(saved?.tone.tint ?? .secondary)
            .lineLimit(1)
            .padding(.leading, saved == nil ? 0 : 11)
            .overlay(alignment: .leading) {
                if let saved {
                    HostToneBadge(tone: saved.tone)
                        .frame(width: 7, height: 7)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                Text(verbatim: saved.map { "\(agent.hostName), \($0.text)" } ?? agent.hostName))
    }
}

/// Row 1 of a card, with the program name after it when one is needed. The
/// title truncates first: the name is the part that tells the rows apart.
private struct AgentCardTitle: View {
    let tokens: [RenderedToken]
    let qualifier: String?
    /// A saved entry's title recedes, so it never reads as a running Agent.
    var isSaved = false
    var isOnCard = false

    private var font: Font {
        isOnCard ? AgentCardView.cardTitleFont : .headline
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            AgentRowText(tokens: tokens, isSecondary: isSaved)
                .lineLimit(1)
            if let qualifier {
                Text(verbatim: "· \(qualifier)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .accessibilityLabel(Text(verbatim: qualifier))
            }
        }
        .font(font)
    }
}

/// Keep per-field emphasis through the final Text instead of flattening the
/// rendered tokens into a String. Separators retain the row's base emphasis.
struct AgentRowText: View {
    let tokens: [RenderedToken]
    var isSecondary = false

    @ViewBuilder
    var body: some View {
        if tokens.isEmpty {
            Text(verbatim: "")
        } else if tokens.count == 1 {
            Text(verbatim: tokens[0].text)
                .foregroundStyle(Self.tokenColor(dim: tokens[0].dim == true, isSecondary: isSecondary))
        } else if let uniformDim = Self.uniformDim(in: tokens) {
            Text(verbatim: tokens.map(\.text).joined())
                .foregroundStyle(Self.tokenColor(dim: uniformDim, isSecondary: isSecondary))
        } else {
            Text(attributedText)
        }
    }

    private static func uniformDim(in tokens: [RenderedToken]) -> Bool? {
        let first = tokens[0].dim == true
        for index in 1..<tokens.count {
            if (tokens[index].dim == true) != first {
                return nil
            }
        }
        return first
    }

    private static func tokenColor(dim: Bool, isSecondary: Bool) -> Color {
        let uiColor: UIColor = if dim {
            isSecondary ? .tertiaryLabel : .secondaryLabel
        } else {
            isSecondary ? .secondaryLabel : .label
        }
        return Color(uiColor: uiColor)
    }

    private var attributedText: AttributedString {
        var result = AttributedString()
        for token in tokens {
            var span = AttributedString(token.text)
            span.foregroundColor = Self.tokenColor(dim: token.dim == true, isSecondary: isSecondary)
            result.append(span)
        }
        return result
    }
}

/// The title a card takes in Row 1's place, as `AgentCardView.heading`.
struct AgentCardHeading {
    let title: ConsoleCheckoutTitle
    /// A card of its own reads as an Agent's title; a checkout inside a
    /// repository's card, a size down and in the secondary color.
    var isProminent = false
    /// The checkout's symbol, in the card's icon column beside the title.
    let systemImage: String

    var font: Font { isProminent ? .headline : .subheadline.weight(.semibold) }
}

/// Where an Agent card puts its program mark.
enum AgentCardLead: Equatable {
    /// Before the card's rows, as an Agents list row leads.
    case row
    /// In a Workspace card's icon column, which a heading's symbol shares.
    case card
}



/// A card's lines: the title's, which ends with any right side of the row
/// slots up to the one it shows, then one line per later slot that shows
/// anything, on either side. A row whose fields all show nothing gives way:
/// its right side ends the line above, while a row configured empty keeps
/// its line for its right side. Under a heading, Row 1's status badge ends the
/// heading's line, which names the Agent as Row 1 would. By default
/// (`AgentRowLayout.defaultTrailing`) the Host ends Row 1 and the Checkout's
/// Changes totals end Row 2. A saved entry always shows its Host, whose tone
/// stands in for a status.
struct AgentCardLines: Equatable, Sendable {
    struct Line: Equatable, Sendable {
        var leading: [RenderedToken]
        var trailing: [AgentCardTrailing]
    }

    /// Ends the title's line, before the status.
    var title: [AgentCardTrailing] = []
    var details: [Line] = []

    /// `headingTakesTitle` where a heading stands in Row 1's place, so every
    /// row is a line under it. `showsHost`, `showsTotals`, and
    /// `showsStatusBadge` say whether those entries have anything to show.
    init(
        presentation: AgentCardPresentation, headingTakesTitle: Bool,
        showsHost: Bool, showsTotals: Bool, showsStatusBadge: Bool = false, requiresHost: Bool = false
    ) {
        func shown(_ entries: [AgentCardTrailing]) -> [AgentCardTrailing] {
            entries.filter { entry in
                switch entry {
                case .fields: true
                case .statusBadge: showsStatusBadge
                case .host: showsHost
                case .changes: showsTotals
                }
            }
        }
        var trailing = presentation.trailing
        func leadingTokens(for slot: Int) -> [RenderedToken] {
            guard let index = presentation.slots.firstIndex(of: slot),
                presentation.rows.indices.contains(index)
            else { return [] }
            return presentation.rows[index]
        }
        let titleSlot = headingTakesTitle ? -1 : presentation.slots.first ?? 0
        let slotCount = max(trailing.count, (presentation.slots.last ?? 0) + 1)
        if headingTakesTitle, let row = trailing.first, row.contains(.statusBadge) {
            title = shown([.statusBadge])
            trailing[0] = row.filter { $0 != .statusBadge }
        }
        title += trailing.prefix(titleSlot + 1).flatMap(shown)
        for slot in titleSlot + 1..<max(titleSlot + 1, slotCount) {
            let line = Line(
                leading: leadingTokens(for: slot),
                trailing: trailing.indices.contains(slot) ? shown(trailing[slot]) : [])
            if line.leading.isEmpty, line.trailing.isEmpty { continue }
            guard line.leading.isEmpty, presentation.emptiedSlots.contains(slot) else {
                details.append(line)
                continue
            }
            if details.isEmpty {
                title += line.trailing
            } else {
                details[details.count - 1].trailing += line.trailing
            }
        }
        if requiresHost, !places(.host) {
            if details.isEmpty { details = [Line(leading: [], trailing: [])] }
            details[0].trailing.insert(.host, at: 0)
        }
    }

    /// Whether any line ends with `entry`.
    func places(_ entry: AgentCardTrailing) -> Bool {
        title.contains(entry) || details.contains { $0.trailing.contains(entry) }
    }
}


private struct AgentTitleLineMinHeight: ViewModifier {
    @ScaledMetric(relativeTo: .caption2) private var minHeight: CGFloat = 18

    func body(content: Content) -> some View {
        content.frame(minHeight: minHeight)
    }
}

private struct SavedChatBadge: View {
    var body: some View {
        Text("Saved")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(.tertiary, lineWidth: 1))
    }
}

struct AgentStatusBadge: View {
    let status: AgentStatus

    var body: some View {
        Text(status.displayTitle ?? "")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.leading, status == .working ? 16 : 0)
            .overlay(alignment: .leading) {
                if status == .working {
                    SolvingOrbView(size: 12)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color(status.tintUIColor).opacity(0.15), in: Capsule())
            .foregroundStyle(Color(status.inkUIColor))
    }
}

#Preview {
    List {
        AgentCardView(
            agent: ConsoleAgent(
                hostID: UUID(),
                hostName: "devbox",
                agent: Agent(
                    terminalID: "term_a", kind: "claude", title: "Fix the flaky test",
                    status: .blocked, workspaceID: "w1", tabID: "w1:t1", paneID: "w1:p1",
                    cwd: "/work/proj", revision: 3),
                workspaceLabel: "proj",
                repositoryCheckout: RepositoryCheckout(
                    repoKey: "/work/proj/.git",
                    repoName: "proj",
                    repoRoot: "/work/proj",
                    checkoutPath: "/work/proj-wt",
                    isLinkedWorktree: true)))
        // No workspace in the snapshot: the Agent's own name takes the lead.
        AgentCardView(
            agent: ConsoleAgent(
                hostID: UUID(),
                hostName: "devbox",
                agent: Agent(
                    terminalID: "term_b", kind: "claude", title: "Draft the release notes",
                    status: .working, workspaceID: "w2", tabID: "w2:t1", paneID: "w2:p1",
                    cwd: "/tmp", revision: 1),
                workspaceLabel: nil,
                repositoryCheckout: nil))
    }
}
