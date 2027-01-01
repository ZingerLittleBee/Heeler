import Foundation
import HeelerCore

/// Separators are separate unstyled spans. UI consumers must display `text`
/// as plain text, including plugin values, rather than interpreting Markdown.
package struct RenderedToken: Equatable, Sendable {
    package let token: AgentRowToken?
    package let text: String
    package let fg: HexColor?
    package let bold: Bool?
    package let dim: Bool?

    package var isSeparator: Bool { token == nil }

    package static let separator = RenderedToken(token: nil, text: " · ", fg: nil, bold: nil, dim: nil)

    package init(
        token: AgentRowToken?,
        text: String,
        fg: HexColor?,
        bold: Bool?,
        dim: Bool?
    ) {
        self.token = token
        self.text = text
        self.fg = fg
        self.bold = bold
        self.dim = dim
    }
}

package enum AgentRowRenderer {
    /// `hiding` drops fields the surrounding list already shows; a row left
    /// empty gives way to the next. Where the row leads with the program's
    /// mark, `omittingMarkedKind` drops an Agent field that only spells out
    /// the kind from a row with another field on either side: a renamed
    /// Agent keeps its name, and a row of the Agent field alone keeps it.
    package static func render(
        layout: AgentRowLayout, agent: ConsoleAgent, hiding: Set<AgentRowToken> = [],
        omittingMarkedKind: Bool = false, now: Date = Date()
    ) -> [[RenderedToken]] {
        renderSlots(
            layout: layout, agent: agent, hiding: hiding, omittingMarkedKind: omittingMarkedKind, now: now
        ).map(\.tokens)
    }

    /// `render`, with the index of the row each rendered row came from.
    package static func renderSlots(
        layout: AgentRowLayout, agent: ConsoleAgent, hiding: Set<AgentRowToken> = [],
        omittingMarkedKind: Bool = false, now: Date = Date()
    ) -> [(slot: Int, tokens: [RenderedToken])] {
        let omitting = slotsOmittingAgent(layout: layout, agent: agent, omittingMarkedKind: omittingMarkedKind)
        return layout.rows(forAgentKind: agent.agent.kind).enumerated().compactMap { slot, row in
            var rendered: [RenderedToken] = []
            for configured in row {
                guard
                    let field = field(
                        configured, agent: agent, hiding: hiding, omittingAgent: omitting.contains(slot), now: now)
                else { continue }
                if !rendered.isEmpty { rendered.append(.separator) }
                rendered.append(field)
            }
            return rendered.isEmpty ? nil : (slot, rendered)
        }
    }

    /// Each Console row slot's right side (`layout.effectiveTrailing`: the
    /// saved right sides, or `defaultTrailing` with Host on Row 1 and Changes
    /// totals on Row 2). Text fields render as `render` renders them, one run
    /// between the entries the card draws: the status badge, the Host, and
    /// the Checkout's Changes totals, which it shows as its list does, so
    /// `hiding` leaves them to it.
    package static func renderTrailing(
        layout: AgentRowLayout, agent: ConsoleAgent, hiding: Set<AgentRowToken> = [],
        omittingMarkedKind: Bool = false, now: Date = Date()
    ) -> [[AgentCardTrailing]] {
        let sides = layout.effectiveTrailing
        let omitting = slotsOmittingAgent(layout: layout, agent: agent, omittingMarkedKind: omittingMarkedKind)
        let slots = AgentRowSlot.slotRows(Array(sides.prefix(AgentRowLayout.maximumConsoleRows)))
        return slots.enumerated().map { slot, row in
            var entries: [AgentCardTrailing] = []
            var fields: [RenderedToken] = []
            for configured in row {
                if let drawn = AgentCardTrailing(drawing: configured.token) {
                    if !fields.isEmpty { entries.append(.fields(fields)) }
                    fields = []
                    entries.append(drawn)
                } else {
                    guard let field = field(
                        configured, agent: agent, hiding: hiding, omittingAgent: omitting.contains(slot), now: now)
                    else { continue }
                    if !fields.isEmpty { fields.append(.separator) }
                    fields.append(field)
                }
            }
            if !fields.isEmpty { entries.append(.fields(fields)) }
            return entries
        }
    }

    private static func field(
        _ configured: AgentRowStyledToken, agent: ConsoleAgent, hiding: Set<AgentRowToken>, omittingAgent: Bool,
        now: Date
    ) -> RenderedToken? {
        guard !hiding.contains(configured.token), !(omittingAgent && configured.token == .agent),
            let text = value(for: configured.token, agent: agent, now: now),
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return RenderedToken(
            token: configured.token, text: text, fg: configured.fg, bold: configured.bold, dim: configured.dim)
    }

    /// The row slots whose Agent field gives way to the mark: those with
    /// another field on either side. What the card draws on the right does
    /// not count, as the list's own Host and totals never did. Judged
    /// before `hiding`: a field the card shows elsewhere still keeps the
    /// kind off its row.
    private static func slotsOmittingAgent(
        layout: AgentRowLayout, agent: ConsoleAgent, omittingMarkedKind: Bool
    ) -> Set<Int> {
        guard omittingMarkedKind, spellsOutMarkedKind(agent) else { return [] }
        let rows = layout.rows(forAgentKind: agent.agent.kind)
        let sides = layout.trailing ?? []
        return Set((0..<max(rows.count, sides.count)).filter { slot in
            let right = sides.indices.contains(slot) ? sides[slot] : []
            let fields = (rows.indices.contains(slot) ? rows[slot] : [])
                + right.filter { AgentCardTrailing(drawing: $0.token) == nil }
            return fields.contains { configured in
                configured.token != .agent
                    && value(for: configured.token, agent: agent, now: Date()).flatMap(nonempty) != nil
            }
        })
    }

    /// The Agent field reads only the kind, which the kind's mark names.
    private static func spellsOutMarkedKind(_ row: ConsoleAgent) -> Bool {
        let kind = row.agent.kind.trimmingCharacters(in: .whitespacesAndNewlines)
        return AgentKindMark.names(kind: kind)
            && row.agent.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(kind) == .orderedSame
    }

    private static func value(for token: AgentRowToken, agent row: ConsoleAgent, now: Date) -> String? {
        switch token {
        case .stateIcon, .stateText: nil // The Status Badge field or the ring shows both.
        case .workspace: row.workspaceLabel
        case .tab: row.showsTabLabel ? row.tabLabel : nil
        case .pane: row.agent.paneTitle ?? row.paneLabel
        case .agent: row.agent.displayName
        case .terminalTitle: row.agent.terminalTitle
        case .terminalTitleStripped: row.agent.terminalTitleStripped
        case .host: nonempty(row.hostName)
        case .backend: row.backend?.rawValue
        case .status: row.agent.status.displayTitle.flatMap(nonempty)
        case .directory: nonempty(row.agent.cwd).map(RemoteHostPath.lastComponent(of:))
        case .path: nonempty(row.displayCwd)
        case .launchPreset: row.agent.tokens[token.rawValue]
        case .statusBadge, .changes: nil // The card draws these, never as text.
        case .paneID: nonempty(paneID(of: row))
        case .statusSince: row.statusChangedAt.map { elapsed(since: $0, now: now) }
        case .repo: (row.repoName ?? row.checkoutFolder).flatMap(nonempty)
        case .agentKind: nonempty(row.agent.kind)
        case .branch: row.branch.flatMap(nonempty)
        case .custom(let name), .label(let name): row.agent.tokens[name]
        }
    }

    package static func elapsed(since: Date, now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(since)))
        let unit: (Duration.UnitsFormatStyle.Unit, Int) =
            seconds >= 86_400 ? (.days, 86_400) : seconds >= 3_600 ? (.hours, 3_600) : (.minutes, 60)
        return Duration.seconds(seconds / unit.1 * unit.1)
            .formatted(.units(allowed: [unit.0], width: .narrow, zeroValueUnits: .show(length: 1)))
    }

    private static func paneID(of row: ConsoleAgent) -> String {
        guard row.backend == .rex else { return row.agent.paneID }
        return row.agent.paneID.split(separator: "/").map { String($0.suffix(6)) }.joined(separator: "/")
    }

    private static func nonempty(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
