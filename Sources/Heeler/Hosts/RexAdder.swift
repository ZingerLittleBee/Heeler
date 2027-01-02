import Foundation
import HeelerCore
import HeelerDomain
import HeelerTransport
import Observation

@MainActor
@Observable
final class RexAdder {
    enum Target: Hashable {
        case device(OverlayPeerCandidate.ID)
        case typed
    }

    private(set) var connecting: Target?
    private(set) var failures: [Target: TransportError] = [:]
    private(set) var saveFailure: (any Error)?
    @ObservationIgnored private let catalog: HostStore
    @ObservationIgnored private let connector: any TransportConnector
    @ObservationIgnored private var task: Task<Void, Never>?

    init(catalog: HostStore, connector: any TransportConnector) {
        self.catalog = catalog
        self.connector = connector
    }

    func connect(
        _ target: Target, to address: String, over networkID: UUID?,
        onAdded: @escaping @MainActor (Host.ID) -> Void,
        onFailure: @escaping @MainActor (TransportError?) -> Void = { _ in }
    ) {
        guard connecting == nil else { return }
        connecting = target
        failures[target] = nil
        task = Task {
            let setup = RexEndpointSetup(catalog: catalog, connector: connector)
            setup.address = address
            setup.overlayNetworkID = networkID
            let added = await setup.save()
            guard !Task.isCancelled else { return }
            connecting = nil
            if let added {
                onAdded(added)
            } else {
                failures[target] = setup.failure
                saveFailure = setup.saveFailure
                onFailure(setup.failure)
            }
        }
    }

    func cancel() {
        task?.cancel()
        connecting = nil
    }

    func forgetFailure(of target: Target) {
        failures[target] = nil
    }

    func dismissSaveFailure() {
        saveFailure = nil
    }
}

enum RexConnectCopy {
    static func deviceFailure(_ error: TransportError, isRex: Bool, isOffline: Bool) -> String {
        if isUnanswered(error) {
            return isRex || isOffline
                ? String(localized: "Not answering, the computer may be asleep or off")
                : String(localized: "No Rex on this device")
        }
        if case .rexEndpointFailed(.notRex) = error { return String(localized: "No Rex on this device") }
        return error.presentation.summary
    }

    static func addressFailure(_ error: TransportError) -> String {
        if isUnanswered(error) {
            return String(localized: "Nothing answered at this address. Check the name, and that Tailscale is on.")
        }
        return sentences(error)
    }

    static func sentences(_ error: TransportError) -> String {
        let presentation = error.presentation
        return [presentation.summary, presentation.detail, presentation.recoverySuggestion]
            .compactMap { $0?.asSentence }
            .joinedAsSentences()
    }

    static func isUnanswered(_ error: TransportError) -> Bool {
        switch error {
        case .rexEndpointFailed(.unreachable), .overlayFailed(_, .unreachable), .overlayFailed(_, .timedOut): true
        default: false
        }
    }
}
