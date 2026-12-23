import Observation
import SwiftUI
import HeelerExtensionCore
import HeelerCore
import HeelerDomain





extension EnvironmentValues {
    /// What removing a Host cleans up; see `HostRemovalDependencies`.
    @Entry var hostRemovalDependencies = HostRemovalDependencies()
}


/// Host management (#14): the Hosts with add/edit/remove, grouped by what
/// each needs from the user (#316). A row is a Host with the Servers that are
/// on (ADR 0047) and leads to Host detail, where they are switched.
struct HostListView: View {
    let store: HostStore
    private let initialHostID: Host.ID?
    /// Opens `initialHostID`'s Host Helper sheet over its detail.
    private let opensHostHelper: Bool
    private let usageStore: ((Host.ID) -> AgentUsageStore?)?
    /// Shows a Host on the Usage tab.
    private let openUsage: ((Host.ID) -> Void)?
    private let connectionStatuses: [Host.ID: EventsSessionStatus]
    private let standingFailures: [Host.ID: TransportError]
    private let latencies: [Host.ID: Duration]
    /// The route each connected Host reached (ADR 0022).
    private let routeIDs: [Host.ID: HostRoute.ID]
    /// Why a connected Host's Agents could not be synced, per Host.
    private let syncIssues: [Host.ID: String]
    private let coreEnvironmentNotices: [Host.ID: HerdrCoreEnvironmentNotice]
    /// The Console, for the harness edits this device applied on a Host.
    private let harnessEdits: ConsoleStore?
    /// Hosts whose Host-detail Reconnect request is in flight. Distinct from
    /// `EventsSessionStatus.reconnecting`.
    private let manualReconnectInFlightHostIDs: Set<Host.ID>
    private let retryConnection: (@MainActor @Sendable (Host.ID) async -> Void)?
    /// Host detail's Reconnect: every Server of the Host dials again, on one
    /// route (ADR 0058).
    private let reconnectHost: (@MainActor @Sendable (HostMachine) async -> Void)?
    /// Stops a Server's connection attempt instead of waiting for its timeout.
    private let stopConnecting: (@MainActor @Sendable (Host.ID) async -> Void)?
    /// Where `initialHostID` was opened from. Its detail's back button goes
    /// back there instead of to this list.
    private let origin: HostListOrigin?
    /// Closes the list where it is presented as a sheet, as on iPad; nil
    /// where it is a tab.
    private let onDone: (@MainActor () -> Void)?
    /// Settings, pushed from a gear, where it has no tab of its own.
    private let settings: HostListSettingsLink?
    @State private var removal: HostRemovalStore
    @State private var certProfileStore = SSHCertificateProfileStore.shared
    @State private var certRenewal = SSHCertificateRenewalController()
    @State private var systemMetrics: HostSystemMetricsStore?
    /// What each Host was last found to run.
    private let discoveries: HostServerDiscoveryStore
    @Environment(\.hostOnboardingDependencies) private var onboardingDependencies
    @Environment(\.hostRemovalDependencies) private var removalDependencies
    @Environment(\.hostMergeDependencies) private var mergeDependencies
    @State private var merge: HostMergeStore
    @State private var reviewedMerge: HostMergeProposal?
    /// Which Hosts hold an older Plugin or Helper; nil in previews and tests.
    @Environment(HostUpdatesStore.self) private var updates: HostUpdatesStore?
    @State private var updatesRequest: HostUpdatesRequest?
    @State private var isAddingHost = false
    @State private var editingHost: Host?
    /// A record of the Host the wizard just added, while its row is lit.
    @State private var newlyAddedHost: Host.ID?
    /// State, not `@AppStorage`: a defaults write lands outside the toggle's
    /// animation, so the group would snap shut.
    @State private var collapsedGroups: Set<HostHealthGroup>
    @State private var isScanningToPair = false
    @State private var manualFallbackRequested = false
    @State private var isShowingSetupGuide: Bool
    /// What the Setup Guide asked for; started once its sheet is gone, so
    /// the two sheets never overlap.
    @State private var pendingSetupGuideAction: HostSetupGuideAction?
    /// Stashed while a Host form / Pairing scan sheet dismisses; navigation
    /// waits for `onDismiss` so the TOFU alert is not suppressed mid-transition
    /// (#359).
    @State private var pendingOnboardingHostID: Host.ID?
    @State private var path: [HostDetailDestination]
    @State private var editMode: EditMode = .inactive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        store: HostStore,
        initialHostID: Host.ID? = nil,
        opensHostHelper: Bool = false,
        usageStore: ((Host.ID) -> AgentUsageStore?)? = nil,
        openUsage: ((Host.ID) -> Void)? = nil,
        showsSetupGuide: Bool = false,
        initialAction: HostSetupGuideAction? = nil,
        connectionStatuses: [Host.ID: EventsSessionStatus] = [:],
        standingFailures: [Host.ID: TransportError] = [:],
        latencies: [Host.ID: Duration] = [:],
        routeIDs: [Host.ID: HostRoute.ID] = [:],
        syncIssues: [Host.ID: String] = [:],
        coreEnvironmentNotices: [Host.ID: HerdrCoreEnvironmentNotice] = [:],
        harnessEdits: ConsoleStore? = nil,
        manualReconnectInFlightHostIDs: Set<Host.ID> = [],
        retryConnection: (@MainActor @Sendable (Host.ID) async -> Void)? = nil,
        reconnectHost: (@MainActor @Sendable (HostMachine) async -> Void)? = nil,
        stopConnecting: (@MainActor @Sendable (Host.ID) async -> Void)? = nil,
        origin: HostListOrigin? = nil,
        discoveries: HostServerDiscoveryStore = .shared,
        settings: HostListSettingsLink? = nil,
        onDone: (@MainActor () -> Void)? = nil
    ) {
        self.store = store
        self.discoveries = discoveries
        self.initialHostID = initialHostID
        self.opensHostHelper = opensHostHelper
        self.usageStore = usageStore
        self.openUsage = openUsage
        _isShowingSetupGuide = State(initialValue: showsSetupGuide)
        _isScanningToPair = State(initialValue: initialAction == .scanToPair)
        _isAddingHost = State(initialValue: initialAction == .addManually)
        self.connectionStatuses = connectionStatuses
        self.standingFailures = standingFailures
        self.latencies = latencies
        self.routeIDs = routeIDs
        self.syncIssues = syncIssues
        self.coreEnvironmentNotices = coreEnvironmentNotices
        self.harnessEdits = harnessEdits
        self.manualReconnectInFlightHostIDs = manualReconnectInFlightHostIDs
        self.retryConnection = retryConnection
        self.reconnectHost = reconnectHost
        self.stopConnecting = stopConnecting
        self.origin = origin
        self.onDone = onDone
        self.settings = settings
        // On the stack from the first frame, so the requested detail never
        // renders with the list's back button first.
        _path = State(
            initialValue: settings?.isShownInitially == true
                ? [.settings]
                : Self.requestedPath(initialHostID, opensHostHelper: opensHostHelper, in: store))
        _removal = State(initialValue: HostRemovalStore(store: store))
        _merge = State(initialValue: HostMergeStore(store: store))
        _systemMetrics = State(initialValue: harnessEdits.map { HostSystemMetricsStore(console: $0) })
        _collapsedGroups = State(initialValue: HostHealthGroup.collapsed(in: .standard))
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if store.isCatalogUnavailable {
                    ContentUnavailableView {
                        Label("Hosts Unavailable", systemImage: "externaldrive.badge.exclamationmark")
                    } description: {
                        Text(
                            store.isAwaitingProtectedData
                                ? String(localized: "Unlock this device to load your saved Hosts.")
                                : String(localized: "The saved Host catalog could not be read. Its original data was preserved; reinstalling or adding a Host would risk losing it."))
                    }
                } else if store.hosts.isEmpty, unreadableKindCatalogMessages.isEmpty {
                    ContentUnavailableView {
                        Label("No Hosts", systemImage: "server.rack")
                    } description: {
                        Text("Add a machine that runs Herdr, Tmux or Rex to get started.")
                    } actions: {
                        NoHostsEmptyActions(
                            onScanToPair: { isScanningToPair = true },
                            onAddManually: { isAddingHost = true },
                            onSetupGuide: { isShowingSetupGuide = true }
                        )
                    }
                } else {
                    hostList
                }
            }
            .navigationTitle(isReordering ? String(localized: "Reorder Hosts") : String(localized: "Hosts"))
            .toolbar {
                if isReordering {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            withAnimation(reduceMotion ? nil : .snappy) {
                                editMode = .inactive
                            }
                        }
                        .accessibilityIdentifier("hosts.reorder.done")
                    }
                } else {
                    if let onDone {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done", action: onDone)
                        }
                    }
                    if canOrderHosts, onDone == nil {
                        ToolbarItem(placement: .topBarLeading) {
                            sortMenu
                        }
                    }
                    if canOrderHosts, onDone != nil {
                        ToolbarItem(placement: .primaryAction) {
                            sortMenu
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Scan to Pair", systemImage: "qrcode.viewfinder") {
                            isScanningToPair = true
                        }
                        .disabled(store.isCatalogUnavailable)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add Host", systemImage: "plus") { isAddingHost = true }
                            .disabled(store.isCatalogUnavailable)
                    }
                    if settings != nil {
                        if #available(iOS 26.0, *) {
                            ToolbarSpacer(.fixed, placement: .primaryAction)
                        }
                        ToolbarItem(placement: .primaryAction) {
                            Button(ConsoleTab.settings.title, systemImage: "gearshape") {
                                path = [.settings]
                            }
                            .accessibilityIdentifier("hosts.settings")
                        }
                    }
                }
            }
            .navigationDestination(for: HostDetailDestination.self) { route in
                destination(for: route)
            }
            // The wizard leaves a Host that is already reached and trusted, so
            // it comes back here, to the new row, and not to a checklist.
            .sheet(isPresented: $isAddingHost) {
                NewHostWizardView(
                    catalog: store, discoveries: discoveries, dependencies: onboardingDependencies
                ) { member in
                    pointOut(member)
                }
            }
            .sheet(
                isPresented: $isScanningToPair,
                onDismiss: {
                    // The scan sheet's "Add Manually" fallback (camera denied
                    // or unsupported): present the form only once this sheet
                    // is fully gone, so the two sheets never overlap.
                    if manualFallbackRequested {
                        manualFallbackRequested = false
                        isAddingHost = true
                        return
                    }
                    navigateToPendingOnboardingHostIfNeeded()
                }
            ) {
                // A successful Pairing ends on Add Host's last step and comes
                // back here, to the new row (ADR 0057). A code with a Herdr
                // Endpoint lands on its one Server's page instead, whose
                // preflight proves its launcher answers.
                PairingScanView(
                    catalog: store, discoveries: discoveries, dependencies: onboardingDependencies
                ) { paired in
                    pendingOnboardingHostID = paired.id
                } onAdded: { member in
                    pointOut(member)
                } onAddManually: {
                    manualFallbackRequested = true
                }
            }
            .sheet(
                isPresented: $isShowingSetupGuide,
                onDismiss: {
                    switch pendingSetupGuideAction {
                    case .scanToPair: isScanningToPair = true
                    case .addManually: isAddingHost = true
                    case nil: break
                    }
                    pendingSetupGuideAction = nil
                }
            ) {
                NavigationStack {
                    HostSetupGuideView { action in
                        pendingSetupGuideAction = action
                        isShowingSetupGuide = false
                    } onClose: {
                        isShowingSetupGuide = false
                    }
                }
            }
            .sheet(item: $editingHost) { host in
                HostFormView(store: store, editing: host)
            }
            // A caller that keeps this view's identity across requests
            // still lands on the new one.
            .onChange(of: initialHostID) { _, id in
                let requested = Self.requestedPath(id, opensHostHelper: opensHostHelper, in: store)
                if !requested.isEmpty { path = requested }
            }
            .onChange(of: path.contains(.settings), initial: true) { _, isShown in
                settings?.onShownChange(isShown)
            }
            .onChange(of: store.hosts.map(\.id)) { _, records in
                // A Server turned off from its own page has no page left.
                path.removeAll { route in
                    if case .server(let id, _) = route { !records.contains(id) } else { false }
                }
                discoveries.retain(store.machines.map(\.id))
            }
            .onChange(of: canOrderHosts) { _, canOrder in
                if !canOrder, editMode.isEditing {
                    editMode = .inactive
                }
            }
            .onChange(of: path.isEmpty) { _, isAtRoot in
                if !isAtRoot, editMode.isEditing {
                    editMode = .inactive
                }
            }
            .task(id: reachedHosts) { await lookForServers() }
        }
        // Over whichever page is up: Host detail and a Server's page ask too.
        .modifier(HostRemovalAlerts(removal: removal))
        .task(id: store.hosts.map(\.id)) { await merge.refresh(dependencies: mergeDependencies) }
        .sheet(item: $reviewedMerge) { proposal in
            HostMergeSheet(
                proposal: proposal, isMerging: merge.isMerging,
                merge: {
                    Task {
                        if await merge.merge(proposal, dependencies: mergeDependencies) { reviewedMerge = nil }
                    }
                },
                notNow: {
                    merge.dismiss(proposal)
                    reviewedMerge = nil
                },
                cancel: { reviewedMerge = nil })
        }
        .alert(
            String(localized: "Merge Failed"),
            isPresented: Binding(
                get: { merge.errorMessage != nil },
                set: { if !$0 { merge.dismissError() } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(merge.errorMessage ?? "")
        }
        .modifier(HostUpdatesSheet(store: updates, request: $updatesRequest))
        .sshCertificateRenewalSheets(controller: certRenewal)
        .alert(
            String(localized: "Certificate Renewal Failed"),
            isPresented: Binding(
                get: { certRenewal.errorMessage != nil },
                set: { if !$0 { certRenewal.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(certRenewal.errorMessage ?? "")
        }
        // Covers Host detail too.
        .readableColumn()
    }

    private var isReordering: Bool {
        editMode.isEditing
    }

    private var canOrderHosts: Bool {
        !store.isCatalogUnavailable && store.machines.count > 1
    }

    private var sortOrderBinding: Binding<HostSortOrder> {
        Binding(
            get: { store.sortOrder },
            set: { next in
                withAnimation(reduceMotion ? nil : .snappy) {
                    store.setSortOrder(next)
                }
            }
        )
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: sortOrderBinding) {
                ForEach(HostSortOrder.allCases) { @Sendable order in
                    Text(order.title).tag(order)
                }
            }
            .pickerStyle(.inline)
            Section {
                Button("Reorder Hosts", systemImage: "line.3.horizontal") {
                    withAnimation(reduceMotion ? nil : .snappy) {
                        editMode = .active
                    }
                }
                .accessibilityIdentifier("hosts.sort.reorder")
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 14, weight: .medium))
        }
        .accessibilityLabel("Sort Hosts")
        .accessibilityIdentifier("hosts.sort.menu")
        .accessibilityValue(store.sortOrder.title)
    }

    private var hostList: some View {
        List {
            if isReordering {
                Section {
                    ForEach(entries) { @Sendable entry in
                        MainActorContent { reorderingRow(for: entry) }
                    }
                    .onMove { source, destination in
                        store.moveMachines(fromOffsets: source, toOffset: destination)
                    }
                } footer: {
                    Text("Drag Hosts to set their order across Heeler.")
                }
            } else {
                if !unreadableKindCatalogMessages.isEmpty {
                    Section {
                        ForEach(unreadableKindCatalogMessages, id: \.self) { message in
                            Label {
                                Text(message)
                                    .font(.footnote)
                            } icon: {
                                Image(systemName: "externaldrive.badge.exclamationmark")
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
                updatesCard
                mergeCard
                ForEach(HostListEntry.grouped(entries)) { @Sendable section in
                    MainActorContent {
                        let isCollapsed = isCollapsed(section.group)
                        Section {
                            if !isCollapsed {
                                ForEach(section.entries) { @Sendable entry in
                                    MainActorContent { row(for: entry) }
                                }
                            }
                        } header: {
                            HostGroupHeader(
                                group: section.group, count: section.entries.count,
                                isCollapsed: isCollapsed
                            ) { toggle(section.group) }
                            .listRowInsets(
                                EdgeInsets(top: 6, leading: 0, bottom: 4, trailing: 0))
                        }
                    }
                }
            }
        }
        .environment(\.editMode, $editMode)
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .contentMargins(.top, 4, for: .scrollContent)
        .readableColumnPage()
        .modifier(
            HostSystemMetricsSampling(
                store: systemMetrics, targets: systemMetricsTargets, isAtRoot: path.isEmpty))
    }

    private func reorderingRow(for entry: HostListEntry) -> some View {
        let machine = entry.machine
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            HostStatusGlyph(tone: entry.presentation.tone, icon: machine.icon)
                .fixedSize()
            HostMachineRowContent(
                presentation: entry.presentation,
                showsTrailing: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 14))
        .listRowBackground(ListCard.fill)
        .deleteDisabled(true)
        .accessibilityIdentifier("hosts.reorder.row.\(entry.presentation.name)")
    }

    @ViewBuilder
    private func destination(for route: HostDetailDestination) -> some View {
        switch route {
        case .host(let member, let isRequested):
            HostMachineDetailView(
                catalog: store, member: member, discoveries: discoveries, removal: removal,
                dependencies: onboardingDependencies, console: consoleLink)
                .modifier(ReturnToOrigin(origin: isRequested ? origin : nil))
        case .server(let id, let opensHostHelper):
            if let host = store.hosts.first(where: { $0.id == id }) {
                // Keyed by the record's id: onboarding restarts itself for a
                // Host edited underneath.
                HostOnboardingView(
                    host: host,
                    catalog: store,
                    usage: usageStore?(id),
                    openUsage: openUsage.map { open in { open(id) } },
                    connectionStatus: connectionStatuses[id],
                    syncIssue: syncIssues[id],
                    coreEnvironmentNotice: coreEnvironmentNotices[id],
                    harnessEdits: harnessEdits,
                    isManualReconnectInFlight: manualReconnectInFlightHostIDs.contains(id),
                    retryConnection: retryAction(for: id),
                    opensHostHelper: opensHostHelper,
                    dependencies: onboardingDependencies)
                    .id(id)
            } else {
                ContentUnavailableView("Host removed", systemImage: "server.rack")
            }
        case .settings:
            settings?.page()
        }
    }

    /// Where a request for one catalog record lands: the Server's own page
    /// over its Host's detail, or Host detail alone for the record of a Host
    /// with no Server on. A Server's page says nothing of the connection and
    /// has no switch, so its Host is always the page behind it (ADR 0058).
    /// `isRequested` marks a page opened from elsewhere, whose Host detail
    /// goes back there.
    private static func requestedPath(
        _ id: Host.ID?, opensHostHelper: Bool, in store: HostStore, isRequested: Bool = true
    ) -> [HostDetailDestination] {
        guard let id, let record = store.hosts.first(where: { $0.id == id }) else { return [] }
        let host = HostDetailDestination.host(id, isRequested: isRequested)
        guard record.serverKind.isConfirmed else { return [host] }
        return [host, .server(id, opensHostHelper: opensHostHelper)]
    }

    /// The Console's connections, as Host detail reads them.
    private var consoleLink: HostConsoleLink {
        var link = HostConsoleLink(
            statuses: connectionStatuses,
            standingFailures: standingFailures,
            routeIDs: routeIDs,
            syncIssues: syncIssues,
            manualReconnects: manualReconnectInFlightHostIDs,
            reconnect: reconnectHost,
            retry: retryConnection)
        if let stopConnecting {
            link.stopConnecting = { (machine: HostMachine) async in
                for server in machine.servers {
                    await stopConnecting(server.id)
                }
            }
        }
        return link
    }

    private var entries: [HostListEntry] {
        let updates = updates?.snapshot
        let readings = systemMetrics?.readings ?? [:]
        return store.machines.map { machine in
            HostListEntry(
                machine: machine,
                presentation: HostMachineRowPresentation(
                    machine: machine,
                    statuses: connectionStatuses,
                    standingFailures: standingFailures,
                    latencies: latencies,
                    systemMetrics: readings,
                    syncIssues: syncIssues,
                    canRetry: retryConnection != nil),
                unseen: discoveries.unseen(on: machine).map(\.key.badgeLabel),
                updateTag: updates?.tag(for: machine.id))
        }
    }

    private var systemMetricsTargets: [HostMachine.ID: Host.ID] {
        guard systemMetrics != nil else { return [:] }
        return HostSystemMetricsStore.targets(in: store.machines, statuses: connectionStatuses)
    }

    /// Returns the Host's actionable certificate issue when its stored certificate
    /// is expired, missing, or corrupt and can be renewed directly from the row.
    private func actionableCertificateIssue(
        for machine: HostMachine
    ) -> ActionableSSHCertificateIssue? {
        certProfileStore.actionableIssue(for: machine)
    }

    @ViewBuilder
    private var mergeCard: some View {
        if let proposal = merge.proposal {
            Section {
                HostMergeCard(
                    proposal: proposal, review: { reviewedMerge = proposal },
                    notNow: { merge.dismiss(proposal) }
                )
                .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 14))
                .listRowBackground(ListCard.fill)
            }
        }
    }

    /// Over the groups: the updates the Hosts wait on, and one button for all
    /// of them (ADR 0048). Gone once every Host is up to date.
    @ViewBuilder
    private var updatesCard: some View {
        if let updates, let card = updates.snapshot.card {
            Section {
                HostUpdatesCard(card: card, updateAll: { updates.updateAll() }, open: { updatesRequest = HostUpdatesRequest() })
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 14))
                    .listRowBackground(ListCard.fill)
            }
        }
    }

    /// The Hosts the Console has a connection to. A look for new Servers goes
    /// only to these: it never waits on a machine that is away.
    private var reachedHosts: Set<HostMachine.ID> {
        Set(
            store.machines.filter { machine in
                machine.servers.contains { connectionStatuses[$0.id] == .connected }
            }.map(\.id))
    }

    /// Looks at each reached Host that is due, one at a time, for Servers that
    /// turned up since. It never asks about a key: a Host that would need that
    /// waits for the user to open it.
    private func lookForServers() async {
        let scanner = HostServerScanner(dependencies: onboardingDependencies)
        let reached = reachedHosts
        for machine in store.machines where reached.contains(machine.id) && discoveries.isDue(machine.id) {
            guard !Task.isCancelled else { return }
            discoveries.noteAttempt(at: machine.id)
            if let scan = await scanner.look(at: machine.representative, asksToTrust: false) {
                discoveries.note(scan, on: machine.id)
            }
        }
    }

    /// Lights the row of the Host the wizard just added, unfolding its group.
    private func pointOut(_ member: Host.ID) {
        if let entry = entries.first(where: { $0.machine.contains(member) }) {
            collapsedGroups.remove(entry.presentation.group)
        }
        newlyAddedHost = member
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard newlyAddedHost == member else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.6)) { newlyAddedHost = nil }
        }
    }

    private func isCollapsed(_ group: HostHealthGroup) -> Bool {
        collapsedGroups.contains(group)
    }

    private func toggle(_ group: HostHealthGroup) {
        withAnimation(reduceMotion ? nil : .snappy) {
            if !collapsedGroups.insert(group).inserted { collapsedGroups.remove(group) }
        }
        HostHealthGroup.save(collapsedGroups, in: .standard)
    }

    @ViewBuilder
    private func row(for entry: HostListEntry) -> some View {
        let machine = entry.machine
        let records = machine.members.map(\.id)
        let stopped = entry.presentation.servers.filter(\.offersRetry)
        let certIssue = stopped.isEmpty ? nil : actionableCertificateIssue(for: machine)
        let rowSourceID = "hosts.row.\(machine.representative.id.uuidString)"
        let isRetrying =
            certRenewal.renewingSourceID == rowSourceID
            || (!stopped.isEmpty
                && stopped.allSatisfy { $0.isDialing || manualReconnectInFlightHostIDs.contains($0.id) })
        // Removal can wait on the Host for a few seconds; the row stays put
        // but inert meanwhile.
        let isRemoving = records.allSatisfy { removalDependencies.inFlight.contains($0) }
        let chips = HostServerChips(servers: entry.presentation.servers, unseen: entry.unseen)
        // Every row is a link, so each one gets the chevron, press highlight
        // and pointer hover; a borderless Retry keeps its own target in it,
        // and VoiceOver offers it as one of the row's actions.
        NavigationLink(value: HostDetailDestination.host(machine.representative.id)) {
            HStack(alignment: .center, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    HostStatusGlyph(tone: entry.presentation.tone, icon: machine.icon)
                        .fixedSize()
                    HostMachineRowContent(
                        presentation: entry.presentation, unseen: entry.unseen,
                        updateTag: entry.updateTag, showsTrailing: !isRemoving && stopped.isEmpty,
                        subtitleOverride: certIssue?.headline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if isRemoving {
                    ProgressView()
                        .controlSize(.small)
                        .fixedSize()
                        .accessibilityHidden(true)
                } else if !stopped.isEmpty {
                    if let certIssue {
                        SSHCertificateRenewDiscButton(
                            isBusy: isRetrying,
                            accessibilityLabelText: certIssue.buttonTitle(isBusy: false)
                        ) {
                            retry(stopped.map(\.id), machine: machine, sourceID: rowSourceID)
                        }
                        .fixedSize()
                    } else {
                        HostRetryButton(isBusy: isRetrying, accessibilityLabelText: String(localized: "Retry")) {
                            retry(stopped.map(\.id), machine: machine, sourceID: rowSourceID)
                        }
                        .fixedSize()
                    }
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 14))
        .disabled(isRemoving)
        .accessibilityValue(
            isRemoving ? Text("Removing") : isRetrying ? Text("Connecting") : Text(chips.spokenSummary))
        .accessibilityIdentifier("hosts.list.row.\(entry.presentation.name)")
        .listRowBackground(HostRowBackground(isLit: newlyAddedHost.map(machine.contains) == true))
        // Every removal asks first. No `.destructive` role: List would
        // animate the row out while the confirmation is still up.
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            if !isRemoving {
                Button {
                    removal.requestRemoval(records, dependencies: removalDependencies)
                } label: {
                    Label("Remove", systemImage: "trash")
                }
                .tint(.red)
            }
        }
        .contextMenu {
            Group {
                Button("Edit", systemImage: "pencil") { editingHost = machine.formRecord }
                Button("Remove Host", systemImage: "trash", role: .destructive) {
                    removal.requestRemoval(records, dependencies: removalDependencies)
                }
            }
            .disabled(isRemoving)
        }
    }

    /// Dials every Server of a Host that stopped — or renews its SSH certificate
    /// directly when the assigned Certificate Profile's certificate is expired or missing.
    private func retry(_ records: [Host.ID], machine: HostMachine, sourceID: String? = nil) {
        if let certIssue = actionableCertificateIssue(for: machine) {
            certRenewal.startRenewal(for: certIssue.profile, sourceID: sourceID)
            return
        }
        guard let retryConnection else { return }
        Task {
            await withTaskGroup(of: Void.self) { group in
                for record in records {
                    group.addTask { await retryConnection(record) }
                }
            }
        }
    }

    private func navigateToPendingOnboardingHostIfNeeded() {
        guard let id = pendingOnboardingHostID else { return }
        pendingOnboardingHostID = nil
        path += Self.requestedPath(id, opensHostHelper: false, in: store, isRequested: false)
    }

    private var unreadableKindCatalogMessages: [String] {
        var messages: [String] = []
        if store.coreCatalogLoadError != nil {
            messages.append(
                String(localized: "The saved Herdr Core Hosts could not be read. Their original data was preserved, and no Herdr Core Host can be added."))
        }
        if store.tmuxCatalogLoadError != nil {
            messages.append(
                String(localized: "The saved Tmux Hosts could not be read. Their original data was preserved, and no Tmux Host can be added."))
        }
        if store.rexCatalogLoadError != nil {
            messages.append(
                String(localized: "The saved Rex Hosts could not be read. Their original data was preserved, and no Rex Host can be added."))
        }
        return messages
    }

    private func retryAction(
        for id: Host.ID
    ) -> (@MainActor @Sendable () async -> Void)? {
        guard let retryConnection else { return nil }
        return { await retryConnection(id) }
    }

}

/// One page pushed from the Hosts list (ADR 0047).
enum HostDetailDestination: Hashable {
    /// Host detail, by one of the Host's catalog records. The page opened on
    /// request is marked in the route itself, not inferred from where it sits
    /// on the stack, so it knows where Back goes from its first render.
    case host(Host.ID, isRequested: Bool = false)
    /// One Server's page, by its record, over its Host's detail.
    /// `opensHostHelper` opens the Host Helper sheet over it on arrival.
    case server(Host.ID, opensHostHelper: Bool = false)
    /// Settings, where it has no tab of its own (ADR 0065).
    case settings
}

/// Settings as the Hosts list pushes it, when both GitHub and Usage take a
/// tab and Settings leaves the tab bar (ADR 0065).
struct HostListSettingsLink {
    /// The Settings page, without a navigation stack of its own.
    let page: @MainActor () -> AnyView
    /// Opens the list with Settings already pushed, as when Settings was the
    /// screen on show when it moved here.
    let isShownInitially: Bool
    /// Hears whether Settings is on the list's stack.
    let onShownChange: @MainActor (Bool) -> Void
}

/// The confirmation before a Host goes or a Server is turned off, and the
/// failure of either. A modifier of its own: joined to the list's chain, the
/// chain exceeds Xcode 26.6's type-checking limit.
private struct HostRemovalAlerts: ViewModifier {
    let removal: HostRemovalStore
    @Environment(\.hostRemovalDependencies) private var dependencies

    func body(content: Content) -> some View {
        content
            .alert(
                removal.pendingRequest?.title ?? String(localized: "Remove Host?"),
                isPresented: Binding(
                    get: { removal.pendingRequest != nil },
                    set: { if !$0 { removal.cancelRemoval() } }),
                presenting: removal.pendingRequest
            ) { request in
                Button(request.actionTitle, role: .destructive) {
                    let dependencies = dependencies
                    Task { await removal.confirmRemoval(request, dependencies: dependencies) }
                }
                Button("Cancel", role: .cancel) {
                    removal.cancelRemoval()
                }
            } message: { request in
                Text(request.message)
            }
            .alert(
                "Could Not Remove Host",
                isPresented: Binding(
                    get: { removal.errorMessage != nil },
                    set: { if !$0 { removal.dismissError() } })
            ) {
                Button("OK", role: .cancel) {
                    removal.dismissError()
                }
            } message: {
                Text(removal.errorMessage ?? "")
            }
    }
}

private struct HostSystemMetricsSampling: ViewModifier {
    let store: HostSystemMetricsStore?
    let targets: [HostMachine.ID: Host.ID]
    let isAtRoot: Bool
    @State private var isOnScreen = false
    @Environment(\.scenePhase) private var scenePhase

    private var isSampling: Bool { isOnScreen && isAtRoot && scenePhase == .active }

    func body(content: Content) -> some View {
        content
            .onAppear { isOnScreen = true }
            .onDisappear {
                isOnScreen = false
                store?.setSampling(false)
            }
            .onChange(of: targets, initial: true) { _, targets in store?.setTargets(targets) }
            .onChange(of: isSampling, initial: true) { _, isSampling in store?.setSampling(isSampling) }
    }
}

/// A Hosts list row's card, lit for a moment under a Host just added.
private struct HostRowBackground: View {
    let isLit: Bool

    var body: some View {
        ListCard.fill
            .overlay(Color.accentColor.opacity(isLit ? 0.22 : 0))
    }
}

/// The screen that opened a Host's detail from outside the Hosts list.
struct HostListOrigin {
    /// Names the destination, e.g. "Agents".
    let title: String
    let goBack: () -> Void
}

/// Swaps the back button for one that returns to `origin`, so opening a Host
/// from somewhere else and backing out lands where the user started.
private struct ReturnToOrigin: ViewModifier {
    let origin: HostListOrigin?
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    func body(content: Content) -> some View {
        if let origin {
            content
                .navigationBarBackButtonHidden(true)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(action: origin.goBack) {
                            // It leaves the tab, so on the iPad it names
                            // where to, as "< Agents"; iPhone back buttons
                            // are a bare chevron. Not a Label: the bar
                            // shows a Label's icon alone.
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.backward")
                                if horizontalSizeClass == .regular {
                                    Text(origin.title)
                                }
                            }
                        }
                        .accessibilityLabel("Back to \(origin.title)")
                    }
                }
        } else {
            content
        }
    }
}

/// The Hosts list's groups (#316), by what each Host needs from the user and
/// in that order: a stopped Host first, next to its Retry.
enum HostHealthGroup: Int, CaseIterable, Comparable {
    case cannotConnect
    case trying
    case connected
    /// Paused while the app is in the background, or retired.
    case notConnected

    var title: String {
        switch self {
        case .cannotConnect: String(localized: "Can't Connect")
        case .trying: String(localized: "Trying")
        case .connected: String(localized: "Connected")
        case .notConnected: String(localized: "Not Connected")
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    private static let collapsedKey = "host-list.collapsed-groups"

    static func collapsed(in defaults: UserDefaults) -> Set<Self> {
        Set((defaults.array(forKey: collapsedKey) as? [Int] ?? []).compactMap(Self.init(rawValue:)))
    }

    static func save(_ collapsed: Set<Self>, in defaults: UserDefaults) {
        defaults.set(collapsed.map(\.rawValue).sorted(), forKey: collapsedKey)
    }
}

/// One Host on the Hosts list, with how its row reads.
struct HostListEntry: Identifiable, Equatable {
    let machine: HostMachine
    let presentation: HostMachineRowPresentation
    /// Labels of the Servers found on the Host that the user has not been
    /// shown yet.
    var unseen: [String] = []
    /// What the Host's Plugin and Helper updates are up to, nil with none.
    var updateTag: HostUpdatesSnapshot.Tag?

    var id: HostMachine.ID { machine.id }

    struct Section: Identifiable, Equatable {
        let group: HostHealthGroup
        let entries: [HostListEntry]

        var id: HostHealthGroup { group }
    }

    /// Non-empty groups in `HostHealthGroup` order, catalog order within.
    static func grouped(_ entries: [HostListEntry]) -> [Section] {
        HostHealthGroup.allCases.compactMap { group in
            let members = entries.filter { $0.presentation.group == group }
            return members.isEmpty ? nil : Section(group: group, entries: members)
        }
    }
}

/// A group's header: its name and count, collapsing the group on tap.
private struct HostGroupHeader: View {
    let group: HostHealthGroup
    let count: Int
    let isCollapsed: Bool
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                Text(group.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.secondary)
                    .truncationMode(.tail)
                Text(count, format: .number)
                    .font(.footnote.weight(.medium).monospacedDigit())
                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .tertiaryLabel))
                    .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                    .frame(width: 12)
                    .fixedSize()
            }
            .lineLimit(1)
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .textCase(nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            count == 1
                ? String(localized: "\(group.title), 1 Host")
                : String(localized: "\(group.title), \(count) Hosts"))
        .accessibilityValue(isCollapsed ? "Collapsed" : "Expanded")
        .accessibilityHint(isCollapsed ? String(localized: "Shows these Hosts.") : String(localized: "Hides these Hosts."))
        .accessibilityAddTraits(.isHeader)
    }
}

/// How one Server that is on reads: its chip on the Hosts list, its row in
/// Host detail, and through `HostMachineRowPresentation` its Host's row. A
/// problem is named by its Summary alone; the Server's page, a tap away,
/// shows the whole Transport Error Presentation.
struct HostRowPresentation: Equatable {
    let group: HostHealthGroup
    let tone: HostConnectionTone
    /// Under the name: the address while connected and in sync, otherwise
    /// the state.
    let detail: String
    /// A stopped Host's reason reads in red.
    let isProblem: Bool
    /// Latency while connected.
    let trailing: String?
    let offersRetry: Bool
    /// The user's own retry is dialing: the row stays in Can't Connect with
    /// its button busy, rather than jumping away under the finger.
    let isDialing: Bool

    init(
        host: Host,
        status: EventsSessionStatus?,
        standingFailure: TransportError?,
        latency: Duration?,
        syncIssue: String? = nil,
        canRetry: Bool = true
    ) {
        let problem = HostConnectionDetailPresentation(
            host: host, status: status, standingFailure: standingFailure)
        let chip = HostConnectionPresentation(
            status: status, standingFailure: standingFailure, latency: latency)
        // Connected but out of sync wears the Console's "Sync issue" look;
        // the projection only reports a sync error while connected.
        let isOutOfSync = if case .connected = status { syncIssue != nil } else { false }
        tone = isOutOfSync ? .warning : problem?.tone ?? chip.tone
        isDialing = problem?.isDialing ?? false
        trailing = if case .connected = status { chip.title } else { nil }
        switch status {
        case .failed:
            group = .cannotConnect
            detail = problem?.summary ?? chip.title
            isProblem = true
            offersRetry = canRetry
        case .connecting where problem != nil:
            group = .cannotConnect
            detail = problem?.summary ?? chip.title
            isProblem = false
            offersRetry = canRetry
        case .reconnecting:
            group = .trying
            detail = [problem?.summary, problem?.attempt].compactMap { $0 }.joined(separator: " · ")
            isProblem = false
            offersRetry = false
        case .connecting, nil:
            group = .trying
            detail = chip.title
            isProblem = false
            offersRetry = false
        case .connected:
            group = .connected
            var address = host.connectionSummary
            if let endpoint = host.herdrEndpoint {
                if !endpoint.session.isEmpty {
                    address += " · " + String(localized: "session \(endpoint.session)")
                }
            } else if host.serverKind == .tmux {
                if host.tmuxSocketName != TmuxSocketName.defaultName {
                    address += " · " + String(localized: "socket \(host.tmuxSocketName)")
                }
            } else if case .namedSession(let session) = host.socketLocation {
                address += " · " + String(localized: "session \(session)")
            }
            // The reason itself is in Host detail, a tap away.
            detail = isOutOfSync ? String(localized: "Sync issue") : address
            isProblem = false
            offersRetry = false
        case .suspended, .ended:
            group = .notConnected
            detail = chip.title
            isProblem = false
            offersRetry = false
        }
    }
}

/// Retry on a stopped Host's row: the same Reconnect Request as Host
/// detail's button, busy while it dials.
private struct HostRetryButton: View {
    let isBusy: Bool
    var accessibilityLabelText: String = String(localized: "Retry")
    let action: () -> Void

    /// The disc grows with the glyph, which follows Dynamic Type.
    @ScaledMetric(relativeTo: .footnote) private var discSize: CGFloat = 28

    var body: some View {
        // Inert while busy but still hit: a tap on the spinner must not fall
        // through to the row's link and open the Host.
        Button { if !isBusy { action() } } label: {
            // Hidden, not removed, while busy: the button keeps its size.
            // Small and light: a stopped Host's reason is the row's point,
            // and three prominent buttons in a row shout over it.
            Image(systemName: "arrow.clockwise")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Self.glyph)
                .opacity(isBusy ? 0 : 1)
                .overlay {
                    if isBusy { ProgressView().controlSize(.small) }
                }
                .frame(width: discSize, height: discSize)
                .background(Self.disc, in: Circle())
                .frame(width: max(44, discSize), height: max(44, discSize))
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(accessibilityLabelText)
        // The row says "Connecting" instead of offering an action that
        // would do nothing.
        .accessibilityHidden(isBusy)
    }

    // On the light card the dark palette's pairing reads as disabled: the
    // disc is too heavy and the glyph too faint on it. Light mode lightens
    // the disc and darkens the glyph.
    private static let glyph = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark ? .secondaryLabel : UIColor.label.withAlphaComponent(0.6)
    })
    private static let disc = Color(uiColor: UIColor {
        $0.userInterfaceStyle == .dark ? .tertiarySystemFill : .quaternarySystemFill
    })
}

/// A Host's connection state in a word or two: a connected Host's latency,
/// or the state `HostRowPresentation` falls back on when there is no
#Preview {
    HostListView(store: HostStore(secrets: PreviewSecretStore()))
}

/// Keeps previews out of the real Keychain.
private final class PreviewSecretStore: SecretStore {
    func read(account: String) throws -> Data? { nil }
    func readAll() throws -> [String: Data] { [:] }
    func write(_ secret: Data, account: String) throws {}
    func removeSecret(account: String) throws {}
}
