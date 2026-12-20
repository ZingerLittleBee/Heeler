import SwiftUI
import HeelerCore
import HeelerTransport
import HeelerDomain

/// One Server's page (#14, ADR 0047): the preflight checklist with fix-it
/// hints, plus the TOFU fingerprint confirmation. Checks run automatically
/// on arrival; the goal is zero to green checkmarks without desktop docs.
/// The connection, its routes and the switch that keeps the Server in
/// Heeler are its Host's, on Host detail behind this page (ADR 0058).
struct HostOnboardingView: View {
    /// The catalog's copy of this Host. Onboarding restarts for it when it
    /// changes (see `adopt`).
    let host: Host
    /// The Host catalog: the Host this Server is on, and its other records.
    let catalog: HostStore
    let usage: AgentUsageStore?
    /// Shows this Host on the Usage tab; nil where the Host detail stands
    /// outside the Console.
    let openUsage: (() -> Void)?
    /// The Console's connection to this Server, which the checks follow.
    let connectionStatus: EventsSessionStatus?
    /// Why this connected Host's Agents could not be synced.
    let syncIssue: String?
    /// The variables the connected core inherited, on a herdr-core Host.
    let coreEnvironmentNotice: HerdrCoreEnvironmentNotice?
    /// The Console, for the harness edits this device applied on this Host.
    let harnessEdits: ConsoleStore?
    /// True while Console is serving a Reconnect press for this Server (the
    /// retry call plus the 1.2 s visual-feedback hold). Distinct from
    /// `EventsSessionStatus.reconnecting`.
    let isManualReconnectInFlight: Bool
    /// Dials this Server again once its checks pass. The page has no button
    /// for it: Reconnect is the Host's.
    let retryConnection: (@MainActor @Sendable () async -> Void)?
    private let dependencies: HostOnboardingDependencies
    @State private var store: HostOnboardingStore
    /// Set by a route change until its first checks finish, which then ask
    /// about a changed key at once: the edit may now reach another machine.
    @State private var offersHostKeyReplacement = false
    @State private var isConfirmingHostKeyReplacement = false
    @State private var sessionSelectionError: String?
    /// A passing preflight not yet acted on: it may restart the Console's
    /// connection once (see `HostOnboardingConsoleRecovery`).
    @State private var isConsoleRecoveryArmed = false
    @State private var isShowingPluginNotice = false
    @State private var isShowingHostHelper = false
    /// Asked for by whoever opened this page, until the Helper sheet first shows.
    @State private var opensHostHelperOnArrival: Bool
    @State private var profileStore = SSHCertificateProfileStore.shared
    @State private var certRenewal = SSHCertificateRenewalController()

    init(
        host: Host,
        catalog: HostStore,
        usage: AgentUsageStore? = nil,
        openUsage: (() -> Void)? = nil,
        connectionStatus: EventsSessionStatus? = nil,
        syncIssue: String? = nil,
        coreEnvironmentNotice: HerdrCoreEnvironmentNotice? = nil,
        harnessEdits: ConsoleStore? = nil,
        isManualReconnectInFlight: Bool = false,
        retryConnection: (@MainActor @Sendable () async -> Void)? = nil,
        opensHostHelper: Bool = false,
        dependencies: HostOnboardingDependencies = HostOnboardingDependencies()
    ) {
        self.host = host
        self.catalog = catalog
        self.usage = usage
        self.openUsage = openUsage
        self.connectionStatus = connectionStatus
        self.syncIssue = syncIssue
        self.coreEnvironmentNotice = coreEnvironmentNotice
        self.harnessEdits = harnessEdits
        self.isManualReconnectInFlight = isManualReconnectInFlight
        self.retryConnection = retryConnection
        self.dependencies = dependencies
        _store = State(initialValue: Self.makeStore(host, dependencies))
        _opensHostHelperOnArrival = State(initialValue: opensHostHelper)
    }

    static func makeStore(
        _ host: Host, _ dependencies: HostOnboardingDependencies
    ) -> HostOnboardingStore {
        HostOnboardingStore(
            host: host,
            connector: dependencies.connector,
            knownHosts: dependencies.knownHosts,
            credentials: dependencies.credentials,
            hostHelperDidChange: dependencies.hostHelperDidChange,
            harnessEdits: dependencies.harnessEdits,
            noteTmuxPaths: dependencies.noteTmuxPaths,
            notePlugin: dependencies.notePlugin,
            invalidatePluginCache: dependencies.invalidatePluginCache,
            noteRexSocket: dependencies.noteRexSocket,
            borrowHostHelperConnection: dependencies.borrowHostHelperConnection)
    }

    /// The page with its sheets, outside `page`'s modifier chain, which
    /// stays under Xcode 26.6's type-checking limit.
    var body: some View {
        page
            .onChange(of: host) { _, updated in
                adopt(updated)
            }
            .onChange(of: store.phase) { _, phase in
                guard phase == .finished, offersHostKeyReplacement else { return }
                offersHostKeyReplacement = false
                isConfirmingHostKeyReplacement = store.pendingHostKeyReplacement != nil
            }
            .sheet(isPresented: $isShowingHostHelper) {
                if let helper = store.hostHelper { HostHelperSheet(store: helper) }
            }
            .modifier(
                HostHelperOnArrival(
                    isReady: store.hostHelper != nil, isRequested: $opensHostHelperOnArrival,
                    isShowing: $isShowingHostHelper))
            .sshCertificateRenewalSheets(controller: certRenewal)
            .onChange(of: profileStore.revision) { _, _ in
                if store.report?.isCertificateFailure == true, store.phase != .running {
                    Task { await store.runChecks() }
                }
            }
    }

    /// Restarts onboarding for a changed Host: a selected session, or an edit
    /// made in Host detail.
    private func adopt(_ updated: Host) {
        guard updated != store.host else { return }
        offersHostKeyReplacement = updated.routes != store.host.routes
        store = Self.makeStore(updated, dependencies)
        isConfirmingHostKeyReplacement = false
        sessionSelectionError = nil
        isConsoleRecoveryArmed = false
        isShowingPluginNotice = false
        isShowingHostHelper = false
    }

    private var listPage: some View {
        List {
            syncIssueSection

            if let replacement = store.pendingHostKeyReplacement {
                HostKeyReplacementSection(replacement: replacement) {
                    isConfirmingHostKeyReplacement = true
                }
            }

            integrationSection

            preflightSection
            if let console = harnessEdits, store.host.serverKind == .rex {
                rexFeatures(console)
            }
            HerdrCoreStartSection(store: store)
            if let coreEnvironmentNotice {
                HerdrCoreEnvironmentSection(notice: coreEnvironmentNotice, serverKind: store.host.serverKind)
            }
            if let harnessEdits {
                HarnessConfigEditsSection(console: harnessEdits, hostID: store.host.id)
                if store.host.serverKind == .tmux, harnessEdits.hostStatuses[store.host.id] == .connected {
                    ClaudeCodeHooksSection(flow: harnessEdits.claudeCodeHooksFlow(on: store.host.id))
                }
                if store.host.serverKind == .herdrTUI, harnessEdits.hostStatuses[store.host.id] == .connected {
                    ClaudeCodeHooksSection(flow: harnessEdits.claudeAnswerHooksFlow(on: store.host.id))
                }
            }

            if let usage, store.host.serverKind.hasHostIntegrations {
                AgentUsageSection(
                    hostID: store.host.id, hostName: store.host.displayName, store: usage,
                    openUsage: openUsage)
            }

            availableSessionsSection

            overlaySignInSection
        }
        .readableColumnPage()
        .refreshable {
            if let usage { await usage.pullToRefresh() }
        }
        .navigationTitle(store.host.serverKey?.label ?? store.host.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .pluginNoticeSheet(
            pluginPresentation.notice, isPresented: $isShowingPluginNotice,
            actionState: store.pluginAction,
            runAction: { action in Task { await store.runPluginAction(action) } },
            runChecks: { Task { await store.runChecks() } })
        .alert(
            "Trust this Host?",
            isPresented: fingerprintAlertPresented,
            presenting: store.pendingFingerprint
        ) { _ in
            Button("Trust") { store.confirmFingerprint(trusted: true) }
            Button("Don't Trust", role: .cancel) { store.confirmFingerprint(trusted: false) }
        } message: { candidate in
            Text(
                String(localized: "First connection to \(candidate.host):\(String(candidate.port)).\n\nKey fingerprint:\n\(candidate.fingerprint.displayString)\n\nVerify it matches the Host's key before trusting."))
        }
        // Also opens on its own after a route edit.
        .hostKeyReplacementAlert(store.pendingHostKeyReplacement, isPresented: $isConfirmingHostKeyReplacement) {
            // One Host presents one key, whichever of its Servers is asked.
            let siblings = hostMachine?.members.map(\.id).filter { $0 != store.host.id } ?? []
            Task { await store.trustPresentedHostKey(sharedWith: siblings) }
        }
        .alert(
            "Could Not Select Session",
            isPresented: sessionSelectionErrorPresented
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(sessionSelectionError ?? "")
        }
    }

    /// The page and what follows its checks, in a chain of their own: joined to
    /// `listPage`'s, the chain exceeded Xcode 26.6's type-checking limit.
    private var page: some View {
        listPage
        // A new store, after `adopt`, cancels the old one's checks.
        .task(id: ObjectIdentifier(store)) {
            if store.phase == .idle {
                await store.runChecks()
            }
        }
        .onChange(of: store.report) { _, report in
            handleReportChange(report)
        }
        .onChange(of: consoleRecoveryInput) { _, input in
            switch HostOnboardingConsoleRecovery.action(for: input) {
            case .wait:
                break
            case .disarm:
                isConsoleRecoveryArmed = false
            case .retry:
                isConsoleRecoveryArmed = false
                retry()
            }
        }
        .onChange(of: store.coreStart) { _, coreStart in
            let action = HostOnboardingCoreFollow.action(
                afterCoreStart: coreStart, reportPassed: store.report == .allPassed, status: connectionStatus)
            if action == .wakeConsole { retry() }
        }
        // The reading, not the status: every backoff would otherwise count.
        .onChange(of: HostOnboardingCoreFollow.reading(connectionStatus)) { _, reading in
            let action = HostOnboardingCoreFollow.action(
                afterConsoleReads: reading, serverKind: store.host.serverKind, phase: store.phase,
                coreStart: store.tmuxStart == .running ? .running : store.coreStart,
                reportPassed: store.report == .allPassed,
                offersStart: store.coreStartOffer != nil || store.isWaitingForTmuxServer)
            if action == .runChecks { Task { await store.runChecks() } }
        }
    }

    @ViewBuilder
    private func rexFeatures(_ console: ConsoleStore) -> some View {
        let capabilities = console.capabilities(for: store.host)
        Section("Available on This Rex Server") {
            if let kernel = console.hostCoreKernels[store.host.id] {
                LabeledContent("Host System", value: kernel == HerdrCoreLocator.macOSKernel ? "macOS" : kernel)
                if let revision = capabilities.rexAPIRevision {
                    LabeledContent("Negotiated API Revision", value: String(revision))
                }
                if capabilities.startsAgents {
                    Text("New Agent can use a Workspace, a launch preset or a new Git worktree.")
                }
                if capabilities.readsProjects {
                    Text("Open Files and Changes from an Agent. Open Skills from its keyboard.")
                }
                let names = ChatProgram.allCases.filter {
                    capabilities.offersChat(for: $0) && !capabilities.readOnlyChatPrograms.contains($0)
                }
                    .compactMap { SupportedAgentKind(rawValue: $0.rawValue)?.displayName }
                if !names.isEmpty {
                    LabeledContent("Native Chat", value: names.formatted(.list(type: .and)))
                }
                let readOnly = ChatProgram.allCases.filter(capabilities.readOnlyChatPrograms.contains)
                    .compactMap { SupportedAgentKind(rawValue: $0.rawValue)?.displayName }
                if !readOnly.isEmpty {
                    LabeledContent("Read-Only Chat", value: readOnly.formatted(.list(type: .and)))
                }
                Text("Use the terminal for other programs and unverified prompts. Manage splits and move blocks in Rex on the Host.")
                    .foregroundStyle(.secondary)
                if RexBannerRecipient.isSupported(on: store.host, kernel: kernel) {
                    Text("To see Agent banners while Heeler is open, use Settings → Notifications.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Connect to see the actions and Chat programs available on this Host.")
            }
        }
        .accessibilityIdentifier("hosts.rex.features")
    }

    private var assignedCertificateProfile: SSHCertificateProfile? {
        let _ = profileStore.revision
        return profileStore.assignedProfile(for: store.host)
    }

    private var showsCertificatePreflightRow: Bool {
        assignedCertificateProfile != nil || store.report?.isCertificateFailure == true
    }

    private var certificateCheckTitle: String {
        if let profile = assignedCertificateProfile {
            return String(localized: "\(profile.displayName) certificate")
        }
        return String(localized: "SSH certificate")
    }

    private var certificateCheckStatus: PreflightCheckStatus? {
        guard let report = store.report else { return nil }
        if report.isCertificateFailure {
            return .failed(hint: report.failureHint ?? "")
        }
        return .passed
    }

    /// The checklist of a Host whose kind is confirmed, over the version the
    /// Server reported.
    private var preflightSection: some View {
        Section {
            if showsCertificatePreflightRow {
                PreflightCheckRow(
                    title: certificateCheckTitle,
                    status: certificateCheckStatus)
                if store.report?.isActionableCertificateFailure == true,
                   let profile = assignedCertificateProfile
                {
                    let hasCert = profileStore.cachedCertificate(for: profile.id) != nil
                    let title = SSHCertificateActionCopy.buttonTitle(
                        profile: profile, hasCertificate: hasCert, isBusy: certRenewal.isRenewing)
                    Button {
                        certRenewal.startRenewal(for: profile) { _, _ in
                            Task { await store.runChecks() }
                        }
                    } label: {
                        if certRenewal.isRenewing {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .controlSize(.small)
                                Text(title)
                            }
                        } else {
                            Text(title)
                        }
                    }
                    .disabled(certRenewal.isRenewing)
                    .accessibilityIdentifier("hosts.preflight.renewCertificate")
                }
            }
            ForEach(PreflightCheck.cases(for: store.host.serverKind), id: \.self) { @Sendable check in
                MainActorContent {
                    PreflightCheckRow(
                        title: check.title(for: store.host.serverKind), status: status(for: check))
                }
            }
        } header: {
            preflightHeader
        } footer: {
            if let error = certRenewal.errorMessage {
                Text(error)
                    .foregroundStyle(.errorInk)
            }
            if let info = store.serverInfo, store.host.serverKind == .herdrTUI {
                // The notice is advisory and the checks still pass: a Host
                // newer than this build is usable, just not fully known.
                Text(
                    info.exceedsGeneratedProtocol
                        ? String(localized: "Herdr \(info.version) · protocol \(info.protocolVersion) — newer than this app was built against, so features added after protocol \(HeelerSSHTransport.generatedProtocolVersion) may be unavailable.")
                        : String(localized: "Herdr \(info.version) · protocol \(info.protocolVersion)"))
            } else if store.serverKindSummary != store.host.serverKind.displayName {
                // A core's or tmux's version, once the checks have read it.
                Text(store.serverKindSummary)
                    .accessibilityIdentifier("hosts.detail.serverKind")
            }
        }
    }

    private var consoleRecoveryInput: HostOnboardingConsoleRecovery.Input {
        HostOnboardingConsoleRecovery.Input(
            isArmed: isConsoleRecoveryArmed,
            status: connectionStatus,
            isManualReconnectInFlight: isManualReconnectInFlight)
    }

    /// The Host this Server is on.
    private var hostMachine: HostMachine? {
        catalog.machine(containing: store.host.id)
    }

    /// Why this connected Server's Agents could not be synced. It is still
    /// connected: the Console's orange, not a failure's red.
    @ViewBuilder
    private var syncIssueSection: some View {
        if case .connected = connectionStatus, let syncIssue {
            Section {
                Label {
                    Text(syncIssue)
                        .font(.subheadline)
                } icon: {
                    Image(systemName: "arrow.trianglehead.2.clockwise")
                        .foregroundStyle(HostConnectionTone.warning.tint)
                }
                .accessibilityIdentifier("hosts.detail.syncIssue")
            }
        }
    }

    /// What Heeler installed for this Server on the Host, and where a paired
    /// herdr lives. Nothing for a Server with none of them.
    @ViewBuilder
    private var integrationSection: some View {
        let showsPlugin = store.host.serverKind == .herdrTUI
        if showsPlugin || store.hostHelper != nil || store.host.herdrEndpoint != nil {
            Section {
                herdrEndpointRows
                if showsPlugin { pluginRow }
                if let helper = store.hostHelper { hostHelperRow(helper) }
            }
        }
    }

    /// Presentation tracks the pending candidate; dismissal is decided by
    /// the buttons (or the store's own timeout), never by the binding, so a
    /// dismiss-then-answer race cannot double-resolve the decision.
    private var fingerprintAlertPresented: Binding<Bool> {
        Binding(
            get: { store.pendingFingerprint != nil },
            set: { _ in })
    }

    /// Out of the body's modifier chain: inline, this closure exceeded
    /// Xcode 26.6's type-checking limit for the whole body.
    private var sessionSelectionErrorPresented: Binding<Bool> {
        Binding(
            get: { sessionSelectionError != nil },
            set: { isPresented in
                if !isPresented { sessionSelectionError = nil }
            })
    }

    /// Where a Pairing Code v2 Host's herdr lives; nothing for other Hosts.
    @ViewBuilder
    private var herdrEndpointRows: some View {
        if let herdrEndpoint = store.host.herdrEndpoint {
            LabeledContent("Herdr Socket", value: herdrEndpoint.socketPath)
            LabeledContent("Herdr Launcher", value: herdrEndpoint.executablePath)
        }
    }

    private func handleReportChange(_ report: PreflightReport?) {
        isConsoleRecoveryArmed = report == .allPassed
        let action = HostOnboardingCoreFollow.action(
            afterTmuxChecks: report == .allPassed,
            isWaitingForServer: store.isWaitingForTmuxServer,
            serverKind: store.host.serverKind,
            status: connectionStatus)
        if action == .wakeConsole { retry() }
    }

    private func retry() {
        guard !isManualReconnectInFlight, let retryConnection else { return }
        Task { @MainActor in
            await retryConnection()
        }
    }

    private func status(for check: PreflightCheck) -> PreflightCheckStatus? {
        if store.report?.isCertificateFailure == true {
            return .blocked
        }
        return store.report?[check]
    }

    /// Preflight, with Run Checks Again (Cancel Checks while running) at
    /// its end: within reach, unlike a button below every check on a tall
    /// screen. Out of `body`, which stays under Xcode 26.6's type-checking
    /// limit.
    private var preflightHeader: some View {
        HStack {
            Text("Preflight")
            if store.phase == .running {
                ProgressView()
                    .controlSize(.mini)
                    .padding(.leading, 4)
            }
            Spacer()
            Group {
                if store.phase == .running {
                    Button("Cancel Checks", role: .cancel) {
                        store.cancelChecks()
                    }
                    .accessibilityHint("Stops connecting without waiting for the timeout")
                } else if store.report?.isActionableCertificateFailure != true {
                    Button("Run Checks Again") {
                        Task { await store.runChecks() }
                    }
                    .disabled(store.pluginAction == .running || store.coreStart == .running || store.tmuxStart == .running)
                }
            }
            .font(.subheadline)
            .textCase(nil)
        }
    }

    /// The overlay sign-in link, while a check is waiting on it.
    @ViewBuilder
    private var overlaySignInSection: some View {
        if let loginURL = store.overlayLoginURL {
            Section {
                Link(destination: loginURL) {
                    Label("Open Sign-In Link", systemImage: "person.badge.key")
                }
            } footer: {
                Text("Sign in to the overlay network in the browser, then run the checks again.")
            }
        }
    }

    private var pluginPresentation: HeelerPluginPresentation {
        store.pluginPresentation
    }

    /// The installed version. When the user has something to do on the Host
    /// (install, update, enable, or replace the plugin) the row carries an
    /// icon and opens the details.
    @ViewBuilder
    private var pluginRow: some View {
        let presentation = pluginPresentation
        if let notice = presentation.notice {
            Button {
                isShowingPluginNotice = true
            } label: {
                LabeledContent {
                    HStack(spacing: 6) {
                        Text(presentation.value)
                        if store.pluginAction == .running {
                            ProgressView()
                                .controlSize(.small)
                        } else if HeelerPluginPresentation.unattendedUpdate(
                            for: store.pluginStatus, on: store.host) != nil
                        {
                            // Nothing is wrong with what is installed.
                            HostUpdateMark()
                        } else {
                            PluginNoticeIcon(tone: notice.tone)
                        }
                    }
                } label: {
                    // Not the button tint: the row reads like its neighbors.
                    Text("Heeler Plugin")
                        .foregroundStyle(Color.primary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(notice.message)
            .accessibilityIdentifier("hosts.detail.plugin.version")
        } else {
            LabeledContent("Heeler Plugin", value: presentation.value)
                .accessibilityIdentifier("hosts.detail.plugin.version")
        }
    }

    private func hostHelperRow(_ helper: HostHelperStore) -> some View {
        Button {
            isShowingHostHelper = true
        } label: {
            LabeledContent {
                HStack(spacing: 6) {
                    Text(helper.rowValue)
                    if helper.running != nil {
                        ProgressView()
                            .controlSize(.small)
                    } else if helper.installAction == .update {
                        HostUpdateMark()
                    } else if helper.needsAttention {
                        PluginNoticeIcon(tone: .warning)
                    }
                }
            } label: {
                // Not the button tint: the row reads like its neighbors.
                Text("Host Helper")
                    .foregroundStyle(Color.primary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("hosts.detail.hostHelper")
    }

    @ViewBuilder
    private var availableSessionsSection: some View {
        if !store.availableSessions.isEmpty || store.sessionDiscoveryError != nil {
            Section {
                ForEach(store.availableSessions, id: \.name) { @Sendable session in
                    MainActorContent {
                        Button {
                            select(session)
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(session.name)
                                    Text(isOnElsewhere(session) ? "Already on" : session.isRunning ? "Running" : "Stopped")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if isSelected(session) {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        .disabled(
                            isSelected(session) || isOnElsewhere(session)
                                || (!session.isDefault && !session.isRunning))
                    }
                }
                if let error = store.sessionDiscoveryError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Available Sessions")
            } footer: {
                Text("Stopped named sessions must be started on the Host before selection.")
            }
        }
    }

    private func isSelected(_ session: HerdrSession) -> Bool {
        session.isDefault ? store.host.sessionName.isEmpty : store.host.sessionName == session.name
    }

    /// Whether the Host already has `session` on as a Server of its own, which
    /// this record must not become a second copy of (ADR 0047).
    private func isOnElsewhere(_ session: HerdrSession) -> Bool {
        var moved = store.host
        moved.sessionName = session.isDefault ? "" : session.name
        guard let server = moved.serverKey, let hostMachine else { return false }
        return hostMachine.members.contains { $0.id != store.host.id && $0.serverKey == server }
    }

    private func select(_ session: HerdrSession) {
        do {
            try store.selectSession(session, in: catalog)
        } catch {
            sessionSelectionError = String(localized: "The selected session could not be saved.")
        }
    }
}



private struct PreflightCheckRow: View {
    let title: String
    /// nil while no report exists yet (first run still in flight).
    let status: PreflightCheckStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                statusIcon
                Text(title)
            }
            if case .failed(let hint) = status {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch status {
        case .passed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        case .blocked:
            Image(systemName: "minus.circle")
                .foregroundStyle(.secondary)
        case nil:
            Image(systemName: "circle.dotted")
                .foregroundStyle(.secondary)
        }
    }
}

extension EnvironmentValues {
    /// Where Host detail preflights connect; see `HostOnboardingDependencies`.
    @Entry var hostOnboardingDependencies = HostOnboardingDependencies()
}

/// Shows the Host Helper sheet once, when the page was opened for it and its
/// Helper store exists; the store appears as the first checks start.
private struct HostHelperOnArrival: ViewModifier {
    let isReady: Bool
    @Binding var isRequested: Bool
    @Binding var isShowing: Bool

    func body(content: Content) -> some View {
        content.onChange(of: isReady, initial: true) { _, isReady in
            guard isReady, isRequested else { return }
            isRequested = false
            isShowing = true
        }
    }
}
