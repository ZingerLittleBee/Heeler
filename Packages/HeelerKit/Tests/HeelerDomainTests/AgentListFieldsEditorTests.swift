import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("Agent List Fields editor")
struct AgentListFieldsEditorTests {
    private let pluginData = Data(##"{"v":1,"sidebar":{"agents":{"row_gap":2,"rows":[[{"token":"workspace","fg":"#abc","bold":false,"dim":true}]],"rows_by_agent":{"claude":[[{"token":"terminal_title_stripped"}]]}}}}"##.utf8)

    private func makeDefaults() throws -> (UserDefaults, cleanup: () -> Void) {
        let suite = "sidebar-editor-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    /// A connected Host whose plugin snapshot the editor can read and sync.
    private func makeSnapshots(hostID: Host.ID, transport: ScriptedTransport) async
        -> (HerdrSidebarSnapshotStore, AgentListFieldsEditor.Fetch)
    {
        let snapshots = HerdrSidebarSnapshotStore()
        let provider = ScriptedTransportProvider(transports: [hostID: transport])
        snapshots.reconcile([hostID: .init(generation: 1, revision: 0)], transports: provider, didChange: {})
        await snapshots.waitForPendingReads()
        return (snapshots, { await snapshots.refresh($0, transports: provider, didChange: {}) })
    }

    @Test func readOnlyUntilEditAndDraftsPersistOnlyOnSave() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let hostID = UUID(), otherID = UUID()
        let transport = ScriptedTransport()
        await transport.setSidebarLayout(pluginData)
        let (snapshots, fetch) = await makeSnapshots(hostID: hostID, transport: transport)
        let plugin = try #require(AgentRowLayoutSnapshot.decode(pluginData)).layout.withHeelerRow()
        let editor = AgentListFieldsEditor(layouts: layouts, snapshots: snapshots, fetch: fetch)
        #expect(editor.isEditing == false)
        #expect(editor.layout(for: hostID) == plugin)
        #expect(editor.layout(for: otherID) == .consoleDefault)
        #expect(editor.source(for: hostID) == .plugin)
        #expect(editor.source(for: otherID) == .unavailable)

        // Read-only: nothing is drafted or saved.
        editor.setRows([], kind: nil, for: hostID)
        #expect(editor.layout(for: hostID) == plugin && editor.drafts.isEmpty)
        #expect(layouts.hostLayouts.isEmpty)

        editor.beginEditing()
        editor.setRows(Array(plugin.rows.prefix(2)) + [[.init(.host)]], kind: nil, for: hostID)
        #expect(editor.source(for: hostID) == .draft)
        #expect(editor.hasUnsavedChanges)
        #expect(editor.layout(for: hostID).rows == Array(plugin.rows.prefix(2)) + [[.init(.host)]])
        #expect(editor.layout(for: hostID).rowsByAgent == plugin.rowsByAgent)
        #expect(editor.layout(for: hostID).rowGap == 2)
        #expect(editor.layout(for: hostID).rows[0][0].fg == HexColor("#abc"))
        #expect(editor.layout(for: hostID).rows[0][0].bold == false && editor.layout(for: hostID).rows[0][0].dim == true)
        editor.setRows([[.init(.custom("build_status"))], []], kind: "claude", for: hostID)
        #expect(editor.layout(for: hostID).rowsByAgent["claude"] == [[.init(.custom("build_status"))], []])
        #expect(layouts.hostLayouts.isEmpty)
        #expect(editor.layout(for: otherID) == .consoleDefault && editor.source(for: otherID) == .unavailable)

        editor.cancel()
        #expect(editor.isEditing == false && editor.drafts.isEmpty && !editor.hasUnsavedChanges)
        #expect(editor.layout(for: hostID) == plugin)
        #expect(layouts.hostLayouts.isEmpty)

        editor.beginEditing()
        editor.setRows([[.init(.pane)]], kind: nil, for: hostID)
        editor.update(otherID) { $0.rowGap = 3 }
        editor.save()
        #expect(editor.isEditing == false && editor.drafts.isEmpty)
        #expect(layouts.hostLayouts[hostID]?.rows == [[.init(.pane)]])
        #expect(layouts.hostLayouts[hostID]?.rowsByAgent == plugin.rowsByAgent)
        #expect(layouts.hostLayouts[otherID] == AgentRowLayout(rows: AgentRowLayout.consoleDefault.rows, rowGap: 3))
        #expect(editor.source(for: hostID) == .saved)

        // Reopening shows the saved choice, and an untouched edit session saves nothing new.
        let reopened = AgentListFieldsEditor(
            layouts: AgentRowLayoutStore(defaults: defaults), snapshots: snapshots, fetch: fetch)
        #expect(reopened.layout(for: hostID).rows == [[.init(.pane)]])
        reopened.beginEditing()
        #expect(!reopened.hasUnsavedChanges)
        reopened.save()
        #expect(reopened.isEditing == false)
        #expect(AgentRowLayoutStore(defaults: defaults).hostLayouts.count == 2)
    }

    @Test func syncFromPluginFillsTheDraftAndReportsFailures() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let hostID = UUID(), offlineID = UUID()
        let transport = ScriptedTransport()
        let (snapshots, fetch) = await makeSnapshots(hostID: hostID, transport: transport)
        #expect(snapshots.states[hostID] == .loaded(nil))
        let saved = AgentRowLayout(rows: [[.init(.pane)]])
        try layouts.setLayout(saved, for: hostID)
        let editor = AgentListFieldsEditor(layouts: layouts, snapshots: snapshots, fetch: fetch)

        await editor.syncFromPlugin(hostID)
        #expect(editor.syncStates.isEmpty && editor.drafts.isEmpty)

        editor.beginEditing()
        await editor.syncFromPlugin(offlineID)
        #expect(editor.syncStates[offlineID] == .failed("You're offline. Rows unchanged."))
        #expect(editor.drafts[offlineID] == nil)

        await transport.setSidebarLayoutReadFailure(NotificationRegistrationError.pluginNotInstalled)
        await editor.syncFromPlugin(hostID, hostName: "Studio Mac")
        #expect(editor.syncStates[hostID] == .failed("Couldn't reach Studio Mac. Rows unchanged."))
        #expect(editor.layout(for: hostID) == saved && editor.drafts[hostID] == nil)

        await transport.setSidebarLayoutReadFailure(nil)
        await editor.syncFromPlugin(hostID)
        #expect(editor.syncStates[hostID] == .filled(
            "This Host has no plugin fields snapshot, so Heeler's fallback fields were used."))
        #expect(editor.layout(for: hostID) == AgentRowLayout.consoleDefault.withHeelerRow([]))

        await transport.setSidebarLayout(pluginData)
        await editor.syncFromPlugin(hostID)
        let plugin = try #require(AgentRowLayoutSnapshot.decode(pluginData)).layout.withHeelerRow([])
        #expect(editor.syncStates[hostID] == .filled("Replaced with plugin fields."))
        #expect(editor.layout(for: hostID) == plugin)
        #expect(layouts.hostLayouts[hostID] == saved)
        editor.save()
        #expect(layouts.hostLayouts[hostID] == plugin)
        #expect(editor.syncStates.isEmpty)
    }

    @Test func staleSyncResultsNeverOverwriteALaterDraftOrEndedSession() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let hostID = UUID()
        let transport = ScriptedTransport()
        await transport.setSidebarLayout(pluginData)
        let (snapshots, fetch) = await makeSnapshots(hostID: hostID, transport: transport)
        let editor = AgentListFieldsEditor(layouts: layouts, snapshots: snapshots, fetch: fetch)

        editor.beginEditing()
        var gate = ScriptedTransportCallGate()
        await transport.gateNextSidebarLayoutRead(gate)
        var sync = Task { await editor.syncFromPlugin(hostID) }
        await gate.waitForEntry()
        #expect(editor.syncStates[hostID] == .syncing)
        editor.setRows([[.init(.pane)]], kind: nil, for: hostID)
        #expect(editor.syncStates[hostID] == nil)
        await gate.open()
        await sync.value
        #expect(editor.layout(for: hostID).rows == [[.init(.pane)]])
        #expect(editor.syncStates[hostID] == nil)

        gate = ScriptedTransportCallGate()
        await transport.gateNextSidebarLayoutRead(gate)
        sync = Task { await editor.syncFromPlugin(hostID) }
        await gate.waitForEntry()
        editor.cancel()
        await gate.open()
        await sync.value
        #expect(editor.isEditing == false && editor.drafts.isEmpty && editor.syncStates.isEmpty)
        #expect(layouts.hostLayouts.isEmpty)
    }

    @Test func throwingWritesHaveVisibleFeedbackAndDoNotPublishPartialChanges() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let hostID = UUID()
        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: HerdrSidebarSnapshotStore(), fetch: { _ in nil })
        editor.beginEditing()
        editor.setRows(Array(repeating: [], count: 17), kind: nil, for: hostID)
        #expect(editor.errorMessage != nil)
        #expect(editor.drafts.isEmpty)
        editor.setRows([[.init(.pane)]], kind: nil, for: hostID)
        #expect(editor.errorMessage == nil)

        defaults.set(Data("unreadable".utf8), forKey: "agent-row-layouts")
        let broken = AgentListFieldsEditor(
            layouts: AgentRowLayoutStore(defaults: defaults), snapshots: HerdrSidebarSnapshotStore(),
            fetch: { _ in nil })
        broken.beginEditing()
        broken.setRows([[.init(.pane)]], kind: nil, for: hostID)
        broken.save()
        #expect(broken.errorMessage?.contains("Nothing was changed") == true)
        #expect(broken.isEditing && broken.drafts[hostID]?.rows == [[.init(.pane)]])
        #expect(broken.dirtyHostIDs == Set([hostID]))
        #expect(defaults.data(forKey: "agent-row-layouts") == Data("unreadable".utf8))
    }

    @Test func dirtyHostIDsCompareDraftToOptionalSavedLayoutNotEffectiveRows() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let unsavedID = UUID(), savedID = UUID(), otherID = UUID()
        let transport = ScriptedTransport()
        await transport.setSidebarLayout(pluginData)
        let (snapshots, fetch) = await makeSnapshots(hostID: unsavedID, transport: transport)
        let plugin = try #require(AgentRowLayoutSnapshot.decode(pluginData)).layout.withHeelerRow()
        let saved = AgentRowLayout(rows: [[.init(.pane)]], rowGap: 1)
        try layouts.setLayout(saved, for: savedID)
        let editor = AgentListFieldsEditor(layouts: layouts, snapshots: snapshots, fetch: fetch)

        #expect(editor.dirtyHostIDs.isEmpty)
        editor.beginEditing()
        #expect(editor.dirtyHostIDs.isEmpty && !editor.hasUnsavedChanges)
        #expect(editor.layout(for: unsavedID) == plugin)

        // No saved choice: syncing the same effective plugin rows is still an explicit write.
        await editor.syncFromPlugin(unsavedID)
        #expect(editor.layout(for: unsavedID) == plugin)
        #expect(layouts.hostLayouts[unsavedID] == nil)
        #expect(editor.dirtyHostIDs == Set([unsavedID]))
        #expect(editor.hasUnsavedChanges)

        editor.setRows([[.init(.agent)]], kind: nil, for: savedID)
        #expect(editor.dirtyHostIDs == Set([unsavedID, savedID]))
        editor.setRows(saved.rows, kind: nil, for: savedID)
        #expect(editor.layout(for: savedID) == saved)
        #expect(editor.dirtyHostIDs == Set([unsavedID]))
        #expect(editor.layout(for: otherID) == .consoleDefault)
        #expect(!editor.dirtyHostIDs.contains(otherID))
    }

    @Test func underlyingSourceStaysTruthfulDuringDrafts() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let hostID = UUID(), savedID = UUID(), loadingID = UUID()
        let transport = ScriptedTransport()
        await transport.setSidebarLayout(pluginData)
        let loadingTransport = ScriptedTransport()
        let gate = ScriptedTransportCallGate()
        await loadingTransport.gateNextSidebarLayoutRead(gate)
        let snapshots = HerdrSidebarSnapshotStore()
        let provider = ScriptedTransportProvider(transports: [
            hostID: transport, loadingID: loadingTransport,
        ])
        snapshots.reconcile(
            [hostID: .init(generation: 1, revision: 0)], transports: provider, didChange: {})
        await snapshots.waitForPendingReads()
        snapshots.reconcile(
            [
                hostID: .init(generation: 1, revision: 0),
                loadingID: .init(generation: 1, revision: 0),
            ], transports: provider, didChange: {})
        #expect(snapshots.states[loadingID] == .loading)
        try layouts.setLayout(AgentRowLayout(rows: [[.init(.pane)]]), for: savedID)
        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: snapshots,
            fetch: { await snapshots.refresh($0, transports: provider, didChange: {}) })

        #expect(editor.underlyingSource(for: hostID) == .plugin)
        #expect(editor.source(for: hostID) == .plugin)
        #expect(editor.underlyingSource(for: savedID) == .saved)
        #expect(editor.underlyingSource(for: loadingID) == .loading)
        #expect(editor.underlyingSource(for: UUID()) == .unavailable)

        editor.beginEditing()
        editor.setRows([[.init(.agent)]], kind: nil, for: hostID)
        editor.setRows([[.init(.agent)]], kind: nil, for: savedID)
        editor.setRows([[.init(.agent)]], kind: nil, for: loadingID)
        #expect(editor.source(for: hostID) == .draft)
        #expect(editor.underlyingSource(for: hostID) == .plugin)
        #expect(editor.source(for: savedID) == .draft)
        #expect(editor.underlyingSource(for: savedID) == .saved)
        #expect(editor.source(for: loadingID) == .draft)
        #expect(editor.underlyingSource(for: loadingID) == .loading)

        let diagnosticData = Data(#"""
            {"v":1,"sidebar":{"agents":{"row_gap":2,"rows":[[{"token":"workspace"}]],
              "rows_by_agent":{"claude":[[{"token":"terminal_title_stripped"}]]}}},
             "diagnostics":["using defaults"]}
            """#.utf8)
        await transport.setSidebarLayout(diagnosticData)
        _ = await snapshots.refresh(hostID, transports: provider, didChange: {})
        #expect(editor.source(for: hostID) == .draft)
        #expect(editor.underlyingSource(for: hostID) == .pluginDefaults)

        await transport.setSidebarLayout(nil)
        _ = await snapshots.refresh(hostID, transports: provider, didChange: {})
        #expect(editor.underlyingSource(for: hostID) == .missing)

        await transport.setSidebarLayoutReadFailure(NotificationRegistrationError.pluginNotInstalled)
        _ = await snapshots.refresh(hostID, transports: provider, didChange: {})
        #expect(editor.underlyingSource(for: hostID) == .unavailable)

        await gate.open()
        await snapshots.waitForPendingReads()
    }

    @Test func syncCopiesFullLayoutAndKeepsDraftOnFailureWithDistinctCopy() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let snapshot = AgentRowLayoutSnapshot(
            layout: AgentRowLayout(
                rows: [[.init(.workspace, fg: HexColor("#abc"), bold: false, dim: true)]],
                rowGap: 2,
                rowsByAgent: ["claude": [[.init(.custom("build_status"))]]]),
            diagnostics: ["using defaults"])
        let fetchState = FetchState(value: .loaded(snapshot))
        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: HerdrSidebarSnapshotStore(),
            fetch: { _ in fetchState.value })
        let hostID = UUID()
        editor.beginEditing()
        editor.setRows([[.init(.pane)]], kind: nil, for: hostID)
        let prior = editor.layout(for: hostID)

        fetchState.value = .unavailable
        await editor.syncFromPlugin(hostID, hostName: "Studio Mac")
        #expect(editor.layout(for: hostID) == prior)
        #expect(editor.syncStates[hostID] == .failed("Couldn't reach Studio Mac. Rows unchanged."))

        fetchState.value = nil
        await editor.syncFromPlugin(hostID)
        #expect(editor.layout(for: hostID) == prior)
        #expect(editor.syncStates[hostID] == .failed("You're offline. Rows unchanged."))

        fetchState.value = .loading
        await editor.syncFromPlugin(hostID)
        #expect(editor.layout(for: hostID) == prior)
        #expect(editor.syncStates[hostID] == .failed("You're offline. Rows unchanged."))

        fetchState.value = .loaded(nil)
        await editor.syncFromPlugin(hostID)
        #expect(editor.layout(for: hostID) == AgentRowLayout.consoleDefault.withHeelerRow([]))
        #expect(editor.syncStates[hostID] == .filled(
            "This Host has no plugin fields snapshot, so Heeler's fallback fields were used."))

        fetchState.value = .loaded(snapshot)
        await editor.syncFromPlugin(hostID)
        #expect(editor.layout(for: hostID) == snapshot.layout.withHeelerRow([]))
        #expect(editor.layout(for: hostID).rowsByAgent.isEmpty)
        #expect(editor.layout(for: hostID).rowGap == 2)
        #expect(editor.layout(for: hostID).rows[0][0].fg == HexColor("#abc"))
        #expect(editor.layout(for: hostID).rows[0][0].bold == false)
        #expect(editor.layout(for: hostID).rows[0][0].dim == true)
        #expect(editor.syncStates[hostID] == .filled(
            "The Heeler plugin couldn't read this Host's Herdr sidebar settings, so Herdr's "
                + "default fields were used. Update the plugin, or run herdr config check."))
        #expect(layouts.hostLayouts.isEmpty)

        fetchState.value = .loaded(AgentRowLayoutSnapshot(layout: snapshot.layout))
        await editor.syncFromPlugin(hostID)
        #expect(editor.syncStates[hostID] == .filled("Replaced with plugin fields."))
        #expect(editor.layout(for: hostID) == snapshot.layout.withHeelerRow([]))
        #expect(layouts.hostLayouts.isEmpty)
    }

    @Test func successfulSaveDropsAnInFlightSyncResult() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let hostID = UUID()
        let transport = ScriptedTransport()
        await transport.setSidebarLayout(pluginData)
        let (snapshots, fetch) = await makeSnapshots(hostID: hostID, transport: transport)
        let editor = AgentListFieldsEditor(layouts: layouts, snapshots: snapshots, fetch: fetch)

        editor.beginEditing()
        editor.setRows([[.init(.pane)]], kind: nil, for: hostID)
        let gate = ScriptedTransportCallGate()
        await transport.gateNextSidebarLayoutRead(gate)
        let sync = Task { await editor.syncFromPlugin(hostID) }
        await gate.waitForEntry()
        #expect(editor.syncStates[hostID] == .syncing)
        editor.save()
        #expect(editor.isEditing == false && editor.drafts.isEmpty)
        #expect(layouts.hostLayouts[hostID]?.rows == [[.init(.pane)]])
        await gate.open()
        await sync.value
        #expect(editor.drafts.isEmpty && editor.syncStates.isEmpty)
        #expect(layouts.hostLayouts[hostID]?.rows == [[.init(.pane)]])

        editor.beginEditing()
        #expect(editor.drafts.isEmpty && editor.dirtyHostIDs.isEmpty)
        #expect(editor.layout(for: hostID).rows == [[.init(.pane)]])
    }

    private final class FetchState {
        var value: HerdrSidebarSnapshotStore.HostState?

        init(value: HerdrSidebarSnapshotStore.HostState?) {
            self.value = value
        }
    }

    /// Catalog captured from a device that had run the unmerged PR #312
    /// build, which knew herdr's `machine` field (#320). The control case
    /// isolates that token.
    private nonisolated static let savedCatalogs: [(label: String, json: String)] = [
        ("simulator catalog", ##"{"hostLayouts":["F75B1706-8EAC-4641-AC08-1F9FF038A1F1",{"rows":[[{"token":"terminal_title_stripped","fg":"#6c7086","dim":false}],[{"token":"$pin_icon"},{"token":"workspace","fg":"#45475a","dim":false},{"token":"agent"}],[{"token":"machine"}]],"row_gap":0,"rows_by_agent":{}}],"version":1}"##),
        ("machine only", ##"{"hostLayouts":["F75B1706-8EAC-4641-AC08-1F9FF038A1F1",{"rows":[[{"token":"machine"}]]}],"version":1}"##),
        ("control: host instead of machine", ##"{"hostLayouts":["F75B1706-8EAC-4641-AC08-1F9FF038A1F1",{"rows":[[{"token":"terminal_title_stripped","fg":"#6c7086","dim":false}],[{"token":"$pin_icon"},{"token":"workspace","fg":"#45475a","dim":false},{"token":"agent"}],[{"token":"host"}]],"row_gap":0,"rows_by_agent":{}}],"version":1}"##),
    ]

    @Test(arguments: savedCatalogs)
    func savedCatalogFromAnotherBuildDoesNotBlockEdits(label: String, json: String) throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        defaults.set(Data(json.utf8), forKey: "agent-row-layouts")
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: HerdrSidebarSnapshotStore(), fetch: { _ in nil })
        let hostID = try #require(UUID(uuidString: "F75B1706-8EAC-4641-AC08-1F9FF038A1F1"))
        let rows: [AgentRow] = [[.init(.agent)], [], [.init(.directory)]]
        let committed = editor.commit(hostID) { $0.rows = rows }
        #expect(editor.errorMessage == nil, "\(label): \(editor.errorMessage ?? "")")
        #expect(committed, "\(label)")
    }

    @Test func resetSavedFieldsClearsAnUnreadableCatalogAndEndsTheSession() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        defaults.set(Data("not json".utf8), forKey: "agent-row-layouts")
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: HerdrSidebarSnapshotStore(), fetch: { _ in nil })
        let hostID = UUID()
        let rows: [AgentRow] = [[.init(.agent)]]
        #expect(editor.isCatalogUnreadable)
        let refused = editor.commit(hostID) { $0.rows = rows }
        #expect(refused == false)
        #expect(editor.errorMessage == AgentListFieldsCopy.unreadableCatalogEdit)
        #expect(editor.isEditing == false && editor.drafts.isEmpty)
        #expect(editor.layout(for: hostID) == .consoleDefault)
        #expect(defaults.data(forKey: "agent-row-layouts") == Data("not json".utf8))

        editor.resetSavedFields()
        #expect(editor.isCatalogUnreadable == false)
        #expect(editor.errorMessage == nil && editor.isEditing == false && editor.drafts.isEmpty)
        #expect(editor.layout(for: hostID) == .consoleDefault)
        let committed = editor.commit(hostID) { $0.rows = rows }
        #expect(committed)
        #expect(layouts.hostLayouts[hostID]?.rows == rows)
    }
}

@MainActor
@Suite("Agent List Fields inline editing")
struct AgentListFieldsInlineEditingTests {
    @Test func syncPreservesDefaultCustomizedAndEmptyThirdRowsAcrossReloads() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let hostID = UUID()
        let snapshot = AgentRowLayoutSnapshot(layout: AgentRowLayout(
            rows: [[.init(.workspace)], [.init(.custom("branch"))], [.init(.tab)]]))
        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: HerdrSidebarSnapshotStore(), fetch: { _ in .loaded(snapshot) })

        for thirdRow: AgentRow in [[], [.init(.directory)], [.init(.host, dim: true)]] {
            if !thirdRow.isEmpty {
                #expect(editor.commit(hostID) {
                    $0.rows = Array(AgentRowSlot.slotRows($0.rows).prefix(AgentRowSlot.herdrRowCount)) + [thirdRow]
                })
            }
            await editor.replaceWithPluginFields(hostID)
            let reloaded = AgentRowLayoutStore(defaults: defaults)
            #expect(reloaded.resolvedLayout(for: hostID, pluginSnapshot: snapshot).rows
                == [[.init(.workspace)], [.init(.custom("branch"))], thirdRow])
        }
    }

    /// herdr has no right side, so Sync from plugin keeps every row's: a
    /// Host following the default right sides still does, and a chosen one stays.
    @Test func syncKeepsEveryRowsRightSideAcrossReloads() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let hostID = UUID()
        let snapshot = AgentRowLayoutSnapshot(layout: AgentRowLayout(
            rows: [[.init(.workspace)], [.init(.custom("branch"))]]))
        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: HerdrSidebarSnapshotStore(), fetch: { _ in .loaded(snapshot) })

        await editor.replaceWithPluginFields(hostID)
        #expect(layouts.hostLayouts[hostID]?.trailing == nil)

        #expect(AgentLayoutTokensEditing.add(
            .status, editor: editor, hostID: hostID, rowIndex: 0, side: .trailing))
        let trailing: [AgentRow] = [[.init(.host), .init(.status)], [.init(.changes)], []]
        #expect(layouts.hostLayouts[hostID]?.trailing == trailing)
        await editor.replaceWithPluginFields(hostID)
        let reloaded = AgentRowLayoutStore(defaults: defaults).resolvedLayout(for: hostID, pluginSnapshot: snapshot)
        #expect(reloaded.rows == [[.init(.workspace)], [.init(.custom("branch"))], []])
        #expect(reloaded.trailing == trailing)
    }

    /// A herdr field the user moved to a right side stays there: Sync
    /// refills the left side without it, so no slot holds it twice.
    @Test func syncLeavesAFieldMovedRightOnTheRightOnly() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let hostID = UUID()
        let snapshot = AgentRowLayoutSnapshot(layout: AgentRowLayout(
            rows: [[.init(.stateIcon), .init(.workspace), .init(.tab)], [.init(.agent), .init(.custom("branch"))]]))
        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: HerdrSidebarSnapshotStore(), fetch: { _ in .loaded(snapshot) })
        await editor.replaceWithPluginFields(hostID)
        #expect(AgentLayoutTokensEditing.moveAcross(1, editor: editor, hostID: hostID, rowIndex: 1, from: .leading))
        #expect(layouts.hostLayouts[hostID]?.trailing?[1] == [.init(.custom("branch")), .init(.changes)])

        await editor.replaceWithPluginFields(hostID)
        let synced = try #require(layouts.hostLayouts[hostID])
        #expect(synced.rows[1] == [.init(.agent)])
        #expect(synced.trailing?[1] == [.init(.custom("branch")), .init(.changes)])
    }

    /// Apply to All Hosts saves one Host's fields, right sides included, as
    /// every other Host's own in one step and counts the Hosts it changed.
    /// The source keeps where its fields come from.
    @Test func applyToOtherHostsSavesOneHostsFieldsOnEveryOther() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: HerdrSidebarSnapshotStore(), fetch: { _ in nil })
        let (source, customized, following) = (UUID(), UUID(), UUID())
        let fields = AgentRowLayout(
            rows: [[.init(.agent)], [], [.init(.directory)]], rowGap: 1,
            trailing: [[.init(.statusBadge)], [], [.init(.changes)]])
        #expect(editor.commit(source) { $0 = fields })
        #expect(editor.commit(customized) { $0.rows = [[.init(.pane)]] })

        #expect(editor.applyToOtherHosts(from: source, among: [source, customized, following]) == 2)
        #expect(layouts.hostLayouts == [source: fields, customized: fields, following: fields])
        #expect(!editor.isEditing && editor.drafts.isEmpty && editor.errorMessage == nil)

        // Once every Host has them, applying again writes nothing.
        #expect(editor.applyToOtherHosts(from: source, among: [source, customized, following]) == 0)
        #expect(!editor.isEditing)

        // A source still on its herdr fields hands those over and stays on them.
        let unsaved = UUID()
        #expect(editor.applyToOtherHosts(from: unsaved, among: [unsaved, source]) == 1)
        #expect(layouts.hostLayouts[unsaved] == nil)
        #expect(layouts.hostLayouts[source] == .consoleDefault)

        // An unreadable catalog takes nothing and says why.
        defaults.set(Data("not json".utf8), forKey: "agent-row-layouts")
        let broken = AgentListFieldsEditor(
            layouts: AgentRowLayoutStore(defaults: defaults), snapshots: HerdrSidebarSnapshotStore(),
            fetch: { _ in nil })
        #expect(broken.applyToOtherHosts(from: source, among: [source, following]) == nil)
        #expect(broken.errorMessage == AgentListFieldsCopy.unreadableCatalogEdit)
        #expect(!broken.isEditing && broken.drafts.isEmpty)
        #expect(defaults.data(forKey: "agent-row-layouts") == Data("not json".utf8))
    }

    private func makeDefaults() throws -> (UserDefaults, cleanup: () -> Void) {
        let suite = "fields-inline-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (defaults, { defaults.removePersistentDomain(forName: suite) })
    }

    /// A field added through the sheet against an unreadable catalog must
    /// not linger as a draft that the rows then display as if saved (#320).
    @Test func inlineEditAgainstAnUnreadableCatalogLeavesNoDraftBehind() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        defaults.set(Data("not json".utf8), forKey: "agent-row-layouts")
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: HerdrSidebarSnapshotStore(), fetch: { _ in nil })
        let hostID = UUID()
        #expect(editor.isCatalogUnreadable)
        let added = AgentLayoutTokensEditing.add(.host, editor: editor, hostID: hostID, rowIndex: 2)
        #expect(added == false)
        #expect(editor.errorMessage == AgentListFieldsCopy.unreadableCatalogEdit)
        #expect(editor.isEditing == false && editor.drafts.isEmpty)
        #expect(editor.layout(for: hostID) == .consoleDefault)
        #expect(
            AgentLayoutTokensEditing.availableBuiltins(
                in: AgentLayoutTokensEditing.row(2, in: editor.layout(for: hostID).rows),
                from: AgentRowToken.heelerBuiltins)
                == [.host, .backend, .status, .directory, .path])
        #expect(defaults.data(forKey: "agent-row-layouts") == Data("not json".utf8))
    }

    @Test func commitValidatesAndPersistsOneChangeWithoutLeavingASessionOpen() throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: HerdrSidebarSnapshotStore(), fetch: { _ in nil })
        let hostID = UUID()

        // A no-op never writes a plugin-following Host as its own layout.
        #expect(editor.commit(hostID) { _ in } == false)
        #expect(layouts.hostLayouts[hostID] == nil && !editor.isEditing)

        #expect(editor.commit(hostID) { $0.rows = [[.init(.pane)]] })
        #expect(layouts.hostLayouts[hostID] == AgentRowLayout(rows: [[.init(.pane)]]))
        #expect(!editor.isEditing && editor.drafts.isEmpty && editor.errorMessage == nil)
        #expect(editor.layout(for: hostID) == AgentRowLayout(rows: [[.init(.pane)]]))

        // An invalid change writes nothing, ends the session, and keeps its message.
        #expect(editor.commit(hostID) { $0.rows = Array(repeating: [], count: 4) } == false)
        #expect(layouts.hostLayouts[hostID] == AgentRowLayout(rows: [[.init(.pane)]]))
        #expect(!editor.isEditing)
        #expect(editor.errorMessage?.contains("at most 3 rows") == true)

        // The next good change clears the message.
        #expect(editor.commit(hostID) { $0.rowGap = 2 })
        #expect(editor.errorMessage == nil)
        #expect(layouts.hostLayouts[hostID]?.rowGap == 2)

        // Inside an open draft session the change joins the session and saves it.
        editor.beginEditing()
        editor.setRows([[.init(.agent)]], kind: nil, for: hostID)
        #expect(editor.commit(hostID) { $0.rowGap = 0 })
        #expect(!editor.isEditing)
        #expect(layouts.hostLayouts[hostID] == AgentRowLayout(rows: [[.init(.agent)]]))
    }

    @Test func replaceWithPluginFieldsSavesAtOnceAndKeepsItsMessage() async throws {
        let (defaults, cleanup) = try makeDefaults()
        defer { cleanup() }
        let layouts = AgentRowLayoutStore(defaults: defaults)
        let hostID = UUID()
        let saved = AgentRowLayout(rows: [[.init(.pane)]], rowGap: 1)
        try layouts.setLayout(saved, for: hostID)
        let snapshot = AgentRowLayoutSnapshot(layout: AgentRowLayout(
            rows: [[.init(.stateIcon), .init(.workspace)], [.init(.agent)], [.init(.tab)], [.init(.pane)]],
            rowGap: 2, rowsByAgent: ["claude": [[.init(.terminalTitle)]]]))
        let state = AsyncFetchState()

        let editor = AgentListFieldsEditor(
            layouts: layouts, snapshots: HerdrSidebarSnapshotStore(),
            fetch: { _ in await state.value })

        await state.set(.unavailable)
        await editor.replaceWithPluginFields(hostID, hostName: "Studio Mac")
        #expect(editor.syncStates[hostID] == .failed("Couldn't reach Studio Mac. Rows unchanged."))
        #expect(layouts.hostLayouts[hostID] == saved && !editor.isEditing)

        await state.set(nil)
        await editor.replaceWithPluginFields(hostID)
        #expect(editor.syncStates[hostID] == .failed("You're offline. Rows unchanged."))
        #expect(layouts.hostLayouts[hostID] == saved && !editor.isEditing)

        await state.set(.loaded(snapshot))
        await editor.replaceWithPluginFields(hostID)
        #expect(editor.syncStates[hostID] == .filled("Replaced with plugin fields."))
        #expect(layouts.hostLayouts[hostID] == snapshot.layout.withHeelerRow([]))
        #expect(layouts.hostLayouts[hostID]?.rows.count == 3)
        #expect(!editor.isEditing && editor.drafts.isEmpty)

        // The next inline change clears the sync message.
        #expect(editor.commit(hostID) { $0.rows = [[.init(.agent)]] })
        #expect(editor.syncStates[hostID] == nil)

        await state.set(.loaded(nil))
        await editor.replaceWithPluginFields(hostID)
        #expect(layouts.hostLayouts[hostID] == AgentRowLayout.consoleDefault.withHeelerRow([]))
        #expect(editor.syncStates[hostID] == .filled(
            "This Host has no plugin fields snapshot, so Heeler's fallback fields were used."))
    }
}

private actor AsyncFetchState {
    var value: HerdrSidebarSnapshotStore.HostState?
    func set(_ next: HerdrSidebarSnapshotStore.HostState?) { value = next }
}
