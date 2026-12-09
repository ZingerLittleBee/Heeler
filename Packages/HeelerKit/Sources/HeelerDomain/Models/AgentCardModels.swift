import Foundation
import HeelerExtensionCore
import HeelerCore

package struct AgentCardPresentation: Equatable, Sendable {
    package let rows: [[RenderedToken]]
    package let slots: [Int]
    package let emptiedSlots: Set<Int>
    package let trailing: [[AgentCardTrailing]]
    package let isMarked: Bool

    package var headline: String { rows.first?.map(\.text).joined() ?? String(localized: "Agent") }
    package var additionalRows: [String] { rows.dropFirst().map { $0.map(\.text).joined() } }

    package init(
        agent: ConsoleAgent, layout: AgentRowLayout = .heelerDefault, hiding: Set<AgentRowToken> = [],
        leadsWithMark: Bool = false
    ) {
        isMarked = leadsWithMark && AgentKindMark.names(kind: agent.agent.kind)
        var omitsMarkedKind = leadsWithMark
        var rendered = AgentRowRenderer.renderSlots(
            layout: layout, agent: agent, hiding: hiding, omittingMarkedKind: omitsMarkedKind)
        if rendered.isEmpty, leadsWithMark {
            omitsMarkedKind = false
            rendered = AgentRowRenderer.renderSlots(layout: layout, agent: agent, hiding: hiding)
        }
        if rendered.isEmpty {
            let name = agent.agent.displayName
            rows = [[RenderedToken(
                token: .agent,
                text: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(localized: "Agent") : name,
                fg: nil, bold: nil, dim: nil)]]
            slots = [0]
        } else {
            rows = rendered.map(\.tokens)
            slots = rendered.map(\.slot)
        }
        let configured = layout.rows(forAgentKind: agent.agent.kind).enumerated().filter { !$0.element.isEmpty }
        emptiedSlots = Set(configured.map(\.offset)).subtracting(slots)
        trailing = AgentRowRenderer.renderTrailing(
            layout: layout, agent: agent, hiding: hiding, omittingMarkedKind: omitsMarkedKind)
    }

    package var switcherTitle: String {
        let singleLine = headline.components(separatedBy: .newlines).joined(separator: " ")
        return singleLine.count > 48 ? String(singleLine.prefix(47)) + "…" : singleLine
    }

    package func namesAgent(inFirst rowCount: Int) -> Bool {
        isMarked || rows.prefix(rowCount).contains { row in row.contains { $0.token == .agent } }
    }

    package var cardNamesAgent: Bool {
        namesAgent(inFirst: rows.count) || trailing.joined().contains { entry in
            guard case .fields(let tokens) = entry else { return false }
            return tokens.contains { $0.token == .agent }
        }
    }
}

package enum AgentCardTrailing: Equatable, Sendable {
    case fields([RenderedToken])
    case statusBadge
    case host
    case changes

    package init?(drawing token: AgentRowToken) {
        switch token {
        case .statusBadge: self = .statusBadge
        case .host: self = .host
        case .changes: self = .changes
        default: return nil
        }
    }

    package var isText: Bool {
        switch self {
        case .fields, .host: true
        case .statusBadge, .changes: false
        }
    }
}

package enum AgentTitleQualifier {
    package struct Shown {
        package let title: String
        package let namesAgent: Bool

        package init(
            title: String,
            namesAgent: Bool
        ) {
            self.title = title
            self.namesAgent = namesAgent
        }
    }

    package static func qualifiers(
        for agents: [ConsoleAgent], shown: (ConsoleAgent) -> Shown
    ) -> [ConsoleAgent.ID: String] {
        let entries = agents.map {
            (id: $0.id, shown: shown($0), program: AgentNotificationIdentity.kindLabel($0.agent.kind))
        }
        let programsByTitle = Dictionary(grouping: entries, by: \.shown.title)
            .mapValues { Set($0.map(\.program)) }
        var qualifiers: [ConsoleAgent.ID: String] = [:]
        for entry in entries where !entry.shown.namesAgent {
            guard let programs = programsByTitle[entry.shown.title], programs.count > 1 else {
                continue
            }
            qualifiers[entry.id] = entry.program
        }
        return qualifiers
    }
}

