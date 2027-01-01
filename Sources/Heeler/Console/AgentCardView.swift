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
    var stacksTrailing = false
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

    private func presentation(now: Date) -> AgentCardPresentation {
        if !layout.shows(.statusSince), !readsCheckout, let precomputedPresentation {
            return precomputedPresentation
        }
        return AgentCardPresentation(
            agent: agentWithCheckout, layout: layout, hiding: hiddenTokens, leadsWithMark: true, now: now)
    }

    private var readsCheckout: Bool { layout.shows(.branch) || layout.shows(.repo) }

    private var agentWithCheckout: ConsoleAgent {
        guard readsCheckout, case .loaded(let checkout) = changes?.phase else { return agent }
        var shown = agent
        shown.checkoutFolder = RemoteHostPath.lastComponent(
            of: String(decoding: checkout.checkout.topLevel, as: UTF8.self))
        if case .named(let name) = checkout.head.branch { shown.branch = name }
        return shown
    }

    private var mark: AgentKindMark { AgentKindMark(kind: agent.agent.kind) }

    /// A saved entry has no status of its own, and a status without a title
    /// has no capsule.
    private var showsStatusBadge: Bool { agent.agent.status.displayTitle != nil }

    @ViewBuilder
    var body: some View {
        if let since = agent.statusChangedAt, layout.shows(.statusSince) {
            TimelineView(.periodic(from: since, by: 60)) { context in
                card(now: context.date)
            }
        } else {
            card(now: Date())
        }
    }

    private func card(now: Date) -> some View {
        let _ = PerfTrace.count("AgentCardView.body")
        let presentation = presentation(now: now)
        var lines = resolvedLines(for: presentation)
        let speaksStatus = !lines.places(.statusBadge)
        let footer = stacksTrailing ? lines.takeTrailing() : []
        let trailingContext = AgentCardTrailingContext(
            hostName: agent.hostName,
            saved: saved,
            status: agent.agent.status,
            totalsSource: totalsSource)
        return Group {
            if let heading, lead == .card {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .center, spacing: cardColumn.spacing) {
                        ConsoleWorkspaceCardIcon(systemName: heading.systemImage)
                        AgentCardTitleLine(
                            heading: heading,
                            titleTokens: presentation.rows.first ?? [],
                            qualifier: qualifier,
                            isPinned: isPinned,
                            isSaved: saved != nil,
                            isOnCard: true,
                            trailing: lines.title,
                            trailingContext: trailingContext)
                    }
                    HStack(alignment: .center, spacing: cardColumn.spacing) {
                        AgentCardMarkView(
                            mark: mark,
                            status: agent.agent.status,
                            side: cardColumn.value,
                            speaksStatus: speaksStatus)
                        VStack(alignment: .leading, spacing: 6) {
                            AgentCardDetailLines(
                                lines: lines.details,
                                titleLine: lines.details.firstIndex { !$0.leading.isEmpty },
                                isSaved: saved != nil,
                                trailingContext: trailingContext)
                        }
                    }
                }
            } else {
                HStack(alignment: .center, spacing: lead == .card ? cardColumn.spacing : Self.rowLeadSpacing) {
                    AgentCardMarkView(
                        mark: mark,
                        status: agent.agent.status,
                        side: leadSide,
                        speaksStatus: speaksStatus)
                    VStack(alignment: .leading, spacing: 6) {
                        AgentCardTitleLine(
                            heading: heading,
                            titleTokens: presentation.rows.first ?? [],
                            qualifier: qualifier,
                            isPinned: isPinned,
                            isSaved: saved != nil,
                            isOnCard: lead == .card,
                            lineLimit: stacksTrailing ? 2 : 1,
                            trailing: lines.title,
                            trailingContext: trailingContext)
                        AgentCardDetailLines(
                            lines: lines.details,
                            titleLine: nil,
                            isSaved: saved != nil,
                            trailingContext: trailingContext)
                        if !footer.isEmpty {
                            AgentCardTrailingView(entries: footer, isOwnLine: true, context: trailingContext)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .padding(.bottom, CGFloat(min(layout.rowGap, 3)) * 8)
    }

    private var leadSide: CGFloat {
        switch lead {
        case .row: Self.rowAvatarDiameter
        case .card: cardColumn.value
        }
    }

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
}

@MainActor
private struct AgentCardTrailingContext {
    let hostName: String
    let saved: HostReadiness?
    let status: AgentStatus
    let totalsSource: ChangesRowTotals.Source?
}

private struct AgentCardMarkView: View {
    let mark: AgentKindMark
    let status: AgentStatus
    let side: CGFloat
    let speaksStatus: Bool

    var body: some View {
        let spoken = speaksStatus ? status.displayTitle : nil
        AgentStatusAvatar(mark: mark, status: status, diameter: side)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: [mark.label, spoken].compactMap { $0 }.joined(separator: ", ")))
    }
}

private struct AgentCardTitleLine: View {
    let heading: AgentCardHeading?
    let titleTokens: [RenderedToken]
    let qualifier: String?
    let isPinned: Bool
    let isSaved: Bool
    let isOnCard: Bool
    var lineLimit = 1
    let trailing: [AgentCardTrailing]
    let trailingContext: AgentCardTrailingContext

    var body: some View {
        HStack(alignment: .center) {
            if let heading {
                ConsoleCheckoutTitleText(title: heading.title, font: heading.font, isQuiet: !heading.isProminent)
            } else {
                AgentCardTitle(
                    tokens: titleTokens,
                    qualifier: qualifier,
                    isSaved: isSaved,
                    isOnCard: isOnCard,
                    lineLimit: lineLimit)
            }
            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .layoutPriority(1)
                    .accessibilityLabel("Pinned")
            }
            Spacer(minLength: 8)
            if !trailing.isEmpty {
                AgentCardTrailingView(entries: trailing, isOwnLine: false, context: trailingContext)
            }
            if isSaved {
                SavedChatBadge()
                    .fixedSize()
            }
        }
        .modifier(AgentTitleLineMinHeight())
    }
}

private struct AgentCardDetailLines: View {
    let lines: [AgentCardLines.Line]
    let titleLine: Int?
    let isSaved: Bool
    let trailingContext: AgentCardTrailingContext

    @ViewBuilder
    var body: some View {
        if lines.count <= 3 {
            if !lines.isEmpty {
                AgentCardDetailLineRow(
                    line: lines[0],
                    isTitle: titleLine == 0,
                    isSaved: isSaved,
                    trailingContext: trailingContext)
            }
            if lines.count > 1 {
                AgentCardDetailLineRow(
                    line: lines[1],
                    isTitle: titleLine == 1,
                    isSaved: isSaved,
                    trailingContext: trailingContext)
            }
            if lines.count > 2 {
                AgentCardDetailLineRow(
                    line: lines[2],
                    isTitle: titleLine == 2,
                    isSaved: isSaved,
                    trailingContext: trailingContext)
            }
        } else {
            ForEach(Array(lines.enumerated()), id: \.offset) { @Sendable index, line in
                MainActorContent {
                    AgentCardDetailLineRow(
                        line: line,
                        isTitle: index == titleLine,
                        isSaved: isSaved,
                        trailingContext: trailingContext)
                }
            }
        }
    }
}

private struct AgentCardDetailLineRow: View {
    let line: AgentCardLines.Line
    let isTitle: Bool
    let isSaved: Bool
    let trailingContext: AgentCardTrailingContext

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if !line.leading.isEmpty {
                AgentRowText(tokens: line.leading, isSecondary: !isTitle || isSaved)
                    .font(isTitle ? AgentCardView.cardTitleFont : .caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if !line.trailing.isEmpty {
                Spacer(minLength: line.leading.isEmpty ? 0 : 8)
                AgentCardTrailingView(
                    entries: line.trailing,
                    isOwnLine: line.leading.isEmpty,
                    context: trailingContext)
            }
        }
    }
}

private struct AgentCardTrailingView: View {
    let entries: [AgentCardTrailing]
    let isOwnLine: Bool
    let context: AgentCardTrailingContext

    @ViewBuilder
    var body: some View {
        if entries.count == 1, let entry = entries.first {
            AgentCardTrailingEntry(entry: entry, context: context)
                .layoutPriority(1)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                AgentCardTrailingEntryList(
                    entries: entries,
                    isOwnLine: isOwnLine,
                    context: context)
            }
            .layoutPriority(1)
        }
    }
}

private struct AgentCardTrailingEntryList: View {
    let entries: [AgentCardTrailing]
    let isOwnLine: Bool
    let context: AgentCardTrailingContext

    @ViewBuilder
    var body: some View {
        if entries.count <= 3 {
            AgentCardTrailingEntryItem(
                entry: entries[0],
                index: 0,
                followsText: false,
                isOwnLine: isOwnLine,
                context: context)
            AgentCardTrailingEntryItem(
                entry: entries[1],
                index: 1,
                followsText: entries[0].isText && entries[1].isText,
                isOwnLine: isOwnLine,
                context: context)
            if entries.count > 2 {
                AgentCardTrailingEntryItem(
                    entry: entries[2],
                    index: 2,
                    followsText: entries[1].isText && entries[2].isText,
                    isOwnLine: isOwnLine,
                    context: context)
            }
        } else {
            ForEach(Array(entries.enumerated()), id: \.offset) { @Sendable index, entry in
                MainActorContent {
                    AgentCardTrailingEntryItem(
                        entry: entry,
                        index: index,
                        followsText: index > 0 && entries[index - 1].isText && entry.isText,
                        isOwnLine: isOwnLine,
                        context: context)
                }
            }
        }
    }
}

private struct AgentCardTrailingEntryItem: View {
    let entry: AgentCardTrailing
    let index: Int
    let followsText: Bool
    let isOwnLine: Bool
    let context: AgentCardTrailingContext

    private var priority: Double {
        switch entry {
        case .fields: 0
        case .host: isOwnLine ? 0 : 1
        case .statusBadge, .changes: 1
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            if followsText {
                Text(verbatim: RenderedToken.separator.text)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            AgentCardTrailingEntry(entry: entry, context: context)
        }
        .padding(.leading, index > 0 && !followsText ? 8 : 0)
        .layoutPriority(priority)
    }
}

private struct AgentCardTrailingEntry: View {
    let entry: AgentCardTrailing
    let context: AgentCardTrailingContext

    @ViewBuilder
    var body: some View {
        switch entry {
        case .fields(let tokens):
            AgentRowText(tokens: tokens, isSecondary: true)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .host:
            AgentCardHostText(hostName: context.hostName, saved: context.saved)
        case .statusBadge:
            AgentStatusBadge(status: context.status)
                .fixedSize()
        case .changes:
            if let totalsSource = context.totalsSource {
                ChangesRowTotals(source: totalsSource)
            }
        }
    }
}

private struct AgentCardHostText: View {
    let hostName: String
    let saved: HostReadiness?

    var body: some View {
        Text(verbatim: hostName)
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
                Text(verbatim: saved.map { "\(hostName), \($0.text)" } ?? hostName))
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
    var lineLimit = 1

    private var font: Font {
        isOnCard ? AgentCardView.cardTitleFont : .headline
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            AgentRowText(tokens: tokens, isSecondary: isSaved)
                .lineLimit(lineLimit)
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

    @Environment(\.searchHighlight) private var searchHighlight

    @ViewBuilder
    var body: some View {
        if tokens.isEmpty {
            Text(verbatim: "")
        } else if !searchHighlight.isEmpty {
            Text(attributedText)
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
        result.highlight(searchHighlight)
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

    var title: [AgentCardTrailing] = []
    var details: [Line] = []

    /// `headingTakesTitle` where a heading stands in Row 1's place, so every
    /// row is a line under it. `showsHost`, `showsTotals`, and
    /// `showsStatusBadge` say whether those entries have anything to show.
    init(
        presentation: AgentCardPresentation, headingTakesTitle: Bool,
        showsHost: Bool, showsTotals: Bool, showsStatusBadge: Bool = false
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
    }

    mutating func takeTrailing() -> [AgentCardTrailing] {
        let taken = title + details.flatMap(\.trailing)
        title = []
        details = details.filter { !$0.leading.isEmpty }.map { Line(leading: $0.leading, trailing: []) }
        return taken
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
