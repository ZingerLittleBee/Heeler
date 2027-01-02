import Foundation
import HeelerCore

package enum AgentLayoutTokenStyle: Equatable {
    case `default`
    case secondary

    /// Read-only marker. Default is the unmarked state, so only Secondary shows.
    package var badge: String? {
        switch self {
        case .default: nil
        case .secondary: String(localized: "Secondary")
        }
    }

    /// Menu action that switches to the other style.
    package var toggleActionTitle: String {
        switch self {
        case .default: String(localized: "Secondary Style")
        case .secondary: String(localized: "Default Style")
        }
    }

    package var toggled: AgentLayoutTokenStyle {
        switch self {
        case .default: .secondary
        case .secondary: .default
        }
    }
}

/// Which side of a row slot a field ends up on in the Console.
package enum AgentRowSide: Hashable, Sendable {
    case leading, trailing

    package var other: AgentRowSide { self == .leading ? .trailing : .leading }
}

/// The fields one side of a row slot can still add. `row` holds both sides of
/// the slot, since a field sits on one side at most. A Host following a plugin
/// splits them into herdr's and Heeler's and takes `$` plugin names; any other
/// Host offers one list and its Terminals' labels.
package struct AgentLayoutFieldOffer: Equatable {
    package let herdrFields: [AgentRowToken]
    package let heelerFields: [AgentRowToken]
    package let hostFields: [AgentRowToken]
    package let labelFields: [AgentRowToken]
    package let acceptsPluginFields: Bool

    package init(row: AgentRow, side: AgentRowSide = .leading, followsPlugin: Bool, labelKeys: [String]) {
        let available = { AgentLayoutTokensEditing.availableBuiltins(in: row, from: $0) }
        let heeler = AgentLayoutTokensEditing.availableHeelerFields(in: row, side: side)
        if followsPlugin {
            herdrFields = available(AgentRowToken.herdrBuiltins)
            heelerFields = heeler
            hostFields = []
            labelFields = []
        } else {
            herdrFields = []
            heelerFields = []
            // `state_text` is herdr's status text, which no row draws.
            hostFields = available(AgentRowToken.herdrBuiltins.filter { $0 != .stateText }) + heeler
            labelFields = available(labelKeys.compactMap(AgentRowToken.terminalLabel))
        }
        acceptsPluginFields = followsPlugin
    }

    package var hasBuiltins: Bool {
        !herdrFields.isEmpty || !heelerFields.isEmpty || !hostFields.isEmpty
    }
}

/// Field mutations over both sides of the Console's three row slots, each
/// persisted at once through `AgentListFieldsEditor.commit`. A row index
/// outside those slots is a no-op: it never inserts a row or writes another
/// Host. Editing an empty slot beyond the layout's last row pads the layout
/// with empty rows up to it. A field sits on one side of a slot at most.
package enum AgentLayoutTokensEditing {
    /// One side's rows. A layout that leaves its right side unsaved edits
    /// from `defaultTrailing`, less any field its left side already holds in
    /// the slot; the first change saves them.
    package static func rows(_ side: AgentRowSide, of layout: AgentRowLayout) -> [AgentRow] {
        switch side {
        case .leading: layout.rows
        case .trailing: layout.effectiveTrailing
        }
    }

    /// `rows` with every field the same slot's right side holds taken off
    /// the left, where a Sync refilled it: the right side's place stands.
    package static func keepingRightSides(_ rows: [AgentRow], of trailing: [AgentRow]?) -> [AgentRow] {
        guard let trailing else { return rows }
        return rows.enumerated().map { slot, left in
            let right = row(slot, in: trailing)
            return left.filter { field in !right.contains { $0.token == field.token } }
        }
    }

    /// Whether `token` can cross from `side` to a slot's other side, which
    /// holds `landing`.
    package static func canMoveAcross(_ token: AgentRowToken, from side: AgentRowSide, landing: AgentRow) -> Bool {
        accepts(token, on: side.other) && landing.count < AgentRowLayout.maximumTokensPerRow
            && !landing.contains { $0.token == token }
    }

    package static func setRows(_ rows: [AgentRow], _ side: AgentRowSide, in layout: inout AgentRowLayout) {
        switch side {
        case .leading: layout.rows = rows
        case .trailing: layout.trailing = rows
        }
    }

    /// Both sides of a slot, for checks that a field sits on one side only.
    package static func slotFields(_ rowIndex: Int, of layout: AgentRowLayout) -> AgentRow {
        row(rowIndex, in: rows(.leading, of: layout)) + row(rowIndex, in: rows(.trailing, of: layout))
    }

    /// The slot's fields; empty when the layout has no row there yet.
    package static func row(_ rowIndex: Int, in rows: [AgentRow]) -> AgentRow {
        rows.indices.contains(rowIndex) ? rows[rowIndex] : []
    }

    package static func navigationSubtitle(
        hostName: String, rowIndex: Int? = nil, side: AgentRowSide = .leading, followsPlugin: Bool = true
    ) -> String {
        var parts: [String] = []
        if !hostName.isEmpty { parts.append(hostName) }
        if let rowIndex, let slot = AgentRowSlot.forRow(rowIndex) {
            if side == .trailing {
                parts.append(String(localized: "right side"))
            } else if followsPlugin {
                parts.append(slotRowName(slot))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// "herdr row" or "Heeler row": one phrase per slot, so a translation
    /// never joins the slot's name to a separately localized word.
    package static func slotRowName(_ slot: AgentRowSlot) -> String {
        switch slot {
        case .herdr: String(localized: "Herdr row")
        case .heeler: String(localized: "Heeler row")
        }
    }

    /// Footer of the Add Field sheet.
    package static func addFieldFooter(rowIndex: Int, side: AgentRowSide = .leading) -> String {
        switch (AgentRowSlot.forRow(rowIndex), side) {
        case (nil, _):
            ""
        case (_, .trailing):
            String(localized: "These fields end the row on the right. They are Heeler's own; Sync from plugin keeps them.")
        case (.herdr?, .leading):
            String(localized: "This row starts from Herdr's sidebar fields; Sync from plugin refills it. Heeler fields are welcome here too.")
        case (.heeler?, .leading):
            String(localized: "This is Heeler's row. Sync from plugin keeps it.")
        }
    }

    /// `status_badge` and `changes` only on the right, where the capsule and
    /// the totals draw as themselves.
    package static func availableHeelerFields(in row: AgentRow, side: AgentRowSide = .leading) -> [AgentRowToken] {
        availableBuiltins(
            in: row,
            from: AgentRowToken.heelerBuiltins + (side == .trailing ? AgentRowToken.trailingOnlyBuiltins : []))
    }

    /// Whether `side` can hold `token`: the right side's own fields stay
    /// off the left.
    package static func accepts(_ token: AgentRowToken, on side: AgentRowSide) -> Bool {
        side == .trailing || !AgentRowToken.trailingOnlyBuiltins.contains(token)
    }

    /// Whether the field's style changes what the right side shows: the
    /// status badge, the Host, and the totals draw in their own look.
    package static func hasStyle(_ token: AgentRowToken, on side: AgentRowSide) -> Bool {
        side == .leading || (token != .host && !AgentRowToken.trailingOnlyBuiltins.contains(token))
    }

    package static func description(for token: AgentRowToken) -> String {
        switch token {
        case .stateIcon:
            String(localized: "Status icon. The status_badge field or the Status Ring shows it; it is not offered as a field.")
        case .stateText:
            String(localized: "Herdr's status text. Heeler shows the status with the status_badge field or the Status Ring, not in this row; add status to show it as text.")
        case .workspace:
            String(localized: "Workspace or repo folder name")
        case .tab:
            String(localized: "Tab title")
        case .pane:
            String(localized: "Pane title")
        case .agent:
            String(localized: "Agent name")
        case .terminalTitle:
            String(localized: "Current terminal window title")
        case .terminalTitleStripped:
            String(localized: "Terminal title without the Agent prefix")
        case .host:
            String(localized: "Host name")
        case .backend:
            String(localized: "Server backend (core, tui, rex, tmux)")
        case .status:
            String(localized: "Agent Status as text")
        case .directory:
            String(localized: "Working directory name")
        case .path:
            String(localized: "Working directory path")
        case .launchPreset:
            String(localized: "Launch Preset the Agent was started with")
        case .paneID:
            String(localized: "Pane ID on the Host")
        case .statusSince:
            String(localized: "Time in the current status, such as 7m or 2d")
        case .repo:
            String(localized: "Repository name of the Agent's Checkout")
        case .agentKind:
            String(localized: "Agent program, such as claude or codex")
        case .branch:
            String(localized: "Branch of the Agent's Checkout")
        case .statusBadge:
            String(localized: "Agent Status in its colored capsule")
        case .changes:
            String(localized: "Changes totals of the Agent's Checkout")
        case .custom:
            String(localized: "Plugin field. Values come from Herdr plugins and display as plain text.")
        case .label:
            String(localized: "Terminal label")
        }
    }

    package static func style(of token: AgentRowStyledToken) -> AgentLayoutTokenStyle {
        token.dim == true ? .secondary : .default
    }

    /// Default clears `dim`; Secondary sets `dim` to true. Token, `fg`, and
    /// `bold` stay as they are.
    package static func applying(_ style: AgentLayoutTokenStyle, to token: AgentRowStyledToken)
        -> AgentRowStyledToken
    {
        var next = token
        switch style {
        case .default: next.dim = nil
        case .secondary: next.dim = true
        }
        return next
    }

    package static func availableBuiltins(
        in row: AgentRow, from tokens: [AgentRowToken] = AgentRowToken.builtins
    ) -> [AgentRowToken] {
        let present = Set(row.map(\.token))
        return tokens.filter { !present.contains($0) }
    }

    package static func customToken(from raw: String, alreadyIn row: AgentRow) -> AgentRowToken? {
        guard raw.hasPrefix("$"), let token = AgentRowToken(rawValue: raw), case .custom = token else {
            return nil
        }
        guard !row.contains(where: { $0.token == token }) else { return nil }
        return token
    }

    package static func labelToken(from raw: String, alreadyIn row: AgentRow) -> AgentRowToken? {
        guard let token = AgentRowToken.terminalLabel(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
            !row.contains(where: { $0.token == token })
        else { return nil }
        return token
    }

    package static func canAddField(to row: AgentRow, rowIndex: Int) -> Bool {
        AgentRowSlot.forRow(rowIndex) != nil && row.count < AgentRowLayout.maximumTokensPerRow
    }

    /// `nil` when `rowIndex` is outside the Console's row slots. A slot past
    /// the layout's last row is reached by padding with empty rows.
    package static func replacingRow(
        in rows: [AgentRow], at rowIndex: Int, change: (inout AgentRow) -> Void
    ) -> [AgentRow]? {
        guard AgentRowSlot.forRow(rowIndex) != nil else { return nil }
        var row = self.row(rowIndex, in: rows)
        change(&row)
        var next = rows
        if rows.indices.contains(rowIndex) {
            next[rowIndex] = row
        } else {
            // A rejected change on an empty slot must not pad the layout.
            guard !row.isEmpty else { return rows }
            while next.count < rowIndex { next.append([]) }
            next.append(row)
        }
        return next
    }

    @MainActor
    @discardableResult
    package static func add(
        _ token: AgentRowToken,
        editor: AgentListFieldsEditor,
        hostID: Host.ID,
        rowIndex: Int,
        side: AgentRowSide = .leading
    ) -> Bool {
        guard accepts(token, on: side) else { return false }
        let other = row(rowIndex, in: rows(side.other, of: editor.layout(for: hostID)))
        guard !other.contains(where: { $0.token == token }) else { return false }
        return apply(editor: editor, hostID: hostID, rowIndex: rowIndex, side: side) { row in
            guard row.count < AgentRowLayout.maximumTokensPerRow else { return }
            guard !row.contains(where: { $0.token == token }) else { return }
            row.append(AgentRowStyledToken(token))
        }
    }

    /// Moves the field at `index` to the slot's other side, next to the
    /// gap between the two, keeping its style. Refused where the other side
    /// is full or cannot hold the field.
    @MainActor
    @discardableResult
    package static func moveAcross(
        _ index: Int,
        editor: AgentListFieldsEditor,
        hostID: Host.ID,
        rowIndex: Int,
        from side: AgentRowSide
    ) -> Bool {
        let layout = editor.layout(for: hostID)
        let source = rows(side, of: layout)
        let target = rows(side.other, of: layout)
        let field = row(rowIndex, in: source)
        let landing = row(rowIndex, in: target)
        guard field.indices.contains(index), canMoveAcross(field[index].token, from: side, landing: landing),
            let nextSource = replacingRow(in: source, at: rowIndex, change: { $0.remove(at: index) }),
            let nextTarget = replacingRow(in: target, at: rowIndex, change: { row in
                if side == .leading { row.insert(field[index], at: 0) } else { row.append(field[index]) }
            })
        else { return false }
        return editor.commit(hostID) { layout in
            setRows(nextSource, side, in: &layout)
            setRows(nextTarget, side.other, in: &layout)
        }
    }

    @MainActor
    @discardableResult
    package static func delete(
        _ offsets: IndexSet,
        editor: AgentListFieldsEditor,
        hostID: Host.ID,
        rowIndex: Int,
        side: AgentRowSide = .leading
    ) -> Bool {
        apply(editor: editor, hostID: hostID, rowIndex: rowIndex, side: side) { row in
            let valid = IndexSet(offsets.filter { row.indices.contains($0) })
            guard !valid.isEmpty else { return }
            row.remove(atOffsets: valid)
        }
    }

    @MainActor
    @discardableResult
    package static func move(
        _ offsets: IndexSet,
        to destination: Int,
        editor: AgentListFieldsEditor,
        hostID: Host.ID,
        rowIndex: Int,
        side: AgentRowSide = .leading
    ) -> Bool {
        apply(editor: editor, hostID: hostID, rowIndex: rowIndex, side: side) { row in
            guard offsets.allSatisfy({ row.indices.contains($0) }) else { return }
            guard (0...row.count).contains(destination) else { return }
            row.move(fromOffsets: offsets, toOffset: destination)
        }
    }

    /// Swaps the field at `index` with its left (`-1`) or right (`+1`) neighbour.
    @MainActor
    @discardableResult
    package static func shift(
        _ index: Int,
        by delta: Int,
        editor: AgentListFieldsEditor,
        hostID: Host.ID,
        rowIndex: Int,
        side: AgentRowSide = .leading
    ) -> Bool {
        guard delta == -1 || delta == 1 else { return false }
        // `move(fromOffsets:toOffset:)` counts the destination before removal.
        let destination = delta < 0 ? index - 1 : index + 2
        guard destination >= 0 else { return false }
        return move(
            IndexSet(integer: index), to: destination,
            editor: editor, hostID: hostID, rowIndex: rowIndex, side: side)
    }

    @MainActor
    @discardableResult
    package static func setStyle(
        _ style: AgentLayoutTokenStyle,
        at index: Int,
        editor: AgentListFieldsEditor,
        hostID: Host.ID,
        rowIndex: Int,
        side: AgentRowSide = .leading
    ) -> Bool {
        apply(editor: editor, hostID: hostID, rowIndex: rowIndex, side: side) { row in
            guard row.indices.contains(index) else { return }
            row[index] = applying(style, to: row[index])
        }
    }

    /// Persists one change to one side of a row through `editor.commit`.
    /// False when the slot does not exist, the change is a no-op, or saving
    /// failed.
    @MainActor
    @discardableResult
    package static func apply(
        editor: AgentListFieldsEditor,
        hostID: Host.ID,
        rowIndex: Int,
        side: AgentRowSide = .leading,
        change: (inout AgentRow) -> Void
    ) -> Bool {
        let current = rows(side, of: editor.layout(for: hostID))
        guard let next = replacingRow(in: current, at: rowIndex, change: change), next != current else {
            return false
        }
        return editor.commit(hostID) { setRows(next, side, in: &$0) }
    }
}
