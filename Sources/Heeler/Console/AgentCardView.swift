import SwiftUI
import UIKit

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
                // Whole at any text size; the title truncates instead.
                SavedChatBadge()
                    .fixedSize()
            }
        }
    }

    /// Whether the totals have anything to show; a line that would hold
    /// only them appears only then.
    private var showsTotals: Bool {
        totalsSource.map { ChangesRowTotals(source: $0).hasTotals } ?? false
    }

    private func resolvedLines(for presentation: AgentCardPresentation) -> AgentCardLines {
        let headingTakesTitle = heading != nil
        let showsHost = showsHostText
        let showsBadge = showsStatusBadge
        let requiresHost = saved != nil
        guard totalsSource != nil else {
            return AgentCardLines(
                presentation: presentation, headingTakesTitle: headingTakesTitle,
                showsHost: showsHost, showsTotals: false, showsStatusBadge: showsBadge,
                requiresHost: requiresHost)
        }
        let withoutTotals = AgentCardLines(
            presentation: presentation, headingTakesTitle: headingTakesTitle,
            showsHost: showsHost, showsTotals: false, showsStatusBadge: showsBadge,
            requiresHost: requiresHost)
        let withTotals = AgentCardLines(
            presentation: presentation, headingTakesTitle: headingTakesTitle,
            showsHost: showsHost, showsTotals: true, showsStatusBadge: showsBadge,
            requiresHost: requiresHost)
        if Self.canDeferTotalsObservation(withoutTotals: withoutTotals, withTotals: withTotals) {
            return withTotals
        }
        return showsTotals ? withTotals : withoutTotals
    }

    /// True when `.changes` sits at the end of a non-empty detail line with no
    /// preceding trailing sibling, so `ChangesRowTotals` alone can observe
    /// `ChangesStore.phase` without invalidating `AgentCardView.body` or
    /// changing the card's line count.
    private static func canDeferTotalsObservation(
        withoutTotals: AgentCardLines, withTotals: AgentCardLines
    ) -> Bool {
        let titleDefers =
            withoutTotals.title == withTotals.title
            || (withoutTotals.title.isEmpty && withTotals.title == [.changes])
        guard titleDefers,
            withoutTotals.details.count == withTotals.details.count
        else { return false }
        for (without, with) in zip(withoutTotals.details, withTotals.details) where without != with {
            guard !with.leading.isEmpty, without.trailing.isEmpty, with.trailing == [.changes]
            else { return false }
        }
        return true
    }

    /// The lines under the title. `titleLine` is the one holding Row 1 under
    /// a card's heading, which reads as Row 1 does on the card's other rows.
    ///
    /// SwiftUI can build these lines on its async render thread, as it built
    /// the file counts in `ChangesRowTotals.fileCounts(_:style:)` (#471), so
    /// the content is `@Sendable` and builds each line in `MainActorContent`.
    func detailLineViews(
        _ lines: [AgentCardLines.Line], titleLine: Int? = nil
    ) -> ForEach<[(offset: Int, element: AgentCardLines.Line)], Int, some View> {
        ForEach(Array(lines.enumerated()), id: \.offset) { @Sendable index, line in
            let isTitle = index == titleLine
            MainActorContent {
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
        }
    }

    /// A line's right side, which keeps its width: the line's own fields
    /// truncate first. `isOwnLine` where nothing leads the line, whose Host
    /// gives way to the totals.
    private func trailingView(_ entries: [AgentCardTrailing], isOwnLine: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            trailingEntryViews(entries, isOwnLine: isOwnLine)
        }
        .layoutPriority(1)
    }

    /// Text entries read apart by a separator, the totals by a gap. The
    /// Host and the totals keep their width before the text fields. Built
    /// as `detailLineViews` builds its lines.
    func trailingEntryViews(
        _ entries: [AgentCardTrailing], isOwnLine: Bool = false
    ) -> ForEach<[(offset: Int, element: AgentCardTrailing)], Int, some View> {
        ForEach(Array(entries.enumerated()), id: \.offset) { @Sendable index, entry in
            let followsText = index > 0 && entries[index - 1].isText && entry.isText
            let priority: Double = switch entry {
            case .fields: 0
            case .host: isOwnLine ? 0 : 1
            case .statusBadge, .changes: 1
            }
            MainActorContent {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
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
        }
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

    /// A saved entry keeps its Host, whose tone stands in for a status.
    private var showsHostText: Bool { showsHost || saved != nil }

    @ViewBuilder
    private var hostText: some View {
        if let saved {
            // The Host's state beside its name, in its tone, so a saved row
            // says which machine it waits for and how that is going.
            HStack(spacing: 4) {
                HostToneBadge(tone: saved.tone)
                    .frame(width: 7, height: 7)
                Text(verbatim: agent.hostName)
                    .foregroundStyle(saved.tone.tint)
            }
            .font(.caption)
            .lineLimit(1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(agent.hostName), \(saved.text)"))
        } else {
            Text(verbatim: agent.hostName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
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
        if isOnCard { return AgentCardView.cardTitleFont }
        return isSaved ? .body.weight(.medium) : .headline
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

    var body: some View {
        Text(attributedText)
    }

    private var attributedText: AttributedString {
        var result = AttributedString()
        for token in tokens {
            var span = AttributedString(token.text)
            let color: UIColor = if token.dim == true {
                isSecondary ? .tertiaryLabel : .secondaryLabel
            } else {
                isSecondary ? .secondaryLabel : .label
            }
            span.foregroundColor = Color(uiColor: color)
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
        let leading = Dictionary(
            zip(presentation.slots, presentation.rows), uniquingKeysWith: { first, _ in first })
        let titleSlot = headingTakesTitle ? -1 : presentation.slots.first ?? 0
        let slotCount = max(trailing.count, (presentation.slots.last ?? 0) + 1)
        if headingTakesTitle, let row = trailing.first, row.contains(.statusBadge) {
            title = shown([.statusBadge])
            trailing[0] = row.filter { $0 != .statusBadge }
        }
        title += trailing.prefix(titleSlot + 1).flatMap(shown)
        for slot in titleSlot + 1..<max(titleSlot + 1, slotCount) {
            let line = Line(
                leading: leading[slot] ?? [],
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


/// Ends a saved Chat entry's title, which has no status capsule: outlined
/// where every status is filled, so it never reads as one.
private struct SavedChatBadge: View {
    var body: some View {
        Text("Saved")
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(Capsule().strokeBorder(.tertiary, lineWidth: 1))
    }
}

/// Status rendered as a tinted capsule; Blocked gets the loudest color
/// because it is the one asking for the user. Working keeps a live solving
/// orb inside the capsule — a still badge cannot tell a busy Agent from a
/// finished one at a glance.
struct AgentStatusBadge: View {
    let status: AgentStatus

    var body: some View {
        HStack(spacing: 4) {
            if status == .working {
                SolvingOrbView(size: 12)
                    .accessibilityHidden(true)
            }
            Text(status.displayTitle ?? "")
                .font(.caption2.weight(.semibold))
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
