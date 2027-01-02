import Foundation

/// Field names. herdr sidebar.json builtins and `$custom` plugin keys, plus
/// Heeler-only names (`host`, `backend`, `status`, `directory`, `path`, and the
/// right side's `status_badge` and `changes`) that exist in the app layout, not
/// as authored plugin fields. A herdr-core Terminal's labels are fields too, as
/// `label:<key>`.
///
/// `state_icon` still parses so herdr snapshots and older saved layouts keep
/// decoding, but Console layouts drop it (`normalizedForConsole`) and the
/// Field Editor never offers it: the Status Badge field or the Status Ring
/// shows the status.
package enum AgentRowToken: RawRepresentable, Codable, Hashable, Sendable {
    case stateIcon, stateText, workspace, tab, pane, agent
    case terminalTitle, terminalTitleStripped
    case host, backend, status, directory, path, launchPreset, statusBadge, changes
    case paneID, statusSince, repo, agentKind, branch
    case custom(String)
    case label(String)

    /// herdr fields the Field Editor offers. Excludes `state_icon`.
    package static let herdrBuiltins: [Self] = [
        .stateText, .workspace, .tab, .pane, .agent,
        .terminalTitle, .terminalTitleStripped,
    ]

    package static let heelerBuiltins: [Self] = [
        .host, .backend, .status, .directory, .path, .launchPreset,
        .statusSince, .paneID, .repo, .agentKind, .branch,
    ]

    package static let consoleOnlyBuiltins: [Self] = [.statusSince, .paneID, .repo, .agentKind, .branch]

    package static let builtins: [Self] = herdrBuiltins + heelerBuiltins

    /// A Terminal's label as a field; nil for a key core would refuse (empty,
    /// or holding `=`) or one a row cannot show.
    package static func terminalLabel(_ key: String) -> Self? {
        guard !key.isEmpty, key.utf8.count <= 64, !key.contains("="),
            key.contains(where: { !$0.isWhitespace }),
            !key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return .label(key)
    }

    /// Heeler fields only a row's right side offers: the status capsule and
    /// the Checkout's Changes totals draw as themselves, never as text
    /// inside a row.
    package static let trailingOnlyBuiltins: [Self] = [.statusBadge, .changes]

    package init?(rawValue: String) {
        switch rawValue {
        case "state_icon": self = .stateIcon
        case "state_text": self = .stateText
        case "workspace": self = .workspace
        case "tab": self = .tab
        case "pane": self = .pane
        case "agent": self = .agent
        case "terminal_title": self = .terminalTitle
        case "terminal_title_stripped": self = .terminalTitleStripped
        case "host": self = .host
        case "backend": self = .backend
        case "status": self = .status
        case "directory": self = .directory
        case "path": self = .path
        case "launch_preset": self = .launchPreset
        case "status_badge": self = .statusBadge
        case "changes": self = .changes
        case "pane_id": self = .paneID
        case "status_since": self = .statusSince
        case "repo": self = .repo
        case "agent_kind": self = .agentKind
        case "branch": self = .branch
        default:
            if rawValue.hasPrefix("label:") {
                guard let label = Self.terminalLabel(String(rawValue.dropFirst("label:".count))) else {
                    return nil
                }
                self = label
                return
            }
            guard rawValue.first == "$" else { return nil }
            let name = rawValue.dropFirst()
            guard (1...32).contains(name.utf8.count), name.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0)
                    || (48...57).contains($0) || $0 == 95 || $0 == 45
            }) else { return nil }
            self = .custom(String(name))
        }
    }

    package var rawValue: String {
        switch self {
        case .stateIcon: "state_icon"
        case .stateText: "state_text"
        case .workspace: "workspace"
        case .tab: "tab"
        case .pane: "pane"
        case .agent: "agent"
        case .terminalTitle: "terminal_title"
        case .terminalTitleStripped: "terminal_title_stripped"
        case .host: "host"
        case .backend: "backend"
        case .status: "status"
        case .directory: "directory"
        case .path: "path"
        case .launchPreset: "launch_preset"
        case .statusBadge: "status_badge"
        case .changes: "changes"
        case .paneID: "pane_id"
        case .statusSince: "status_since"
        case .repo: "repo"
        case .agentKind: "agent_kind"
        case .branch: "branch"
        case .custom(let name): "$\(name)"
        case .label(let key): "label:\(key)"
        }
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let name = try container.decode(String.self)
        guard let token = Self(rawValue: name) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown row token")
        }
        self = token
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

/// A validated sRGB color, independent of SwiftUI/UIKit. Only #RGB and
/// #RRGGBB are accepted. Keep the original spelling for snapshot consumers.
package struct HexColor: Codable, Hashable, Sendable {
    package let rawValue: String
    package let red: UInt8
    package let green: UInt8
    package let blue: UInt8

    package init?(_ value: String) {
        guard value.first == "#", value.utf8.count == 4 || value.utf8.count == 7 else { return nil }
        let digits = value.dropFirst()
        guard digits.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return nil }
        let expanded = digits.count == 3 ? digits.map { "\($0)\($0)" }.joined() : String(digits)
        guard let rgb = UInt32(expanded, radix: 16) else { return nil }
        rawValue = value
        red = UInt8((rgb >> 16) & 0xff)
        green = UInt8((rgb >> 8) & 0xff)
        blue = UInt8(rgb & 0xff)
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let color = Self(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid hex color")
        }
        self = color
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

package struct AgentRowStyledToken: Codable, Equatable, Sendable {
    package var token: AgentRowToken
    package var fg: HexColor?
    package var bold: Bool?
    package var dim: Bool?

    package init(_ token: AgentRowToken, fg: HexColor? = nil, bold: Bool? = nil, dim: Bool? = nil) {
        self.token = token
        self.fg = fg
        self.bold = bold
        self.dim = dim
    }
}

package typealias AgentRow = [AgentRowStyledToken]

package enum AgentRowLayoutError: Error, Equatable {
    case tooManyRows, tooManyTokens, invalidRowGap, invalidToken
}

/// One complete choice of rows, including per-kind replacements. Row gap is
/// the gap between Agent entries, never between rows within an entry.
///
/// `maximumRows` bounds what the wire and the persisted catalog accept, so
/// herdr snapshots and older saves still decode. The Console itself shows
/// three fixed row slots (`AgentRowSlot`); `normalizedForConsole` reduces any
/// layout to that shape.
package struct AgentRowLayout: Codable, Equatable, Sendable {
    package static let maximumRows = 16
    package static let maximumTokensPerRow = 16
    /// Console row slots: Row 1 and Row 2 follow herdr, Row 3 is Heeler's.
    package static let maximumConsoleRows = 3
    /// herdr's default sidebar rows without `machine`, used when a `sidebar.json`
    /// snapshot omits `sidebar.agents`. herdr 0.9.0 and later add `machine`
    /// after `state_icon`, which Heeler does not render. Still carries
    /// `state_icon`; the Console never does.
    package static let heelerDefault = AgentRowLayout(rows: [
        [.init(.stateIcon), .init(.workspace), .init(.tab)], [.init(.agent)],
    ])
    /// Where Heeler starts when a Host follows no plugin or has no plugin
    /// snapshot: two rows, `terminal_title_stripped` (with `host` on the right)
    /// then `workspace` (with `changes` on the right).
    package static let consoleDefault = AgentRowLayout(rows: [
        [.init(.terminalTitleStripped)], [.init(.workspace)],
    ])

    package var rowGap: Int
    package var rows: [AgentRow]
    package var rowsByAgent: [String: [AgentRow]]
    /// The fields that end each Console row slot on the right, index-aligned
    /// with the slots. Heeler's own: herdr never sends them, and Sync from
    /// plugin keeps them. Nil uses `defaultTrailing` (Host on Row 1, Changes
    /// totals on Row 2).
    package var trailing: [AgentRow]?

    /// What the Console and the editor start from for a layout whose right
    /// side was not saved: Host on Row 1, Changes totals on Row 2.
    package static let defaultTrailing: [AgentRow] = [[.init(.host)], [.init(.changes)], []]

    /// Each Console row slot's right side: `trailing` where chosen, else
    /// `defaultTrailing` less any field the slot already holds on the left.
    package var effectiveTrailing: [AgentRow] {
        trailing ?? Self.defaultTrailing.enumerated().map { slot, defaults in
            let left = rows.indices.contains(slot) ? rows[slot] : []
            return defaults.filter { field in !left.contains { $0.token == field.token } }
        }
    }

    package init(
        rows: [AgentRow], rowGap: Int = 0, rowsByAgent: [String: [AgentRow]] = [:],
        trailing: [AgentRow]? = nil
    ) {
        self.rows = rows
        self.rowGap = rowGap
        self.rowsByAgent = rowsByAgent
        self.trailing = trailing
    }

    package func rows(forAgentKind kind: String) -> [AgentRow] {
        rowsByAgent[kind] ?? rows
    }

    /// The Console shape: at most `maximumConsoleRows` rows on each side, no
    /// `state_icon` (the Status Badge field or the ring shows it), no right-side
    /// field on the left (installed plugins drop a Live Activity layout
    /// with a field they do not know), and no per-kind overrides: every
    /// Agent on a Host shares the same rows, so herdr's `rows_by_agent` is
    /// decoded but never applied. Row gap and every other field style stay
    /// as they are.
    package func normalizedForConsole() -> AgentRowLayout {
        func console(_ rows: [AgentRow], dropping dropped: [AgentRowToken]) -> [AgentRow] {
            rows.prefix(Self.maximumConsoleRows).map { row in row.filter { !dropped.contains($0.token) } }
        }
        return AgentRowLayout(
            rows: console(rows, dropping: [.stateIcon] + AgentRowToken.trailingOnlyBuiltins),
            rowGap: rowGap,
            trailing: trailing.map { console($0, dropping: [.stateIcon]) })
    }

    /// These fields with no Terminal label on any row's left side.
    package func droppingTerminalLabels() -> AgentRowLayout {
        var kept = self
        kept.rows = rows.map { row in
            row.filter {
                if case .label = $0.token { false } else { true }
            }
        }
        return kept
    }

    package func droppingConsoleOnlyFields() -> AgentRowLayout {
        var kept = self
        kept.rows = rows.map { row in
            row.filter { !AgentRowToken.consoleOnlyBuiltins.contains($0.token) }
        }
        return kept
    }

    package func shows(_ token: AgentRowToken) -> Bool {
        (rows + effectiveTrailing).joined().contains { $0.token == token }
    }

    /// Import only herdr's first two rows. The third belongs to Heeler;
    /// new layouts keep it empty, while sync supplies the user's row.
    package func withHeelerRow(_ thirdRow: AgentRow = []) -> AgentRowLayout {
        var imported = normalizedForConsole()
        imported.rows = Array(AgentRowSlot.slotRows(imported.rows).prefix(AgentRowSlot.herdrRowCount))
            + [thirdRow]
        return imported
    }

    /// Console layouts hold at most `maximumConsoleRows` rows, on each side.
    package func validateForConsole() throws {
        guard rows.count <= Self.maximumConsoleRows, (trailing?.count ?? 0) <= Self.maximumConsoleRows else {
            throw AgentRowLayoutError.tooManyRows
        }
    }

    package func validate() throws {
        guard (0...65535).contains(rowGap) else { throw AgentRowLayoutError.invalidRowGap }
        for layoutRows in [rows] + Array(rowsByAgent.values) + (trailing.map { [$0] } ?? []) {
            guard layoutRows.count <= Self.maximumRows else { throw AgentRowLayoutError.tooManyRows }
            for row in layoutRows {
                guard row.count <= Self.maximumTokensPerRow else { throw AgentRowLayoutError.tooManyTokens }
                guard row.allSatisfy({ AgentRowToken(rawValue: $0.token.rawValue) != nil }) else {
                    throw AgentRowLayoutError.invalidToken
                }
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case rowGap = "row_gap"
        case rows
        case rowsByAgent = "rows_by_agent"
        case trailing
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rowGap = try container.decodeIfPresent(Int.self, forKey: .rowGap) ?? 0
        rows = try container.decodeIfPresent([AgentRow].self, forKey: .rows) ?? Self.heelerDefault.rows
        rowsByAgent = try container.decodeIfPresent([String: [AgentRow]].self, forKey: .rowsByAgent) ?? [:]
        trailing = try container.decodeIfPresent([AgentRow].self, forKey: .trailing)
        try validate()
    }
}

/// Which of the three Console row slots a row index names. Rows 1 and 2
/// start from herdr's sidebar fields, which Sync from plugin refills; Row 3
/// is Heeler's own row. Every slot accepts herdr and Heeler fields alike.
package enum AgentRowSlot: Equatable, Sendable {
    case herdr, heeler

    package static let herdrRowCount = 2

    /// nil outside the Console's row slots.
    package static func forRow(_ index: Int) -> AgentRowSlot? {
        guard (0..<AgentRowLayout.maximumConsoleRows).contains(index) else { return nil }
        return index < herdrRowCount ? .herdr : .heeler
    }

    /// Provenance label shown beside the row title.
    package var label: String {
        switch self {
        case .herdr: "Herdr"
        case .heeler: "Heeler"
        }
    }

    /// `rows` padded with empty rows to the Console's slot count.
    package static func slotRows(_ rows: [AgentRow]) -> [AgentRow] {
        rows + Array(repeating: [], count: max(0, AgentRowLayout.maximumConsoleRows - rows.count))
    }
}

/// Sort is independent of ConsoleListPresentationMode's flat/by-Host axis.
package enum AgentPanelSort: String, Codable, Sendable {
    case priority, spaces

    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let sort = Self(rawValue: raw == "workspaces" ? "spaces" : raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown Agent panel sort")
        }
        self = sort
    }
}

/// Read-only normalized plugin snapshot. Unknown token names are removed
/// individually (`AgentRowLayout.Lenient`); malformed structure or an
/// unsupported version is absent.
package struct AgentRowLayoutSnapshot: Codable, Equatable, Sendable {
    package let layout: AgentRowLayout
    package let agentPanelSort: AgentPanelSort
    package let diagnostics: [String]

    package init(layout: AgentRowLayout, agentPanelSort: AgentPanelSort = .spaces, diagnostics: [String] = []) {
        self.layout = layout
        self.agentPanelSort = agentPanelSort
        self.diagnostics = diagnostics
    }

    private enum CodingKeys: String, CodingKey {
        case layout
        case agentPanelSort
        case diagnostics
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        layout = try container.decode(AgentRowLayout.Lenient.self, forKey: .layout).layout
        agentPanelSort = try container.decodeIfPresent(AgentPanelSort.self, forKey: .agentPanelSort) ?? .spaces
        diagnostics = try container.decodeIfPresent([String].self, forKey: .diagnostics) ?? []
    }

    package static func decode(_ data: Data?) -> Self? {
        guard let data,
            let snapshot = try? JSONDecoder().decode(WireSnapshot.self, from: data),
            snapshot.v == 1
        else { return nil }
        var layout = snapshot.sidebar?.agents?.layout ?? AgentRowLayout.heelerDefault
        layout.trailing = nil // herdr has no right side.
        return Self(
            layout: layout,
            agentPanelSort: snapshot.agentPanelSort ?? .spaces,
            diagnostics: snapshot.diagnostics ?? [])
    }

    private struct WireSnapshot: Decodable {
        let v: Int
        let agentPanelSort: AgentPanelSort?
        let sidebar: Sidebar?
        let diagnostics: [String]?

        enum CodingKeys: String, CodingKey {
            case v, sidebar, diagnostics
            case agentPanelSort = "agent_panel_sort"
        }
    }

    private struct Sidebar: Decodable {
        let agents: AgentRowLayout.Lenient?
    }
}

package extension AgentRowLayout {
    /// Tolerant decoding for layouts written by something other than this
    /// build: herdr plugin snapshots and the persisted catalog after a build
    /// with a different field set ran on the same device. Unknown token
    /// names and invalid colors are dropped individually so one unfamiliar
    /// field never discards a whole layout. Structure and limits stay
    /// strict: wrong types, too many rows, or too many fields still fail.
    struct Lenient: Decodable {
        package let layout: AgentRowLayout

        private struct Token: Decodable {
            let token: String
            let fg: String?
            let bold: Bool?
            let dim: Bool?
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: AgentRowLayout.CodingKeys.self)
            func convert(_ rows: [[Token]]) throws -> [AgentRow] {
                guard rows.count <= AgentRowLayout.maximumRows else { throw AgentRowLayoutError.tooManyRows }
                return try rows.map { row in
                    guard row.count <= AgentRowLayout.maximumTokensPerRow else {
                        throw AgentRowLayoutError.tooManyTokens
                    }
                    return row.compactMap { value in
                        AgentRowToken(rawValue: value.token).map {
                            AgentRowStyledToken(
                                $0, fg: value.fg.flatMap(HexColor.init), bold: value.bold, dim: value.dim)
                        }
                    }
                }
            }
            let layout = AgentRowLayout(
                rows: try container.decodeIfPresent([[Token]].self, forKey: .rows).map(convert)
                    ?? AgentRowLayout.heelerDefault.rows,
                rowGap: try container.decodeIfPresent(Int.self, forKey: .rowGap) ?? 0,
                rowsByAgent: try (container.decodeIfPresent([String: [[Token]]].self, forKey: .rowsByAgent) ?? [:])
                    .mapValues(convert),
                trailing: try container.decodeIfPresent([[Token]].self, forKey: .trailing).map(convert))
            try layout.validate()
            self.layout = layout
        }
    }
}
