import Foundation
import Testing

import HeelerCore
import HeelerExtensionCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("Workspace lead grouping")
struct ConsoleWorkspaceLeadGroupingTests {
    private static let main = RepositoryCheckout(
        repoKey: "/src/app/.git", repoName: "app", repoRoot: "/src/app",
        checkoutPath: "/src/app", isLinkedWorktree: false)
    private static let worktree = RepositoryCheckout(
        repoKey: main.repoKey, repoName: main.repoName, repoRoot: main.repoRoot,
        checkoutPath: "/wt/edit", isLinkedWorktree: true)

    private let host = Host.fixture(name: "alpha", address: "alpha.example")

    private func workspace(_ id: String, lead: String? = nil, checkout: RepositoryCheckout? = nil) -> ConsoleWorkspace {
        ConsoleWorkspace(id: id, label: id.uppercased(), order: Int(id.dropFirst()) ?? 0, checkout: checkout, leadID: lead)
    }

    private func browser(
        _ workspaces: [ConsoleWorkspace], groups: [ConsoleWorkspaceGroup] = [],
        collapsed: Set<ConsoleWorkspaceGroup.ID> = []
    ) -> ConsoleWorkspaceBrowser {
        let placed = workspaces.enumerated().map { position, workspace in
            ConsoleWorkspace(
                id: workspace.id, label: workspace.label, order: position, checkout: workspace.checkout,
                leadID: workspace.leadID)
        }
        return ConsoleWorkspaceBrowser(
            hosts: [host], agents: [], terminals: [], workspacesByHost: [host.id: placed],
            links: [host.id: .online], groups: groups, collapsedGroupIDs: collapsed)
    }

    private func machine(_ browser: ConsoleWorkspaceBrowser) throws -> ConsoleWorkspaceBrowser.Machine {
        try #require(browser.machines.first)
    }

    private func titles(_ entries: [ConsoleWorkspaceEntry]) -> [String] { entries.map(\.title) }

    private func folderTitles(_ machine: ConsoleWorkspaceBrowser.Machine, _ index: Int) -> [String] {
        machine.folders.indices.contains(index) ? titles(machine.folders[index].entries) : []
    }

    private func userGroup(_ name: String, _ ids: String...) -> ConsoleWorkspaceGroup {
        ConsoleWorkspaceGroup(
            name: name, hostIDs: [host.id],
            workspaceIDs: Set(ids.map { ConsoleWorkspaceSection.ID(hostID: host.id, workspaceID: $0) }))
    }

    @Test func aDeclaredLeadAndItsHelpersFormOneAutomaticFolder() throws {
        let machine = try machine(
            browser([workspace("w1"), workspace("w2", lead: "w1"), workspace("w3", lead: "w1"), workspace("w4")]))

        #expect(machine.folders.count == 1)
        #expect(machine.folders.first?.isAutomatic == true)
        #expect(machine.folders.first?.name == "W1")
        #expect(folderTitles(machine, 0) == ["W1", "W2", "W3"])
        #expect(titles(machine.ungrouped) == ["W4"])
    }

    @Test func aChainOfLeadsResolvesToTheRoot() throws {
        let machine = try machine(
            browser([workspace("w1"), workspace("w2", lead: "w1"), workspace("w3", lead: "w2")]))

        #expect(machine.folders.count == 1)
        #expect(machine.folders.first?.name == "W1")
        #expect(folderTitles(machine, 0) == ["W1", "W2", "W3"])
        #expect(machine.ungrouped.isEmpty)
    }

    @Test func aLeadWithNoHelperStaysUngrouped() throws {
        let machine = try machine(browser([workspace("w1"), workspace("w2")]))

        #expect(machine.folders.isEmpty)
        #expect(titles(machine.ungrouped) == ["W1", "W2"])
    }

    @Test func aLeadThatIsNotOnTheHostIsIgnored() throws {
        let machine = try machine(browser([workspace("w1"), workspace("w2", lead: "gone")]))

        #expect(machine.folders.isEmpty)
        #expect(titles(machine.ungrouped) == ["W1", "W2"])
    }

    @Test func aCycleLeavesEveryWorkspaceInItAndThoseThatLeadIntoItAlone() throws {
        let machine = try machine(
            browser([
                workspace("w1", lead: "w2"), workspace("w2", lead: "w1"), workspace("w3", lead: "w1"),
                workspace("w4", lead: "w4"),
            ]))

        #expect(machine.folders.isEmpty)
        #expect(titles(machine.ungrouped) == ["W1", "W2", "W3", "W4"])
    }

    @Test func aWorkspaceDeclaringTwoDifferentLeadsThroughItsRepositoryIsLeftAlone() throws {
        let machine = try machine(
            browser([
                workspace("w1"), workspace("w2"),
                workspace("main", lead: "w1", checkout: Self.main),
                workspace("edit", lead: "w2", checkout: Self.worktree),
            ]))

        #expect(machine.folders.isEmpty)
        #expect(titles(machine.ungrouped) == ["W1", "W2", "app"])
    }

    @Test func aRepositoryWhosePlacesNameTheSameLeadJoinsIt() throws {
        let machine = try machine(
            browser([
                workspace("w1"),
                workspace("main", lead: "w1", checkout: Self.main),
                workspace("edit", lead: "w1", checkout: Self.worktree),
            ]))

        #expect(machine.folders.count == 1)
        #expect(folderTitles(machine, 0) == ["W1", "app"])
    }

    @Test func aWorktreeNamingItsOwnRepositoryAsLeadChangesNothing() throws {
        let machine = try machine(
            browser([
                workspace("main", checkout: Self.main),
                workspace("edit", lead: "main", checkout: Self.worktree),
            ]))

        #expect(machine.folders.isEmpty)
        #expect(titles(machine.ungrouped) == ["app"])
    }

    @Test func aWorkspaceTheUserPlacedStaysWhereTheUserPutIt() throws {
        let manual = userGroup("Mine", "w2")
        let machine = try machine(
            browser([workspace("w1"), workspace("w2", lead: "w1"), workspace("w3", lead: "w1")], groups: [manual]))

        #expect(machine.folders.map(\.name) == ["Mine", "W1"])
        #expect(machine.folders.map(\.isAutomatic) == [false, true])
        #expect(folderTitles(machine, 0) == ["W2"])
        #expect(folderTitles(machine, 1) == ["W1", "W3"])
    }

    @Test func aWorkspaceTheUserPlacedAloneLeavesNoAutomaticFolderBehind() throws {
        let manual = userGroup("Mine", "w2")
        let machine = try machine(browser([workspace("w1"), workspace("w2", lead: "w1")], groups: [manual]))

        #expect(machine.folders.map(\.name) == ["Mine"])
        #expect(titles(machine.ungrouped) == ["W1"])
    }

    @Test func aHelperJoinsItsLeadsGroupWhenTheUserPlacedTheLead() throws {
        let manual = userGroup("Mine", "w1")
        let machine = try machine(browser([workspace("w1"), workspace("w2", lead: "w1")], groups: [manual]))

        #expect(machine.folders.map(\.name) == ["Mine"])
        #expect(machine.folders.map(\.isAutomatic) == [false])
        #expect(folderTitles(machine, 0) == ["W1", "W2"])
        #expect(machine.ungrouped.isEmpty)
    }

    @Test func aHelperFollowsTheNearestLeadTheUserPlaced() throws {
        let manual = userGroup("Mine", "w2")
        let machine = try machine(
            browser([workspace("w1"), workspace("w2", lead: "w1"), workspace("w3", lead: "w2")], groups: [manual]))

        #expect(machine.folders.map(\.name) == ["Mine"])
        #expect(folderTitles(machine, 0) == ["W2", "W3"])
        #expect(titles(machine.ungrouped) == ["W1"])
    }

    @Test func aPlacedLeadAnchorsItsHelpersEvenWhenItsOwnLeadsLoop() throws {
        let manual = userGroup("Mine", "w2")
        let machine = try machine(
            browser(
                [workspace("w1", lead: "w2"), workspace("w2", lead: "w1"), workspace("w3", lead: "w2")],
                groups: [manual]))

        #expect(machine.folders.map(\.name) == ["Mine"])
        #expect(folderTitles(machine, 0) == ["W1", "W2", "W3"])
        #expect(machine.ungrouped.isEmpty)
    }

    @Test func aRepositoryWithOneValidLeadAndOneStaleLeadIsLeftAlone() throws {
        let machine = try machine(
            browser([
                workspace("w1"),
                workspace("main", lead: "w1", checkout: Self.main),
                workspace("edit", lead: "gone", checkout: Self.worktree),
            ]))

        #expect(machine.folders.isEmpty)
        #expect(titles(machine.ungrouped) == ["W1", "app"])
    }

    @Test func aRepositoryWhoseWorktreeNamesItsMainCheckoutStillJoinsTheLeadOfTheMain() throws {
        let machine = try machine(
            browser([
                workspace("w1"),
                workspace("main", lead: "w1", checkout: Self.main),
                workspace("edit", lead: "main", checkout: Self.worktree),
            ]))

        #expect(machine.folders.count == 1)
        #expect(folderTitles(machine, 0) == ["W1", "app"])
    }

    @Test func automaticMembershipIsNeverStoredAndIsDerivedAgainOnEachBuild() throws {
        let defaults = InMemoryUserDefaults()
        let store = ConsoleWorkspaceGroupStore(defaults: defaults)
        let manual = try #require(store.createGroup(name: "Mine", hostIDs: [host.id], workspaceIDs: [.init(hostID: host.id, workspaceID: "w9")]))
        let saved = defaults.data(forKey: "console-list.workspace-groups")
        let workspaces = [workspace("w1"), workspace("w2", lead: "w1"), workspace("w9")]

        let first = try machine(browser(workspaces, groups: store.groups))
        #expect(first.folders.map(\.name) == ["Mine", "W1"])
        #expect(store.groups == [manual])
        #expect(defaults.data(forKey: "console-list.workspace-groups") == saved)

        let restarted = ConsoleWorkspaceGroupStore(defaults: defaults)
        let second = try machine(browser(workspaces, groups: restarted.groups))
        #expect(restarted.groups == [manual])
        #expect(second.folders.map(\.id) == first.folders.map(\.id))
        #expect(second.folders.map(\.name) == first.folders.map(\.name))
    }

    @Test func aLeadThatVanishesDissolvesItsFolderAndTouchesNoUserGroup() throws {
        let store = ConsoleWorkspaceGroupStore(defaults: InMemoryUserDefaults())
        let manual = try #require(store.createGroup(name: "Mine", hostIDs: [host.id], workspaceIDs: [.init(hostID: host.id, workspaceID: "w9")]))

        let before = try machine(browser([workspace("w1"), workspace("w2", lead: "w1"), workspace("w9")], groups: store.groups))
        let after = try machine(browser([workspace("w2", lead: "w1"), workspace("w9")], groups: store.groups))

        #expect(before.folders.map(\.name) == ["Mine", "W1"])
        #expect(after.folders.map(\.name) == ["Mine"])
        #expect(titles(after.ungrouped) == ["W2"])
        #expect(store.groups == [manual])
    }

    @Test func theAutomaticFolderKeepsItsIdentityAndItsCollapsedState() throws {
        let workspaces = [workspace("w1"), workspace("w2", lead: "w1")]
        let first = try machine(browser(workspaces))
        let id = try #require(first.folders.first?.id)

        let collapsed = try machine(browser(workspaces + [workspace("w3")], collapsed: [id]))

        #expect(collapsed.folders.map(\.id) == [id])
        #expect(collapsed.folders.map(\.isCollapsed) == [true])
        #expect(first.folders.map(\.isCollapsed) == [false])
    }

    @Test func twoLeadsMakeTwoFoldersWithDistinctIdentities() throws {
        let machine = try machine(
            browser([workspace("w1"), workspace("w2"), workspace("w3", lead: "w1"), workspace("w4", lead: "w2")]))

        #expect(machine.folders.map(\.name) == ["W1", "W2"])
        #expect(Set(machine.folders.map(\.id)).count == 2)
    }

    @Test func aGroupsEditablePartExcludesHelpersPlacedOnlyByTheirLead() throws {
        let manual = userGroup("Mine", "w1")
        let machine = try machine(browser([workspace("w1"), workspace("w2", lead: "w1")], groups: [manual]))
        let folder = try #require(machine.folders.first)
        let helper = try #require(machine.entries.first { $0.title == "W2" })

        #expect(titles(folder.entries) == ["W1", "W2"])
        #expect(titles(folder.storedEntries) == ["W1"])
        #expect(folder.leadPlaced == [helper.id])
    }

    @Test func aHelperPlacedOnlyByItsLeadCountsAsUngroupedForTheUser() throws {
        let manual = userGroup("Mine", "w1")
        let both = browser([workspace("w1"), workspace("w2", lead: "w1"), workspace("w3", lead: "w2")])
        let placed = browser([workspace("w1"), workspace("w2", lead: "w1")], groups: [manual])
        let helper = try #require(placed.entries.first { $0.title == "W2" }?.id)
        let root = try #require(placed.entries.first { $0.title == "W1" }?.id)
        let automatic = try #require(both.entries.first { $0.title == "W3" }?.id)

        #expect(placed.storedFolder(of: helper) == nil)
        #expect(placed.storedFolder(of: root)?.name == "Mine")
        #expect(both.storedFolder(of: automatic) == nil)
    }

    @Test func aTogglingOfTheAutomaticFolderChangesNoStoredGroup() throws {
        let store = ConsoleWorkspaceGroupStore(defaults: InMemoryUserDefaults())
        let first = try machine(browser([workspace("w1"), workspace("w2", lead: "w1")], groups: store.groups))
        let id = try #require(first.folders.first?.id)

        store.toggleCollapsed(id)

        #expect(store.groups.isEmpty)
        #expect(store.group(with: id) == nil)
    }

    @Test func theCollapsedStateOfAnAutomaticFolderIsKeptInMemoryAndNeverWritten() throws {
        let defaults = InMemoryUserDefaults()
        let key = "console-list.collapsed-workspace-groups"
        let store = ConsoleWorkspaceGroupStore(defaults: defaults)
        let manual = try #require(store.createGroup(name: "Mine", hostIDs: [host.id], workspaceIDs: [.init(hostID: host.id, workspaceID: "w9")]))
        let automatic = ConsoleWorkspaceLeadGrouping.automaticID(for: .init(hostID: host.id, workspaceID: "w1"))

        store.toggleCollapsed(automatic)
        #expect(store.collapsedGroupIDs == [automatic])
        #expect(defaults.stringArray(forKey: key) == nil)
        #expect(ConsoleWorkspaceGroupStore(defaults: defaults).collapsedGroupIDs.isEmpty)

        store.toggleCollapsed(manual.id)
        #expect(defaults.stringArray(forKey: key) == [manual.id.uuidString])
        store.toggleCollapsed(automatic)
        #expect(store.collapsedGroupIDs == [manual.id])
    }

    @Test func theAgentsListKeepsAnAutomaticGroupsCollapsedStateInMemoryToo() {
        let defaults = InMemoryUserDefaults()
        let key = "terminal-list.collapsed-workspace-groups"
        let presentation = TerminalListPresentationStore(defaults: defaults)
        let automatic = ConsoleWorkspaceLeadGrouping.automaticID(for: .init(hostID: host.id, workspaceID: "w1"))
        let stored = UUID()

        presentation.toggleCollapsedWorkspaceGroup(automatic, isAutomatic: true)
        #expect(defaults.stringArray(forKey: key) == nil)
        #expect(TerminalListPresentationStore(defaults: defaults).collapsedWorkspaceGroups.isEmpty)

        presentation.toggleCollapsedWorkspaceGroup(stored, isAutomatic: false)
        #expect(defaults.stringArray(forKey: key) == [stored.uuidString])
    }

    @Test func theAssignmentMenuLabelsAHelperPlacedByItsLeadAndOffersNoWayOut() {
        let mine = ConsoleWorkspaceGroup(name: "Mine", hostIDs: [host.id])
        let user = ConsoleDisplayedGroup(id: mine.id, name: "Mine", isAutomatic: false)
        let automatic = ConsoleDisplayedGroup(id: UUID(), name: "W1", isAutomatic: true)

        #expect(ConsoleWorkspaceGroupChoice(stored: mine, byLead: nil) == .init(stored: mine, byLead: automatic))
        #expect(ConsoleWorkspaceGroupChoice(stored: mine, byLead: nil).selected == user)
        #expect(ConsoleWorkspaceGroupChoice(stored: mine, byLead: nil).offersNoGroup)
        #expect(ConsoleWorkspaceGroupChoice(stored: nil, byLead: user).selected == user)
        #expect(!ConsoleWorkspaceGroupChoice(stored: nil, byLead: user).offersNoGroup)
        #expect(ConsoleWorkspaceGroupChoice(stored: nil, byLead: automatic).selected == nil)
        #expect(!ConsoleWorkspaceGroupChoice(stored: nil, byLead: automatic).offersNoGroup)
        #expect(ConsoleWorkspaceGroupChoice(stored: nil, byLead: nil).selected == nil)
        #expect(ConsoleWorkspaceGroupChoice(stored: nil, byLead: nil).offersNoGroup)
    }

    @Test func repositorySiblingCardsInTheAgentsListMoveTogetherWithTheirLead() throws {
        let workspaces = [
            workspace("w1", checkout: Self.main), workspace("w2", checkout: Self.worktree),
            workspace("w3", lead: "w2"),
        ]
        let grouped = projection(workspaces).groupedWorkspaces()

        #expect(grouped.groups.count == 1)
        #expect(grouped.groups.first?.isAutomatic == true)
        #expect(grouped.groups.first?.workspaces.map(\.workspaceID) == ["w1", "w2", "w3"])
        #expect(grouped.ungrouped.isEmpty)
        let rail = try machine(browser(workspaces))
        #expect(rail.folders.map(\.name) == ["app"])
        #expect(grouped.groups.map(\.name) == rail.folders.map(\.name))
        #expect(grouped.groups.map(\.id) == rail.folders.map(\.id))
    }

    @Test func aWorktreeNamingItsOwnRepositorySiblingMakesNoFolderInTheAgentsList() throws {
        let workspaces = [
            workspace("w1", checkout: Self.main), workspace("w2", lead: "w1", checkout: Self.worktree),
        ]
        let grouped = projection(workspaces).groupedWorkspaces()

        #expect(grouped.groups.isEmpty)
        #expect(grouped.ungrouped.count == 2)
    }

    @Test func aRememberedListingKeepsTheLeadsSoAnOfflineHostStaysGrouped() throws {
        let defaults = InMemoryUserDefaults()
        let workspaces = [workspace("w1"), workspace("w2", lead: "w1")]
        ConsoleWorkspaceMemory(defaults: defaults).record(workspaces, agents: [], terminals: [], on: host)

        let remembered = try #require(ConsoleWorkspaceMemory(defaults: defaults).workspaces(on: host))

        #expect(remembered.map(\.leadID) == [nil, "w1"])
        let machine = try machine(browser(remembered))
        #expect(machine.folders.map(\.name) == ["W1"])
    }

    private struct Item: Equatable {
        let id: ConsoleWorkspaceSection.ID
        let lead: ConsoleWorkspaceSection.ID?
    }

    @Test func aLeadNamedOnAnotherHostNeverJoinsAcrossHosts() {
        let other = Host.fixture(name: "beta", address: "beta.example")
        let items = [
            Item(id: .init(hostID: host.id, workspaceID: "w1"), lead: nil),
            Item(id: .init(hostID: other.id, workspaceID: "w2"), lead: .init(hostID: host.id, workspaceID: "w1")),
            Item(id: .init(hostID: other.id, workspaceID: "w1"), lead: nil),
            Item(id: .init(hostID: other.id, workspaceID: "w3"), lead: .init(hostID: other.id, workspaceID: "w1")),
        ]

        let parts = ConsoleWorkspaceLeadGrouping.partition(
            items, hostIDs: [host.id, other.id], groups: [], memberIDs: { [$0.id] },
            leadIDs: { $0.lead.map { [$0] } ?? [] }, title: { $0.id.workspaceID })

        #expect(parts.grouped.count == 1)
        #expect(parts.grouped.first?.items.map(\.id.workspaceID) == ["w1", "w3"])
        #expect(parts.grouped.first?.items.allSatisfy { $0.id.hostID == other.id } == true)
        #expect(parts.ungrouped.map(\.id.workspaceID) == ["w1", "w2"])
    }

    @Test func theAgentsListGroupsTheSameWayAsTheRail() throws {
        let manual = userGroup("Mine", "w4")
        let workspaces = [workspace("w1"), workspace("w2", lead: "w1"), workspace("w3", lead: "gone"), workspace("w4", lead: "w1")]
        let terminals = workspaces.map { terminal($0.id) }
        let projection = TerminalListProjection(
            hosts: [host], terminals: terminals, workspacesByHost: [host.id: workspaces], agents: [],
            hostStatuses: [host.id: .connected], hostStandingFailures: [:], hostsAwaitingSnapshot: [],
            hostSyncErrors: [:], workspaceGroups: [manual])

        let grouped = projection.groupedWorkspaces()

        #expect(grouped.groups.map(\.name) == ["Mine", "W1"])
        #expect(grouped.groups.map(\.isAutomatic) == [false, true])
        #expect(grouped.groups.map { $0.workspaces.map(\.workspaceID) } == [["w4"], ["w1", "w2"]])
        #expect(grouped.ungrouped.map(\.workspaceID) == ["w3"])
    }

    private func projection(_ workspaces: [ConsoleWorkspace]) -> TerminalListProjection {
        TerminalListProjection(
            hosts: [host], terminals: workspaces.map { terminal($0.id) }, workspacesByHost: [host.id: workspaces],
            agents: [], hostStatuses: [host.id: .connected], hostStandingFailures: [:], hostsAwaitingSnapshot: [],
            hostSyncErrors: [:], workspaceGroups: [])
    }

    private func terminal(_ workspaceID: String) -> ConsoleTerminal {
        ConsoleTerminal(
            hostID: host.id, hostName: host.displayName,
            pane: PaneInfo(
                agentStatus: .unknown, focused: false, paneID: "p-\(workspaceID)", revision: 1,
                tabID: "\(workspaceID):t1", terminalID: "term-\(workspaceID)", workspaceID: workspaceID),
            workspaceLabel: workspaceID.uppercased(), tabLabel: nil, workspaceOrder: 0, tabPosition: 0,
            snapshotOrder: 0, snapshotAgentKind: nil)
    }
}
