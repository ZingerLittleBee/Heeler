import Darwin
import Foundation
import HeelerCore
import Observation
import SwiftUI

struct InAppTailscaleNote: View {
    let text: String
    let isFailure: Bool

    var body: some View {
        Text(text)
            .foregroundStyle(isFailure ? Color.errorInk : .secondary)
    }
}

@MainActor
@Observable
final class InAppTailscale {
    private(set) var networkID: OverlayNetwork.ID?
    private var didAsk = false
    @ObservationIgnored private var addedID: OverlayNetwork.ID?
    @ObservationIgnored private let browser = OverlaySignIn()

    var isStarting: Bool { browser.isStarting }

    func note(in store: OverlayNetworkStore) -> InAppTailscaleNote? {
        guard didAsk, !browser.isStarting, !browser.isShowingPage, let networkID,
            let network = store.network(id: networkID), store.needsSignIn(network),
            !isWaitingForApproval(in: store)
        else { return nil }
        if let failure = store.connectFailures[networkID], failure.overlayLoginURL == nil {
            return InAppTailscaleNote(
                text: OverlayStatusCopy.explanation(nil, failure: failure) ?? "", isFailure: true)
        }
        return InAppTailscaleNote(
            text: String(localized: "Sign-in was not finished. You can pick it up again."), isFailure: false)
    }

    func signIn(to id: OverlayNetwork.ID?, in store: OverlayNetworkStore) {
        guard let id = id ?? unfinished(in: store)?.id ?? add(Self.defaultNetwork, in: store) else { return }
        networkID = id
        didAsk = true
        browser.start(id, in: store)
    }

    func signIn(server: URL?, authKey: String?, in store: OverlayNetworkStore) throws {
        let settings = OverlayNetwork.Settings.tailscale(
            hostname: OverlayNetworkDraft.defaultHostname, controlURL: server)
        let unfinished = unfinished(in: store)
        let network = OverlayNetwork(
            id: unfinished?.id ?? UUID(), name: server?.host() ?? "", settings: settings)
        if unfinished == nil {
            try store.add(network, secret: authKey)
            addedID = network.id
        } else {
            try store.update(network, secret: authKey ?? "")
        }
        signIn(to: network.id, in: store)
    }

    func switchAccount(on id: OverlayNetwork.ID, in store: OverlayNetworkStore) {
        Task {
            await store.signOut(id)
            signIn(to: id, in: store)
        }
    }

    func leave(_ store: OverlayNetworkStore) {
        browser.cancelStart()
        guard let unfinished = unfinished(in: store), !isWaitingForApproval(in: store) else { return }
        try? store.remove(unfinished.id)
        networkID = nil
    }

    private func unfinished(in store: OverlayNetworkStore) -> OverlayNetwork? {
        guard let network = addedID.flatMap(store.network(id:)), !store.isOnline(network.id) else { return nil }
        return network
    }

    private func isWaitingForApproval(in store: OverlayNetworkStore) -> Bool {
        guard let networkID, case .waiting = store.statuses[networkID] else { return false }
        return true
    }

    private func add(_ network: OverlayNetwork, in store: OverlayNetworkStore) -> OverlayNetwork.ID? {
        guard (try? store.add(network)) != nil else { return nil }
        addedID = network.id
        return network.id
    }

    private static var defaultNetwork: OverlayNetwork {
        OverlayNetwork(
            name: "",
            settings: .tailscale(hostname: OverlayNetworkDraft.defaultHostname, controlURL: nil))
    }
}

extension OverlayNetworkStore {
    var tailnets: [OverlayNetwork] {
        networks.filter { $0.kind == .tailscale }
    }

    func isOnline(_ id: OverlayNetwork.ID) -> Bool {
        statuses[id]?.isOnline == true
    }

    func tailnetDomain(of id: OverlayNetwork.ID) -> String? {
        details[id]?.hostname?.split(separator: ".", maxSplits: 1).dropFirst().first.map(String.init)
    }
}

enum TailscaleApp {
    static var isConnected: Bool {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return false }
        defer { freeifaddrs(list) }
        var entry = list
        while let interface = entry?.pointee {
            if isTailnetInterface(interface) { return true }
            entry = interface.ifa_next
        }
        return false
    }

    private static func isTailnetInterface(_ interface: ifaddrs) -> Bool {
        guard let address = interface.ifa_addr, String(cString: interface.ifa_name).hasPrefix("utun"),
            [AF_INET, AF_INET6].contains(Int32(address.pointee.sa_family))
        else { return false }
        var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard
            getnameinfo(
                address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count), nil, 0,
                NI_NUMERICHOST) == 0
        else { return false }
        return TailnetAddress.matches(String(cString: name))
    }
}
