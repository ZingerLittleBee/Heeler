import SwiftUI
import HeelerCore
import HeelerDomain

/// Host detail (ADR 0047): the Servers found on a Host, each switched on or
/// off, then how the Host is reached. A Server that is on leads to its own
/// page; one that is off is only a switch. The connection is the Host's: its
/// Servers share one route, shown and reconnected here (ADR 0058).
struct HostMachineDetailView: View {
    let catalog: HostStore
    let discoveries: HostServerDiscoveryStore
    let removal: HostRemovalStore
    /// The Console's connections to the Host's Servers.
    let console: HostConsoleLink

    private let dependencies: HostOnboardingDependencies
    /// A record of the Host. Records come and go with its Servers, so the page
    /// moves to another before this one goes.
    @State private var anchor: Host.ID
    /// How the Host was reached when last seen: it finds the Host again once
    /// `anchor` is gone.
    @State private var connection: HostMachine.Connection?
    @State private var scanner: HostServerScanner
    /// What this visit's last look found.
    @State private var scan: HostServerScan?
    /// Counts the looks that reached the Host, each of which may bring its
    /// connection back (ADR 0058).
    @State private var looksThatReached = 0
    /// The Servers that were new when the page opened or turned up since. The
    /// list stops pointing at them once they are seen here; this page keeps
    /// pointing until it closes.
    @State private var newServers: Set<HostServerKey> = []
    /// Servers being turned on, their switches busy.
    @State private var turningOn: Set<HostServerKey> = []
    @State private var switchFailure: String?
    @State private var isEditing = false
    @State private var deviceCertificateStatus: DeviceKeyCertificateStore.LoadResult = .missing
    @State private var profileStore = SSHCertificateProfileStore.shared
    @State private var renewal = SSHCertificateRenewalController()
    @State private var certificateTick = Date()
    @Environment(\.scenePhase) private var scenePhase
    @State private var isAddingByName = false
    @State private var setupGuideBackend: HostSetupBackend?
    @State private var didCopyDeviceKey = false
    @State private var isFailureDetailExpanded = false
    @State private var isConfirmingHostKeyReplacement = false
    @State private var resolvingSavedMachineID: String?
    @State private var savedMachineResolveTask: Task<Void, Never>?
    @State private var savedMachineDraft: HerdrSavedMachineDraft?
    @State private var savedMachineFailure: String?
    /// Updates, opened on the item whose failed row asked why.
    @State private var updatesRequest: HostUpdatesRequest?
    @Environment(\.hostRemovalDependencies) private var removalDependencies
    /// What Heeler installed on the Host; nil in previews and tests.
    @Environment(HostUpdatesStore.self) private var updates: HostUpdatesStore?
    @Environment(\.dismiss) private var dismiss

    init(
        catalog: HostStore,
        member: Host.ID,
        discoveries: HostServerDiscoveryStore,
        removal: HostRemovalStore,
        dependencies: HostOnboardingDependencies,
        console: HostConsoleLink = HostConsoleLink()
    ) {
        self.catalog = catalog
        self.discoveries = discoveries
        self.removal = removal
        self.dependencies = dependencies
        self.console = console
        _anchor = State(initialValue: member)
        _connection = State(initialValue: catalog.machine(containing: member)?.id)
        _scanner = State(initialValue: HostServerScanner(dependencies: dependencies))
    }

    private var machine: HostMachine? {
        if let machine = catalog.machine(containing: anchor) { return machine }
        guard let connection else { return nil }
        return catalog.machines.first { $0.id == connection }
    }

    var body: some View {
        Group {
            if let machine {
                page(machine)
            } else {
                ContentUnavailableView("Host removed", systemImage: "server.rack")
            }
        }
        .onChange(of: catalog.hosts) { follow() }
        // A Host reached another way is another Host to look at.
        .sshCertificateRenewalSheets(controller: renewal)
        .task(id: tracksCertificateExpiry) {
            guard tracksCertificateExpiry else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                certificateTick = Date()
            }
        }
        .task(id: connection) {
            reloadCertificate()
            if let machine, !isCertificateBlocked(machine) {
                await look()
            }
        }
        .onChange(of: isEditing) { _, editing in
            if !editing {
                reloadCertificate()
            }
        }
        .onChange(of: profileStore.revision) { _, _ in
            reloadCertificate()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                reloadCertificate()
            }
        }
        // The Console never asks about a key, so a dial it stopped at one is
        // answered by a look, which asks (ADR 0058). A key the user just
        // declined is not asked about again until they look themselves.
        .onChange(of: connectionAsksForKey) { _, asks in
            guard asks, !scanner.isLooking, !lastLookWasDeclined else { return }
            Task { await look() }
        }
        // Decided here, where the Console's word is current: the look that
        // counted may have begun long before it ended.
        .onChange(of: looksThatReached) {
            guard let machine else { return }
            Task { await console.redialAfterLook(at: machine) }
        }
        .onDisappear {
            scanner.cancel()
            savedMachineResolveTask?.cancel()
            savedMachineResolveTask = nil
            resolvingSavedMachineID = nil
        }
    }

    private var connectionAsksForKey: Bool {
        machine.map { console.lookFollowUp(of: $0).asksForKey } ?? false
    }

    private var lastLookWasDeclined: Bool {
        if case .failed(let failure) = scanner.phase { failure.isDeclinedTrust } else { false }
    }

    /// Keeps hold of the Host through a change to its records, and leaves once
    /// it has none.
    private func follow() {
        guard let machine else {
            dismiss()
            return
        }
        if !machine.contains(anchor) { anchor = machine.representative.id }
        connection = machine.id
    }

    private func page(_ machine: HostMachine) -> some View {
        List {
            expiredCertificateSection(machine)
            serversSection(machine)
            savedMachinesSection(machine)
            routesSection(machine)
            if let replacement = scanner.pendingHostKeyReplacement {
                HostKeyReplacementSection(replacement: replacement) {
                    isConfirmingHostKeyReplacement = true
                }
            }
            if let updates {
                HostUpdatesSection(store: updates, machine: machine) { item in
                    updatesRequest = HostUpdatesRequest(item: item)
                }
            }
            accountSection(machine)
            Section {
                Button(machine.isOff ? "Turn On Host" : "Turn Off Host") {
                    try? catalog.setHostOff(!machine.isOff, forHostOf: machine.representative.id)
                }
                .accessibilityIdentifier("hosts.host.turnOff")
                Button("Remove Host", role: .destructive) {
                    removal.requestRemoval(machine.members.map(\.id), dependencies: removalDependencies)
                }
                .accessibilityIdentifier("hosts.host.remove")
            }
        }
        .readableColumnPage()
        .navigationTitle(machine.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Edit") { isEditing = true }
            }
        }
        .modifier(
            HostMachineDetailSheets(
                catalog: catalog, discoveries: discoveries, dependencies: dependencies, machine: machine, scan: scan,
                isEditing: $isEditing, isAddingByName: $isAddingByName, setupGuideBackend: $setupGuideBackend,
                savedMachineDraft: $savedMachineDraft, savedMachineFailure: $savedMachineFailure,
                turnOn: { turnOn($0) }))
        .modifier(HostUpdatesSheet(store: updates, request: $updatesRequest))
        .alert("Trust this Host?", isPresented: fingerprintAlertPresented, presenting: scanner.pendingFingerprint) { _ in
            Button("Trust") { scanner.confirmFingerprint(trusted: true) }
            Button("Don't Trust", role: .cancel) { scanner.confirmFingerprint(trusted: false) }
        } message: { candidate in
            Text(
                String(localized: "First connection to \(candidate.host):\(String(candidate.port)).\n\nKey fingerprint:\n\(candidate.fingerprint.displayString)\n\nVerify it matches the Host's key before trusting."))
        }
        .hostKeyReplacementAlert(scanner.pendingHostKeyReplacement, isPresented: $isConfirmingHostKeyReplacement) {
            let records = machine.members.map(\.id)
            Task {
                await scanner.trustPresentedHostKey(for: records)
                await look()
            }
        }
        .alert("Could Not Turn On", isPresented: switchFailurePresented) {
            Button("OK", role: .cancel) { switchFailure = nil }
        } message: {
            Text(switchFailure ?? "")
        }
    }

    /// Presentation tracks the pending candidate; dismissal is decided by the
    /// buttons or the scanner's own timeout, never by the binding.
    private var fingerprintAlertPresented: Binding<Bool> {
        Binding(get: { scanner.pendingFingerprint != nil }, set: { _ in })
    }

    private var switchFailurePresented: Binding<Bool> {
        Binding(get: { switchFailure != nil }, set: { if !$0 { switchFailure = nil } })
    }

    // MARK: Servers

    /// One row of the Servers list: a Server that is on, by its record, or one
    /// a look found that is off.
    private struct ServerRow: Identifiable {
        /// The Server, so a row keeps its place while its switch is thrown. A
        /// second record of the same Server has a row of its own.
        enum ID: Hashable {
            case server(HostServerKey)
            case duplicate(Host.ID)
        }

        let id: ID
        let key: HostServerKey
        let record: Host?
        let found: FoundServer?
    }

    /// Every Server known on the Host, in an order a switch does not disturb:
    /// by kind, a kind's default first, then by name.
    private func serverRows(_ machine: HostMachine) -> [ServerRow] {
        let found = discoveries.found(on: machine.id)
        // Pairing a machine twice, or a catalog from before Hosts listed
        // Servers, can leave two records for one Server. Each stays removable.
        var listed: Set<HostServerKey> = []
        var rows = machine.servers.compactMap { record -> ServerRow? in
            guard let key = record.serverKey else { return nil }
            let id: ServerRow.ID = listed.insert(key).inserted ? .server(key) : .duplicate(record.id)
            return ServerRow(id: id, key: key, record: record, found: found.first { $0.key == key })
        }
        rows += found.filter { !listed.contains($0.key) }.map {
            ServerRow(id: .server($0.key), key: $0.key, record: nil, found: $0)
        }
        let kinds: [ServerKind] = [.herdrTUI, .herdrCore, .tmux, .rex]
        return rows.sorted { lhs, rhs in
            let left = (
                kinds.firstIndex(of: lhs.key.kind) ?? kinds.count, lhs.key.distinguishingName ?? "",
                lhs.record?.id.uuidString ?? ""
            )
            let right = (
                kinds.firstIndex(of: rhs.key.kind) ?? kinds.count, rhs.key.distinguishingName ?? "",
                rhs.record?.id.uuidString ?? ""
            )
            return left < right
        }
    }

    private func serversSection(_ machine: HostMachine) -> some View {
        let rows = serverRows(machine)
        let certBlocked = isCertificateBlocked(machine)
        return Section {
            if !certBlocked, case .failed(let failure) = scanner.phase, !failure.isDeclinedTrust {
                lookFailureRow(failure, machine: machine)
            }
            if rows.isEmpty, scanner.isLooking {
                Text("Looking for servers…")
                    .foregroundStyle(.secondary)
            } else if rows.isEmpty, scan != nil {
                Text("No servers found")
                    .foregroundStyle(.secondary)
            }
            ForEach(rows) { @Sendable row in
                MainActorContent { serverRow(row, on: machine) }
            }
            if let scan {
                ForEach(scan.missing, id: \.kind) { @Sendable missing in
                    MainActorContent { missingRow(missing) }
                }
            }
            Button("Add by Name…") { isAddingByName = true }
                .accessibilityIdentifier("hosts.host.addByName")
        } header: {
            serversHeader(certBlocked: certBlocked || machine.isOff)
        } footer: {
            Text(
                "Heeler shows the Agents, Terminals and notifications of every server that is on. Turning one off keeps it here, and removing one changes nothing on \(machine.name).")
        }
    }

    private func serversHeader(certBlocked: Bool) -> some View {
        HStack {
            Text("Servers")
            if scanner.isLooking {
                ProgressView()
                    .controlSize(.mini)
                    .padding(.leading, 4)
            }
            Spacer()
            if !certBlocked {
                Group {
                    if scanner.isLooking {
                        Button(role: .cancel) {
                            scanner.cancel()
                        } label: {
                            Text("Cancel")
                                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .accessibilityHint("Stops looking without waiting for the timeout")
                    } else {
                        Button {
                            Task { await look() }
                        } label: {
                            Text("Scan Again")
                                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                                .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("hosts.host.scanAgain")
                    }
                }
                .font(.subheadline)
                .textCase(nil)
            }
        }
    }

    private func serverRow(_ row: ServerRow, on machine: HostMachine) -> some View {
        let name = "\(row.key.kind.rawValue).\(row.key.name)"
        let isBusy =
            turningOn.contains(row.key) || row.record.map { removalDependencies.inFlight.contains($0.id) } == true
        return HStack(spacing: 12) {
            if let record = row.record, !record.isOff {
                NavigationLink(value: HostDetailDestination.server(record.id)) {
                    HStack(spacing: 8) {
                        serverTitle(
                            row,
                            state: console.stateLine(of: record, found: row.found))
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .navigationLinkIndicatorVisibility(.hidden)
                .accessibilityIdentifier("hosts.host.serverPage.\(name)")
            } else {
                serverTitle(row, state: nil)
                    .accessibilityElement(children: .combine)
            }
            if isBusy {
                ProgressView()
                    .controlSize(.small)
            } else if row.record == nil {
                Button("Add") { turnOn(row.key) }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("hosts.host.server.\(name)")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if let record = row.record, !isBusy {
                removeServerButton(record)
                    .tint(.red)
                turnOffButton(record)
                    .tint(.gray)
            }
        }
        .contextMenu {
            if let record = row.record, !isBusy {
                turnOffButton(record)
                removeServerButton(record)
            }
        }
    }

    private func turnOffButton(_ record: Host) -> some View {
        Button(record.isServerOff ? "Turn On" : "Turn Off", systemImage: "power") {
            try? catalog.setServerOff(!record.isServerOff, id: record.id)
        }
    }

    private func removeServerButton(_ record: Host) -> some View {
        Button("Remove Server", systemImage: "trash", role: .destructive) {
            let dependencies = removalDependencies
            Task { await removal.turnOff(record.id, dependencies: dependencies) }
        }
    }

    /// Under a Server's name: its own state. While it is off, what the last
    /// look saw of it. The connection is the Host's, in Routes (ADR 0058).
    private func serverTitle(_ row: ServerRow, state: HostServerStateLine?) -> some View {
        let line = if let state { state.text }
            else if row.record?.isOff == true { String(localized: "Off") }
            else { row.found?.stateLine ?? String(localized: "Off") }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(row.key.label)
                if row.record == nil, newServers.contains(row.key) {
                    HostRouteTag(text: String(localized: "New"), tint: .blue)
                }
            }
            if let line {
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(state?.isProblem == true ? Color.errorInk : Color.secondary)
                    // A reason is longer than the switch leaves room for on
                    // one line.
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func missingRow(_ missing: HostServerScan.Missing) -> some View {
        if let backend = HostSetupBackend(serverKind: missing.kind) {
            Button {
                setupGuideBackend = backend
            } label: {
                LabeledContent {
                    Text("Setup Guide")
                        .foregroundStyle(.tint)
                } label: {
                    missingLabel(
                        title: missing.kind == .rex
                            ? missing.kind.displayName
                            : String(localized: "\(missing.kind.displayName) not found"),
                        note: missing.note)
                }
            }
        } else {
            missingLabel(title: missing.kind.displayName, note: missing.note)
                .accessibilityElement(children: .combine)
        }
    }

    private func missingLabel(title: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // A color, not the hierarchical style: inside a button that
            // one is a shade of the tint.
            Text(title)
                .foregroundStyle(Color.secondary)
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            }
        }
    }

    private func lookFailureRow(_ failure: HostServerScanner.Failure, machine: HostMachine) -> some View {
        let failureCopy = HostFailureCopy.make(
            for: failure,
            authMethod: machine.representative.authMethod,
            usesCertificate: machine.representative.certificateProfileID != nil,
            isWizard: false)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(failure.summary)
                        .font(.headline)
                    Text(failureCopy.brief)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("hosts.host.lookFailure")

            if let detail = failureCopy.detail {
                if isFailureDetailExpanded {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                        .accessibilityIdentifier("hosts.host.lookFailure.detail")
                }
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        isFailureDetailExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(isFailureDetailExpanded ? "Hide Details" : "Details")
                        Image(systemName: isFailureDetailExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("hosts.host.lookFailure.toggleDetails")
            }

            if failure.overlayLoginURL != nil {
                OverlaySignInButton(
                    networkIDs: machine.representative.routes.compactMap(\.overlayNetworkID)
                ) {
                    Task { await look() }
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func savedMachinesSection(_ machine: HostMachine) -> some View {
        let machines = savedMachines(for: machine)
        if !machines.isEmpty {
            let sourceBlock = HerdrSavedMachineImporter.sourceBlock(for: machine)
            let certBlocked = isCertificateBlocked(machine)
            Section {
                ForEach(machines) { @Sendable savedMachine in
                    MainActorContent {
                        savedMachineRow(
                            savedMachine,
                            on: machine,
                            sourceBlock: sourceBlock,
                            certBlocked: certBlocked)
                    }
                }
            } header: {
                Text("Saved Machines")
            } footer: {
                savedMachinesFooter(machine: machine, sourceBlock: sourceBlock)
            }
            .accessibilityIdentifier("hosts.host.savedMachines")
        }
    }

    private func savedMachines(for machine: HostMachine) -> [HerdrSavedMachine] {
        scan?.savedMachines ?? discoveries.savedMachines(on: machine.id)
    }

    @ViewBuilder
    private func savedMachineRow(
        _ savedMachine: HerdrSavedMachine,
        on machine: HostMachine,
        sourceBlock: HerdrSavedMachineImportBlock?,
        certBlocked: Bool
    ) -> some View {
        if let existing = HerdrSavedMachineImporter.matchingMachine(
            for: savedMachine, on: machine, in: catalog.machines)
        {
            NavigationLink(value: HostDetailDestination.host(existing.representative.id, isRequested: false)) {
                HStack(spacing: 12) {
                    savedMachineTitle(savedMachine, dimmed: false)
                    Spacer(minLength: 0)
                    Text("Added")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("hosts.host.savedMachine.added.\(savedMachine.id)")
        } else if sourceBlock != nil {
            savedMachineTitle(savedMachine, dimmed: true)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("hosts.host.savedMachine.blocked.\(savedMachine.id)")
        } else {
            let isResolving = resolvingSavedMachineID == savedMachine.id
            Button {
                resolveSavedMachine(savedMachine, on: machine)
            } label: {
                HStack(spacing: 12) {
                    savedMachineTitle(savedMachine, dimmed: false)
                    Spacer(minLength: 0)
                    if isResolving {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Add")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.tint)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(resolvingSavedMachineID != nil || certBlocked)
            .accessibilityIdentifier("hosts.host.savedMachine.add.\(savedMachine.id)")
        }
    }

    private func savedMachineTitle(_ savedMachine: HerdrSavedMachine, dimmed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(savedMachine.displayName)
                .foregroundStyle(dimmed ? Color.secondary : Color.primary)
            Text(savedMachineSubtitle(savedMachine))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func savedMachineSubtitle(_ savedMachine: HerdrSavedMachine) -> String {
        var parts = [savedMachine.target]
        if let session = savedMachine.session {
            parts.append(session)
        }
        if !savedMachine.enabled {
            parts.append(String(localized: "Disabled"))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func savedMachinesFooter(
        machine: HostMachine,
        sourceBlock: HerdrSavedMachineImportBlock?
    ) -> some View {
        if let sourceBlock {
            Text(sourceBlock.message(sourceHostName: machine.name))
        } else if machine.representative.authMethod == .password {
            Text(
                "Machines saved in herdr on \(machine.name). Adding one creates a Host reached through \(machine.name) as a Jump Host using the same password."
            )
        } else if machine.representative.authMethod == .deviceKey,
            machine.representative.certificateProfileID != nil
        {
            Text(
                "Machines saved in herdr on \(machine.name). Adding one creates a Host reached through \(machine.name) as a Jump Host using the same SSH certificate."
            )
        } else {
            Text(
                "Machines saved in herdr on \(machine.name). Adding one creates a Host reached through \(machine.name) as a Jump Host."
            )
        }
    }

    private func resolveSavedMachine(_ savedMachine: HerdrSavedMachine, on machine: HostMachine) {
        guard resolvingSavedMachineID == nil else { return }
        resolvingSavedMachineID = savedMachine.id
        let deps = dependencies
        savedMachineResolveTask = Task {
            let result = await HerdrSavedMachineImporter.resolve(
                savedMachine, on: machine, dependencies: deps)
            guard !Task.isCancelled else { return }
            resolvingSavedMachineID = nil
            savedMachineResolveTask = nil
            switch result {
            case .success(let draft):
                savedMachineDraft = draft
            case .failure(let error):
                savedMachineFailure = error.message(sourceHostName: machine.name)
            }
        }
    }

    // MARK: Connection

    private var deviceCertificate: DeviceKeyCertificate? {
        if case .valid(let cert) = deviceCertificateStatus { return cert }
        return nil
    }

    private var tracksCertificateExpiry: Bool {
        guard let machine, machine.representative.authMethod == .deviceKey else { return false }
        return profileStore.assignedProfile(for: machine) != nil || deviceCertificate != nil
    }

    private func isCertificateBlocked(_ machine: HostMachine) -> Bool {
        machine.representative.authMethod == .deviceKey
            && profileStore.assignedProfile(for: machine) != nil
            && deviceCertificate?.isValid(at: certificateTick) != true
    }

    @ViewBuilder
    private func expiredCertificateSection(_ machine: HostMachine) -> some View {
        if machine.representative.authMethod == .deviceKey,
           let profile = profileStore.assignedProfile(for: machine),
           deviceCertificate?.isValid(at: certificateTick) != true
        {
            let isNotYetValid: Bool = {
                if let cert = deviceCertificate, case .notYetValid = cert.validity(at: certificateTick) {
                    return true
                }
                return false
            }()
            let title: String = {
                if let cert = deviceCertificate {
                    if case .notYetValid = cert.validity(at: certificateTick) {
                        return String(localized: "\(profile.displayName) certificate is not valid yet")
                    }
                    return String(localized: "\(profile.displayName) certificate expired")
                }
                if deviceCertificateStatus == .corrupt {
                    return String(localized: "\(profile.displayName) certificate corrupted")
                }
                return String(localized: "\(profile.displayName) certificate needed")
            }()
            let detail: String = {
                if let cert = deviceCertificate {
                    switch cert.validity(at: certificateTick) {
                    case .expired(let expiredAt):
                        return String(localized: "Expired \(DeviceKeyCertificate.formatTimestamp(expiredAt)).")
                    case .notYetValid(let validAfter):
                        return String(localized: "Valid from \(DeviceKeyCertificate.formatTimestamp(validAfter)).")
                    case .valid:
                        return ""
                    }
                }
                if deviceCertificateStatus == .corrupt {
                    return String(localized: "Stored certificate could not be read.")
                }
                return String(localized: "No SSH certificate is stored for this profile.")
            }()

            let isExpiredOrCorrupt: Bool = {
                if deviceCertificateStatus == .corrupt { return true }
                if let cert = deviceCertificate, case .expired = cert.validity(at: certificateTick) {
                    return true
                }
                return false
            }()
            let tint: Color = isExpiredOrCorrupt ? .errorInk : DeviceKeyCertificateStatusStyle.warningInk

            Section {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(isExpiredOrCorrupt ? Color.errorInk : Color.primary)
                        if !detail.isEmpty {
                            Text(detail)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(tint)
                }

                if !isNotYetValid {
                    renewCertificateRowButton(profile: profile)
                }
            } footer: {
                if let error = renewal.errorMessage {
                    Text(error)
                        .foregroundStyle(.errorInk)
                }
            }
            .accessibilityIdentifier("hosts.host.expiredCertificateSection")
        }
    }

    private func renewCertificateRowButton(profile: SSHCertificateProfile) -> some View {
        let title = SSHCertificateActionCopy.buttonTitle(
            profile: profile,
            hasCertificate: deviceCertificate != nil,
            isBusy: renewal.isRenewing)
        return Button {
            renewal.startRenewal(for: profile) { _, _ in
                reloadCertificate()
                Task { await look() }
            }
        } label: {
            if renewal.isRenewing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(title)
                }
            } else {
                Text(title)
            }
        }
        .disabled(renewal.isRenewing)
        .accessibilityIdentifier("hosts.host.renewCertificate")
    }

    private func routesSection(_ machine: HostMachine) -> some View {
        let certBlocksReconnect = isCertificateBlocked(machine)
        let reconnectAction: (@MainActor () -> Void)? = if certBlocksReconnect || machine.isOff {
            nil
        } else if let reconnect = console.reconnect {
            {
                isFailureDetailExpanded = false
                Task { await reconnect(machine) }
            }
        } else {
            nil
        }
        return HostRoutesSection(
            routes: machine.representative.routes,
            presentation: console.routes(of: machine),
            reconnect: reconnectAction,
            setRouteOff: { try? catalog.setRouteOff($1, at: $0, forHostOf: machine.representative.id) },
            removeRoute: { try? catalog.removeRoute(at: $0, forHostOf: machine.representative.id) },
            suppressFailures: certBlocksReconnect)
    }

    /// One of the Console's Host actions as a button's, for this Host.
    private func action(
        _ run: (@MainActor @Sendable (HostMachine) async -> Void)?, on machine: HostMachine
    ) -> (@MainActor () -> Void)? {
        guard let run else { return nil }
        return { Task { await run(machine) } }
    }

    private func reloadCertificate() {
        guard let machine else {
            deviceCertificateStatus = .missing
            return
        }
        if let assigned = profileStore.assignedProfile(for: machine) {
            deviceCertificateStatus =
                (try? dependencies.credentials.deviceCertificateStatus(for: assigned.id)) ?? .missing
        } else {
            deviceCertificateStatus = .missing
        }
        certificateTick = Date()
    }

    @ViewBuilder
    private func accountSection(_ machine: HostMachine) -> some View {
        let selectedProfile = profileStore.assignedProfile(for: machine)
        Section {
            LabeledContent("User", value: machine.representative.username)
            let assignedID = machine.representative.certificateProfileID
            if machine.representative.authMethod == .deviceKey
                && (!profileStore.profiles.isEmpty || assignedID != nil)
            {
                Picker("Authentication", selection: Binding(
                    get: { assignedID ?? "" },
                    set: { newValue in
                        let assigned = newValue.isEmpty ? nil : newValue
                        try? catalog.setCertificateProfileID(assigned, forHostOf: machine.representative.id)
                        reloadCertificate()
                        // Always refresh the connection state on auth switch: an expired/missing
                        // profile fails locally before dialing, replacing any stale failure from
                        // the previous auth method (e.g. raw Device Key authenticationFailed).
                        if let reconnect = console.reconnect {
                            isFailureDetailExpanded = false
                            Task { await reconnect(machine) }
                        }
                        if assigned == nil || (deviceCertificate?.isValid() == true) {
                            Task { await look() }
                        }
                    }
                )) {
                    Text("Device Key").tag("")
                    ForEach(profileStore.profiles) { @Sendable profile in
                        Text(profile.displayName).tag(profile.id)
                    }
                    if let assignedID, !assignedID.isEmpty, selectedProfile == nil {
                        Text("Deleted Profile").tag(assignedID)
                    }
                }
                .disabled(renewal.isRenewing)
                .accessibilityIdentifier("hosts.host.certificateProfile")
            } else {
                LabeledContent("Authentication", value: machine.representative.authMethod.displayName)
            }
            if machine.representative.authMethod == .deviceKey {
                if selectedProfile == nil,
                   let keyLine = try? dependencies.credentials.deviceKey().authorizedKeysLine(comment: "heeler")
                {
                    Button {
                        UIPasteboard.general.string = keyLine
                        didCopyDeviceKey = true
                    } label: {
                        if didCopyDeviceKey {
                            HStack {
                                Text("Copied")
                                Spacer()
                                Image(systemName: "checkmark")
                                    .font(.footnote.weight(.semibold))
                            }
                        } else {
                            Text("Copy Device Key")
                        }
                    }
                    .accessibilityIdentifier("hosts.host.copyDeviceKey")
                }

                if let profile = selectedProfile {
                    if let cert = deviceCertificate {
                        NavigationLink {
                            SSHCertificateProfileDetailView(profile: profile)
                        } label: {
                            DeviceKeyCertificateAccountRow(certificate: cert)
                        }
                    } else {
                        NavigationLink {
                            SSHCertificateProfileDetailView(profile: profile)
                        } label: {
                            LabeledContent("SSH Certificate") {
                                Text(
                                    deviceCertificateStatus == .corrupt
                                        ? String(localized: "Corrupted")
                                        : String(localized: "No Certificate")
                                )
                                .foregroundStyle(deviceCertificateStatus == .corrupt ? .errorInk : .secondary)
                            }
                        }
                    }

                    let isExpiringSoonOnly = deviceCertificate.map {
                        $0.isValid(at: certificateTick) && $0.isExpiringSoon(at: certificateTick)
                    } ?? false
                    if isExpiringSoonOnly {
                        renewCertificateRowButton(profile: profile)
                    }
                }
            }
            let endpoints = machine.representative.secondFactorEndpoints
            let savedAnswers = KeyboardInteractivePrompts.shared.savedAnswers(for: endpoints)
            if !savedAnswers.isEmpty {
                LabeledContent(
                    "Sign-In Answer",
                    value: savedAnswers.map { $0.joined(separator: ", ") }.joined(separator: "; "))
                Button("Forget Sign-In Answer") {
                    KeyboardInteractivePrompts.shared.forgetSavedAnswers(for: endpoints)
                }
                .accessibilityIdentifier("hosts.host.forgetSignInAnswer")
            }
        } header: {
            Text("Account")
        } footer: {
            if !isCertificateBlocked(machine), let error = renewal.errorMessage {
                Text(error)
                    .foregroundStyle(.errorInk)
            }
        }
    }

    // MARK: Actions

    /// Looks at the Host once. What it finds is kept for the next visit, and
    /// counts as seen: the user is looking at it.
    private func look() async {
        guard let machine, !machine.isOff else { return }
        isFailureDetailExpanded = false
        let record = machine.representative
        newServers.formUnion(discoveries.unseen(on: machine).map(\.key))
        discoveries.markShown(on: machine.id)
        guard let found = await scanner.look(at: record) else { return }
        scan = found
        await HostServerSwitch(catalog: catalog, dependencies: dependencies).shareTrust(of: record.id)
        // The Host as it is now: a switch may have been thrown meanwhile.
        guard let machine = self.machine else { return }
        discoveries.note(found, on: machine.id)
        newServers.formUnion(discoveries.unseen(on: machine).map(\.key))
        discoveries.markShown(on: machine.id)
        looksThatReached += 1
    }

    private func turnOn(_ server: HostServerKey) {
        guard !turningOn.contains(server) else { return }
        turningOn.insert(server)
        let switcher = HostServerSwitch(catalog: catalog, dependencies: dependencies)
        Task {
            defer { turningOn.remove(server) }
            do {
                try await switcher.turnOn(server, onHostOf: anchor, scan: scan)
            } catch {
                switchFailure = switcher.refusal(error, turningOn: server)
            }
        }
    }
}

/// Host detail's sheets, in a chain of their own: joined to the page's, the
/// chain exceeds Xcode 26.6's type-checking limit.
private struct HostMachineDetailSheets: ViewModifier {
    let catalog: HostStore
    let discoveries: HostServerDiscoveryStore
    let dependencies: HostOnboardingDependencies
    let machine: HostMachine
    let scan: HostServerScan?
    @Binding var isEditing: Bool
    @Binding var isAddingByName: Bool
    @Binding var setupGuideBackend: HostSetupBackend?
    @Binding var savedMachineDraft: HerdrSavedMachineDraft?
    @Binding var savedMachineFailure: String?
    let turnOn: (HostServerKey) -> Void

    private var savedMachineFailurePresented: Binding<Bool> {
        Binding(
            get: { savedMachineFailure != nil },
            set: { if !$0 { savedMachineFailure = nil } })
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isEditing) {
                HostFormView(store: catalog, editing: machine.formRecord)
            }
            .sheet(isPresented: $isAddingByName) {
                HostServerNameSheet(machine: machine, isNativeWindows: scan?.isNativeWindows == true, onTurnOn: turnOn)
            }
            .sheet(item: $setupGuideBackend) { backend in
                NavigationStack {
                    HostSetupGuideView(
                        initialBackend: backend,
                        initialPlatform: scan?.isNativeWindows == true ? .windows : .macOS,
                        alreadyConnected: true,
                        onClose: { setupGuideBackend = nil })
                }
            }
            .sheet(item: $savedMachineDraft) { item in
                NewHostWizardView(
                    catalog: catalog,
                    discoveries: discoveries,
                    dependencies: dependencies,
                    prefill: item.draft,
                    preferredServer: item.preferredServer
                ) { _ in }
            }
            .alert("Could Not Add Machine", isPresented: savedMachineFailurePresented) {
                Button("OK", role: .cancel) { savedMachineFailure = nil }
            } message: {
                Text(savedMachineFailure ?? "")
            }
    }
}

/// Turns on a Server a look cannot find: a session or socket by a name the
/// user knows, running or not.
private struct HostServerNameSheet: View {
    let machine: HostMachine
    let isNativeWindows: Bool
    let onTurnOn: (HostServerKey) -> Void

    @State private var kind: ServerKind = .herdrTUI
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss

    private var server: HostServerKey { HostServerKey(kind: kind, name: kind == .rex ? "" : name) }

    private var refusal: String? {
        if let refusal = kind.sessionNameRefusal(name) { return refusal }
        if isNativeWindows, kind == .herdrCore, let refusal = HerdrCoreSessionName.windowsRefusal(name) {
            return refusal
        }
        return machine.record(of: server) == nil ? nil : String(localized: "This server is already on.")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Kind", selection: $kind) {
                        Text(ServerKind.herdrTUI.displayName).tag(ServerKind.herdrTUI)
                        Text(ServerKind.herdrCore.displayName).tag(ServerKind.herdrCore)
                        Text(ServerKind.tmux.displayName).tag(ServerKind.tmux)
                        Text(ServerKind.rex.displayName).tag(ServerKind.rex)
                    }
                    if kind != .rex {
                        TextField(kind == .tmux ? "Socket (blank for default)" : "Session (blank for default)", text: $name)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .accessibilityIdentifier("hosts.host.addByName.name")
                    }
                } footer: {
                    if let refusal {
                        Text(refusal)
                            .foregroundStyle(.errorInk)
                    } else if kind == .rex {
                        Text("Turns on Rex for \(machine.name) so Heeler connects once Rex is running.")
                    } else {
                        Text(
                            "For a session or socket that Scan Again does not list. Heeler connects to it by this name once it runs on \(machine.name).")
                    }
                }
            }
            .navigationTitle("Add by Name")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Turn On") {
                        onTurnOn(server)
                        dismiss()
                    }
                    .disabled(refusal != nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

extension HostMachine {
    /// The record the Host form edits: one of the Host's own, under the name
    /// the Host goes by, which a save then gives every record.
    var formRecord: Host {
        var record = representative
        record.name = givenName
        record.icon = icon
        return record
    }
}

extension Host.AuthMethod {
    var displayName: String {
        switch self {
        case .deviceKey: String(localized: "Device Key")
        case .rsaKey: String(localized: "RSA Key")
        case .password: String(localized: "Password")
        }
    }
}
