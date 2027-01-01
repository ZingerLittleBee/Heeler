import SwiftUI
import HeelerCore
import HeelerDomain
import HeelerTransport

struct RexEndpointDetailView: View {
    let host: Host
    let catalog: HostStore
    let removal: HostRemovalStore
    let link: HostConsoleLink
    let console: ConsoleStore?
    let usage: AgentUsageStore?
    let openUsage: (() -> Void)?

    @State private var store: HostOnboardingStore
    @State private var opensHostHelperOnArrival: Bool
    @State private var isShowingHostHelper = false
    @State private var isEditing = false
    @Environment(\.hostRemovalDependencies) private var removalDependencies

    init(
        host: Host,
        catalog: HostStore,
        removal: HostRemovalStore,
        link: HostConsoleLink,
        console: ConsoleStore?,
        usage: AgentUsageStore?,
        openUsage: (() -> Void)?,
        opensHostHelper: Bool,
        dependencies: HostOnboardingDependencies
    ) {
        self.host = host
        self.catalog = catalog
        self.removal = removal
        self.link = link
        self.console = console
        self.usage = usage
        self.openUsage = openUsage
        _store = State(initialValue: HostOnboardingView.makeStore(host, dependencies))
        _opensHostHelperOnArrival = State(initialValue: opensHostHelper)
    }

    var body: some View {
        List {
            HostRoutesSection(
                routes: host.routes,
                presentation: link.routes(of: machine),
                reconnect: action(link.reconnect),
                address: host.rexEndpoint?.authority)
            serverSection
            if let console, !isWindows {
                RexFeaturesSection(console: console, host: host)
                HarnessConfigEditsSection(console: console, hostID: host.id)
            }
            if let usage, !isWindows {
                AgentUsageSection(
                    hostID: host.id, hostName: host.displayName, store: usage, openUsage: openUsage)
            }
            Section {
                Button(machine.isOff ? "Turn On Host" : "Turn Off Host") {
                    try? catalog.setHostOff(!machine.isOff, forHostOf: host.id)
                }
                Button("Remove Host", role: .destructive) {
                    removal.requestRemoval(machine.members.map(\.id), dependencies: removalDependencies)
                }
                .accessibilityIdentifier("hosts.host.remove")
            }
        }
        .readableColumnPage()
        .refreshable {
            await usage?.pullToRefresh()
            await store.checkHostHelper()
        }
        .navigationTitle(machine.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { isEditing = true }
            }
        }
        .sheet(isPresented: $isEditing) {
            HostEditView(store: catalog, editing: machine.formRecord)
        }
        .sheet(isPresented: $isShowingHostHelper) {
            if let helper = store.hostHelper { HostHelperSheet(store: helper) }
        }
        .modifier(
            HostHelperOnArrival(
                isReady: store.hostHelper != nil, isRequested: $opensHostHelperOnArrival,
                isShowing: $isShowingHostHelper))
        .task(id: isConnected && !isWindows) {
            guard isConnected, !isWindows else { return }
            await store.checkHostHelper()
        }
    }

    private var machine: HostMachine {
        catalog.machine(containing: host.id) ?? HostMachine(id: HostMachine.Connection(host), members: [host])
    }

    private var isConnected: Bool { link.statuses[host.id] == .connected }

    private var isWindows: Bool { console?.hostCoreKernels[host.id] == HerdrCoreLocator.windowsKernel }

    private var serverSection: some View {
        let state = link.stateLine(of: host, found: nil)
        return Section {
            VStack(alignment: .leading, spacing: 2) {
                Text(ServerKind.rex.displayName)
                if let text = state.text {
                    Text(text)
                        .font(.subheadline)
                        .foregroundStyle(state.isProblem ? Color.errorInk : Color.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("hosts.host.rexServer")
            if let helper = store.hostHelper, !isWindows {
                HostHelperRow(helper: helper, isShowingSheet: $isShowingHostHelper)
            }
        } header: {
            Text("Server")
        } footer: {
            if let issue = link.syncIssues[host.id] {
                Text(issue)
            } else if state.isProblem, let failure = link.statuses[host.id]?.failure {
                Text(failure.presentation.recoverySuggestion ?? "")
            } else if isWindows {
                Text("On Windows, Chat, files, GitHub, Usage and push notifications need the machine added with its SSH login.")
            }
        }
    }

    private func action(
        _ run: (@MainActor @Sendable (HostMachine) async -> Void)?
    ) -> (@MainActor () -> Void)? {
        guard let run else { return nil }
        return { Task { await run(machine) } }
    }
}
