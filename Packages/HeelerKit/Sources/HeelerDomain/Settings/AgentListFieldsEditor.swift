import Foundation
import Observation
import HeelerCore

/// Per-Host layout edits. The draft session (`beginEditing`, `update`,
/// `save`, `cancel`) validates a batch and writes it in one step; `commit`
/// and `replaceWithPluginFields` wrap that session around a single change so
/// the Agent List Fields screen can edit inline and persist immediately.
/// Hosts without a saved choice show their herdr fields, or Heeler's
/// fallback when the plugin has none. A Host that does not follow a plugin
/// starts from Heeler's own fields for its kind (`withoutPlugin`) and never
/// asks for plugin fields.
@MainActor
@Observable
package final class AgentListFieldsEditor {
    package enum SyncState: Equatable {
        case syncing
        case filled(String)
        case failed(String)

        package var message: String? {
            switch self {
            case .syncing: nil
            case .filled(let message), .failed(let message): message
            }
        }
    }

    package enum LayoutSource: Equatable {
        case draft, saved, plugin, pluginDefaults, loading, missing, unavailable, heeler
    }

    package typealias Fetch = @MainActor (Host.ID) async -> HerdrSidebarSnapshotStore.HostState?

    package let layouts: AgentRowLayoutStore
    package let snapshots: HerdrSidebarSnapshotStore
    private let fetch: Fetch
    private let pluginSnapshot: @MainActor (Host.ID) -> AgentRowLayoutSnapshot?
    private let followsPlugin: @MainActor (Host.ID) -> Bool
    private let withoutPlugin: @MainActor (Host.ID) -> AgentRowLayout
    package private(set) var isEditing = false
    package private(set) var drafts: [Host.ID: AgentRowLayout] = [:]
    package private(set) var syncStates: [Host.ID: SyncState] = [:]
    package var errorMessage: String?
    @ObservationIgnored private var syncRequests: [Host.ID: UUID] = [:]

    package init(
        layouts: AgentRowLayoutStore,
        snapshots: HerdrSidebarSnapshotStore,
        fetch: @escaping Fetch,
        pluginSnapshot: (@MainActor (Host.ID) -> AgentRowLayoutSnapshot?)? = nil,
        followsPlugin: @escaping @MainActor (Host.ID) -> Bool = { _ in true },
        withoutPlugin: @escaping @MainActor (Host.ID) -> AgentRowLayout = { _ in .hostWithoutPluginDefault }
    ) {
        self.layouts = layouts
        self.snapshots = snapshots
        self.fetch = fetch
        self.pluginSnapshot = pluginSnapshot ?? { [snapshots] hostID in snapshots.snapshot(for: hostID) }
        self.followsPlugin = followsPlugin
        self.withoutPlugin = withoutPlugin
    }

    /// The editor Settings › Agent List Fields opens on the Console's
    /// layouts: a Host that follows no plugin starts from the rows the
    /// Console starts it from (`ConsoleStore.rowLayoutWithoutPlugin`).
    package convenience init(console: ConsoleStore) {
        self.init(
            layouts: console.rowLayouts, snapshots: console.sidebarSnapshots,
            fetch: { [console] hostID in await console.refreshSidebarLayout(for: hostID) },
            pluginSnapshot: { [console] hostID in console.effectiveSidebarSnapshot(for: hostID) },
            followsPlugin: { [console] hostID in console.followsSidebarPlugin(hostID) },
            withoutPlugin: { [console] hostID in console.rowLayoutWithoutPlugin(for: hostID) })
    }

    /// The Console's layout for this Host, or its draft while editing.
    package func layout(for hostID: Host.ID) -> AgentRowLayout {
        if isEditing, let draft = drafts[hostID] { return draft }
        return layouts.resolvedLayout(
            for: hostID, pluginSnapshot: pluginSnapshot(hostID),
            followsPlugin: followsPlugin(hostID), withoutPlugin: withoutPlugin(hostID))
    }

    package func source(for hostID: Host.ID) -> LayoutSource {
        if isEditing, drafts[hostID] != nil { return .draft }
        return underlyingSource(for: hostID)
    }

    /// Saved or snapshot provenance, ignoring an in-memory draft. Never `.draft`.
    package func underlyingSource(for hostID: Host.ID) -> LayoutSource {
        if layouts.hostLayouts[hostID] != nil { return .saved }
        guard followsPlugin(hostID) else { return .heeler }
        if let snapshot = pluginSnapshot(hostID) {
            return snapshot.diagnostics.isEmpty ? .plugin : .pluginDefaults
        }
        switch snapshots.states[hostID] {
        case .loading: return .loading
        case .loaded: return .missing
        case .unavailable, nil: return .unavailable
        }
    }

    /// Hosts whose draft would be written by Save. Compared to the optional
    /// saved layout, not to effective plugin rows: syncing a plugin copy onto
    /// a Host with no saved choice stays dirty.
    package var dirtyHostIDs: Set<Host.ID> {
        Set(drafts.compactMap { hostID, layout in
            layout != layouts.hostLayouts[hostID] ? hostID : nil
        })
    }

    /// True when Save would change the persisted catalog.
    package var hasUnsavedChanges: Bool {
        !dirtyHostIDs.isEmpty
    }

    package func beginEditing() {
        isEditing = true
        clearDrafts()
    }

    package func cancel() {
        isEditing = false
        clearDrafts()
    }

    /// All changed Hosts are written in one validated step; a failed write
    /// keeps the drafts and stays in edit mode.
    package func save() {
        guard isEditing else { return }
        let changes = drafts.filter { $0.value != layouts.hostLayouts[$0.key] }
            .mapValues { Optional($0) }
        do {
            try layouts.setLayouts(changes)
            errorMessage = nil
            isEditing = false
            clearDrafts()
        } catch {
            report(error)
        }
    }

    package func update(_ hostID: Host.ID, _ edit: (inout AgentRowLayout) -> Void) {
        guard isEditing else { return }
        var next = layout(for: hostID)
        edit(&next)
        do {
            try next.validate()
            try next.validateForConsole()
        } catch {
            report(error)
            return
        }
        drafts[hostID] = next
        // A later edit wins over an in-flight or finished sync.
        syncRequests[hostID] = nil
        syncStates[hostID] = nil
        errorMessage = nil
    }

    package func setRows(_ rows: [AgentRow], kind: String?, for hostID: Host.ID) {
        update(hostID) {
            if let kind { $0.rowsByAgent[kind] = rows }
            else { $0.rows = rows }
        }
    }

    /// One inline change, validated and persisted at once. A no-op, invalid,
    /// or unsaveable change writes nothing and returns false, keeping its
    /// message in `errorMessage` and no draft behind: the screens show what
    /// is persisted, never a change that failed to save. Inside an open draft
    /// session the change joins that session and `save` writes every dirty
    /// Host; a failed save then keeps the session, as `save` documents.
    @discardableResult
    package func commit(_ hostID: Host.ID, _ edit: (inout AgentRowLayout) -> Void) -> Bool {
        let wasEditing = isEditing
        if !wasEditing { beginEditing() }
        let before = layout(for: hostID)
        update(hostID, edit)
        if errorMessage != nil {
            if !wasEditing { discardKeepingError() }
            return false
        }
        guard layout(for: hostID) != before else {
            if !wasEditing { cancel() }
            return false
        }
        save()
        if isEditing, !wasEditing {
            discardKeepingError()
            return false
        }
        return !isEditing
    }

    /// Saves the source Host's layout, as its screen shows it, as each other
    /// Host's own, right sides included, in one validated step. The source
    /// keeps where its fields come from, and later edits stay on it. Returns
    /// how many Hosts changed, zero where each already saved these fields,
    /// or nil where nothing could be written, keeping the message in
    /// `errorMessage` as `commit` does. Inside an open draft session the
    /// copies join it and `save` writes every dirty Host.
    @discardableResult
    package func applyToOtherHosts(from sourceID: Host.ID, among hostIDs: [Host.ID]) -> Int? {
        let wasEditing = isEditing
        if !wasEditing { beginEditing() }
        let source = layout(for: sourceID)
        let targets = hostIDs.filter { $0 != sourceID }
        for hostID in targets {
            update(hostID) { $0 = source }
        }
        if errorMessage != nil {
            if !wasEditing { discardKeepingError() }
            return nil
        }
        let dirty = dirtyHostIDs
        let changed = targets.filter(dirty.contains).count
        guard changed > 0 else {
            if !wasEditing { cancel() }
            return 0
        }
        save()
        guard !isEditing else {
            if !wasEditing { discardKeepingError() }
            return nil
        }
        return changed
    }

    /// Inline Sync from plugin: fills the Host from its plugin snapshot and
    /// saves immediately. The resulting `syncStates` entry survives the save
    /// so the screen can report what happened; the next change clears it.
    package func replaceWithPluginFields(_ hostID: Host.ID, hostName: String? = nil) async {
        guard followsPlugin(hostID) else { return }
        let wasEditing = isEditing
        if !wasEditing { beginEditing() }
        await syncFromPlugin(hostID, hostName: hostName)
        guard let state = syncStates[hostID] else {
            // Dropped: a later edit or an ended session won.
            if !wasEditing && isEditing { cancel() }
            return
        }
        if case .filled = state {
            save()
            if isEditing {
                if !wasEditing {
                    discardKeepingError()
                } else {
                    syncStates[hostID] = nil
                }
                return
            }
        } else if !wasEditing {
            cancel()
        }
        syncStates[hostID] = state
    }

    /// Fetches the Host's first two plugin rows, row gap, and token styles,
    /// preserving its Heeler row and every row's right side, which herdr has
    /// no say in. A missing snapshot fills fallback fields; a failed
    /// read leaves the draft unchanged. Results are dropped once editing
    /// ended or the draft was edited since. Draft-only; the screen uses
    /// `replaceWithPluginFields`.
    ///
    /// `hostName` only names the Host in the unread-snapshot failure copy.
    /// The one-argument call stays valid and says "this Host" instead.
    package func syncFromPlugin(_ hostID: Host.ID, hostName: String? = nil) async {
        guard isEditing, followsPlugin(hostID) else { return }
        let request = UUID()
        syncRequests[hostID] = request
        syncStates[hostID] = .syncing
        let current = layout(for: hostID)
        let thirdRow = AgentRowSlot.slotRows(current.rows)[AgentRowSlot.herdrRowCount]
        func kept(_ synced: AgentRowLayout) -> AgentRowLayout {
            var synced = synced
            synced.rows = AgentLayoutTokensEditing.keepingRightSides(synced.rows, of: current.trailing)
            synced.trailing = current.trailing
            return synced
        }
        let state = await fetch(hostID)
        guard isEditing, syncRequests[hostID] == request else { return }
        syncRequests[hostID] = nil
        switch state {
        case .loaded(let snapshot?):
            drafts[hostID] = kept(snapshot.layout.withHeelerRow(thirdRow))
            syncStates[hostID] = .filled(snapshot.diagnostics.isEmpty
                ? String(localized: "Replaced with plugin fields.")
                : AgentListFieldsCopy.syncDiagnostics)
        case .loaded(nil):
            drafts[hostID] = kept(AgentRowLayout.consoleDefault.withHeelerRow(thirdRow))
            syncStates[hostID] = .filled(
                String(localized: "This Host has no plugin fields snapshot, so Heeler's fallback fields were used."))
        case .unavailable:
            syncStates[hostID] = .failed(
                hostName.map { String(localized: "Couldn't reach \($0). Rows unchanged.") }
                    ?? String(localized: "Couldn't reach this Host. Rows unchanged."))
        case .loading, nil:
            syncStates[hostID] = .failed(String(localized: "You're offline. Rows unchanged."))
        }
        errorMessage = nil
    }

    /// True while the saved catalog cannot be read: edits are refused until
    /// `resetSavedFields` discards it.
    package var isCatalogUnreadable: Bool {
        layouts.catalogLoadError != nil
    }

    /// Discards the unreadable catalog together with any draft session, so
    /// the screens return to each Host's herdr fields.
    package func resetSavedFields() {
        layouts.resetUnreadableCatalog()
        cancel()
    }

    private func discardKeepingError() {
        let message = errorMessage
        cancel()
        errorMessage = message
    }

    private func clearDrafts() {
        drafts = [:]
        syncStates = [:]
        syncRequests = [:]
        errorMessage = nil
    }

    private func report(_ error: any Error) {
        errorMessage = error is AgentRowLayoutStoreError
            ? AgentListFieldsCopy.unreadableCatalogEdit
            : String(localized: "This layout could not be saved. Use at most 3 rows and 16 fields per row, with valid field names.")
    }
}
