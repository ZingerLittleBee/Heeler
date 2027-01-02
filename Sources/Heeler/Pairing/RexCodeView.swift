import HeelerCore
import HeelerDomain
import SwiftUI

struct RexCodeView: View {
    private enum Step: Int, CaseIterable {
        case read
        case join
        case connect
    }

    private enum Phase: Equatable {
        case joining
        case needsSignIn
        case needsApproval
        case connecting
        case joinFailed(String)
        case notOnTailnet
        case failed(String)
        case added
    }

    let endpoint: RexEndpoint
    let onAdded: @MainActor (Host.ID) -> Void
    let onScanAgain: @MainActor () -> Void
    @State private var adder: RexAdder
    @State private var tailscale = InAppTailscale()
    @State private var phase = Phase.joining
    @State private var attempt = 0
    @Environment(OverlayNetworkStore.self) private var store: OverlayNetworkStore?

    init(
        endpoint: RexEndpoint, catalog: HostStore, dependencies: HostOnboardingDependencies,
        onAdded: @escaping @MainActor (Host.ID) -> Void, onScanAgain: @escaping @MainActor () -> Void
    ) {
        self.endpoint = endpoint
        self.onAdded = onAdded
        self.onScanAgain = onScanAgain
        _adder = State(initialValue: RexAdder(catalog: catalog, connector: dependencies.connector))
    }

    var body: some View {
        List {
            Section("Host") {
                LabeledContent("Server") { Text(verbatim: "Rex") }
                LabeledContent("Address") {
                    Text(verbatim: endpoint.authority.wrappingAtAddressSeparators)
                }
            }
            Section("Pairing") {
                PairingProgressRow(title: String(localized: "Read the code"), status: .done)
                PairingProgressRow(title: String(localized: "Join Tailscale"), status: status(of: .join))
                PairingProgressRow(title: String(localized: "Connect to Rex"), status: status(of: .connect))
            }
            failureSection
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { signInBar }
        .task(id: attempt) { await run() }
        .task(id: isWaitingForTailscale) { await followSignIn() }
        .onDisappear {
            adder.cancel()
            if let store { tailscale.leave(store) }
        }
    }

    @ViewBuilder
    private var failureSection: some View {
        switch phase {
        case .joining, .needsSignIn, .connecting, .added:
            EmptyView()
        case .needsApproval:
            Section {
                Text("Your tailnet asks an admin to approve this device. Pairing goes on by itself once it is approved.")
                scanAgainButton
            }
        case .joinFailed(let message):
            Section {
                Text(message)
                tryAgainButton
                scanAgainButton
            }
        case .notOnTailnet:
            Section {
                Text("The tailnet Heeler is signed in to does not have \(endpoint.host). Sign in with the account Rex uses on the computer.")
                Button("Use Another Account", systemImage: "person.badge.key") {
                    if let store { tailscale.signIn(to: nil, in: store) }
                }
                .disabled(tailscale.isStarting)
                if let store, let note = tailscale.note(in: store) { note }
                tryAgainButton
                scanAgainButton
            }
        case .failed(let message):
            Section {
                Text(message)
                tryAgainButton
                scanAgainButton
            }
        }
    }

    @ViewBuilder
    private var signInBar: some View {
        if phase == .needsSignIn, let store {
            HostActionBar {
                if let note = tailscale.note(in: store) {
                    note
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                }
                HostActionBarButton(
                    title: String(localized: "Sign In to Tailscale"), isBusy: tailscale.isStarting
                ) {
                    tailscale.signIn(to: store.tailnets.first(where: store.needsSignIn)?.id, in: store)
                }
                .disabled(tailscale.isStarting)
                .accessibilityIdentifier("hosts.rexCode.signIn")
                Button("The Tailscale App Is On, Try Again") { attempt += 1 }
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }

    private var tryAgainButton: some View {
        Button("Try Again", systemImage: "arrow.clockwise") { attempt += 1 }
    }

    private var scanAgainButton: some View {
        Button("Scan Again", systemImage: "qrcode.viewfinder", action: onScanAgain)
    }

    private func status(of step: Step) -> PairingProgressRow.Status {
        let isJoin = step == .join
        switch phase {
        case .joining: return isJoin ? .active : .pending
        case .needsSignIn: return .pending
        case .needsApproval: return isJoin ? .active : .pending
        case .joinFailed: return isJoin ? .failed : .pending
        case .connecting: return isJoin ? .done : .active
        case .notOnTailnet, .failed: return isJoin ? .done : .failed
        case .added: return .done
        }
    }

    private var isWaitingForTailscale: Bool {
        switch phase {
        case .needsSignIn, .needsApproval, .notOnTailnet: true
        case .joining, .connecting, .joinFailed, .failed, .added: false
        }
    }

    private func run() async {
        phase = .joining
        let online = await onlineTailnets()
        guard !Task.isCancelled else { return }
        let owning: [OverlayNetwork.ID?] = online.filter(isOn)
        let routes = owning + (TailscaleApp.isConnected ? [nil] : [])
        guard !routes.isEmpty else {
            phase = phaseWithoutRoute(online: online)
            return
        }
        phase = .connecting
        connect(over: routes)
    }

    private func onlineTailnets() async -> [OverlayNetwork.ID] {
        guard let store else { return [] }
        for network in store.tailnets {
            await store.refreshStatus(network.id)
            if !store.isOnline(network.id), !store.needsSignIn(network) {
                await store.connect(network.id)
            }
        }
        return store.tailnets.map(\.id).filter(store.isOnline)
    }

    private func isOn(_ id: OverlayNetwork.ID) -> Bool {
        guard let store, endpoint.hasFullName, let domain = store.tailnetDomain(of: id) else { return true }
        return endpoint.host.hasSuffix(".\(domain.lowercased())")
    }

    private func phaseWithoutRoute(online: [OverlayNetwork.ID]) -> Phase {
        guard online.isEmpty else { return .notOnTailnet }
        guard let store else { return .needsSignIn }
        for network in store.tailnets {
            if case .waiting = store.statuses[network.id] { return .needsApproval }
        }
        let stopped = store.tailnets.filter { !store.needsSignIn($0) }
        guard let failure = stopped.compactMap({ store.connectFailures[$0.id] }).first else { return .needsSignIn }
        return .joinFailed(
            OverlayStatusCopy.explanation(nil, failure: failure) ?? String(localized: "Could Not Join Tailscale"))
    }

    private func connect(over routes: [OverlayNetwork.ID?]) {
        guard let route = routes.first else { return }
        adder.cancel()
        adder.connect(.typed, to: endpoint.editableAddress, over: route) { added in
            phase = .added
            onAdded(added)
        } onFailure: { failure in
            if routes.count > 1 {
                connect(over: Array(routes.dropFirst()))
            } else {
                phase = .failed(failure.map(RexConnectCopy.addressFailure) ?? String(localized: "Could not save the Host"))
            }
        }
    }

    private func followSignIn() async {
        guard isWaitingForTailscale, let store else { return }
        let known = Set(store.tailnets.map(\.id).filter(store.isOnline))
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            for network in store.tailnets where !known.contains(network.id) {
                await store.refreshStatus(network.id)
                guard !Task.isCancelled else { return }
                if store.isOnline(network.id) {
                    attempt += 1
                    return
                }
            }
        }
    }
}

struct PairingProgressRow: View {
    enum Status {
        case pending
        case active
        case done
        case failed

        var accessibilityStatus: String {
            switch self {
            case .pending: String(localized: "Pending")
            case .active: String(localized: "In progress")
            case .done: String(localized: "Complete")
            case .failed: String(localized: "Failed")
            }
        }
    }

    let title: String
    let status: Status

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            switch status {
            case .pending:
                Image(systemName: "circle")
                    .foregroundStyle(.tertiary)
            case .active:
                ProgressView()
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.red)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(status.accessibilityStatus)
    }
}
