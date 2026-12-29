import Foundation
import HeelerCore

package enum RexEndpointFinder {
    package static func find(
        among candidates: [RexEndpoint], overlay: OverlayRoute?, connector: any TransportConnector
    ) async throws -> RexEndpoint {
        let attempts = candidates.map { endpoint in
            Task {
                let transport = try await connector.connectRexEndpoint(
                    settings: RexEndpointSettings(endpoint: endpoint, overlay: overlay), resuming: nil)
                await transport.close()
            }
        }
        defer { attempts.forEach { $0.cancel() } }
        return try await withTaskCancellationHandler {
            var failure: TransportError?
            for (endpoint, attempt) in zip(candidates, attempts) {
                do {
                    try await attempt.value
                    return endpoint
                } catch {
                    try Task.checkCancellation()
                    let error = error as? TransportError ?? .rexEndpointFailed(.unreachable(nil))
                    if failure.map({ rank(error) < rank($0) }) ?? true { failure = error }
                }
            }
            throw failure ?? .rexEndpointFailed(.unreachable(nil))
        } onCancel: {
            attempts.forEach { $0.cancel() }
        }
    }

    private static func rank(_ error: TransportError) -> Int {
        switch error {
        case .rexEndpointFailed(.accountRefused): 0
        case .rexUnsupportedRevision: 1
        case .overlayFailed(_, .unreachable), .overlayFailed(_, .timedOut): 6
        case .overlayFailed: 2
        case .rexEndpointFailed(.certificateRefused): 3
        case .rexEndpointFailed(.notOverTailscale): 4
        case .rexEndpointFailed(.notRex): 5
        case .rexEndpointFailed(.unreachable): 6
        default: 5
        }
    }
}
