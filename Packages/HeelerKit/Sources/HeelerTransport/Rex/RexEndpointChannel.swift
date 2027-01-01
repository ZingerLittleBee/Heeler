import Foundation
import HeelerCore
import HeelerSSH
import Network
import Security

package actor RexEndpointChannel: HeelerSSHAPIChannel {
    private static let receiveChunkBytes = 64 * 1024
    private static let certificateStatuses: Set<OSStatus> = [
        errSSLXCertChainInvalid, errSSLBadCert, errSSLUnknownRootCert, errSSLNoRootCert, errSSLCertExpired,
        errSSLCertNotYetValid, errSSLHostNameMismatch,
    ]

    package nonisolated let httpHost: String
    private nonisolated let connection: NWConnection
    private var received = Data()
    private var isReceiving = false
    private var ending: Result<Void, any Error>?
    private var reader: (id: UInt64, continuation: CheckedContinuation<Void, any Error>)?
    private var lastReadID: UInt64 = 0

    private init(connection: NWConnection, httpHost: String) {
        self.connection = connection
        self.httpHost = httpHost
    }

    deinit {
        connection.cancel()
    }

    package static func open(
        to endpoint: RexEndpoint, overlay: OverlayRoute?, timeout: Duration
    ) async throws -> RexEndpointChannel {
        guard let port = UInt16(exactly: endpoint.port).flatMap(NWEndpoint.Port.init(rawValue:)) else {
            throw TransportError.rexEndpointFailed(.unreachable(nil))
        }
        let deadline = ContinuousClock.now + timeout
        let tcp = NWProtocolTCP.Options()
        let target: NWEndpoint
        if let overlay {
            let stream = try await overlay.dial(endpoint.host, port.rawValue, timeout)
            guard let path = OverlayStreamRelay.start(carrying: stream) else {
                throw TransportError.rexEndpointFailed(.unreachable(nil))
            }
            target = .unix(path: path)
        } else {
            tcp.noDelay = true
            target = .hostPort(host: NWEndpoint.Host(endpoint.host), port: port)
        }
        let parameters: NWParameters
        switch endpoint.scheme {
        case .https:
            let tls = NWProtocolTLS.Options()
            if overlay != nil {
                sec_protocol_options_set_tls_server_name(tls.securityProtocolOptions, endpoint.host)
            }
            parameters = NWParameters(tls: tls, tcp: tcp)
        case .http:
            parameters = NWParameters(tls: nil, tcp: tcp)
        }
        let connection = NWConnection(to: target, using: parameters)
        do {
            try await start(connection, within: ContinuousClock.now.duration(to: deadline))
            guard endpoint.scheme == .https || overlay != nil || runsOverTailscale(connection.currentPath) else {
                throw TransportError.rexEndpointFailed(.notOverTailscale)
            }
        } catch {
            connection.cancel()
            throw openingFailure(error)
        }
        return RexEndpointChannel(connection: connection, httpHost: endpoint.authority)
    }

    private static func start(_ connection: NWConnection, within timeout: Duration) async throws {
        let (states, feed) = AsyncStream.makeStream(of: NWConnection.State.self)
        connection.stateUpdateHandler = { feed.yield($0) }
        defer { connection.stateUpdateHandler = nil }
        connection.start(queue: DispatchQueue(label: "dev.bybee.heeler.rex-endpoint", qos: .userInitiated))
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await state in states {
                    switch state {
                    case .ready: return
                    case .waiting(let error), .failed(let error): throw error
                    default: continue
                    }
                }
                throw CancellationError()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw SSHError.timedOut
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private static func openingFailure(_ error: any Error) -> TransportError {
        switch error {
        case let error as TransportError:
            return error
        case is CancellationError:
            return .cancelled
        case SSHError.timedOut:
            return .rexEndpointFailed(.unreachable(String(localized: "It did not answer in time")))
        case NWError.tls(let status) where certificateStatuses.contains(status):
            return .rexEndpointFailed(.certificateRefused)
        case NWError.tls:
            return .rexEndpointFailed(.unreachable(String(localized: "A secure connection could not be set up")))
        case NWError.dns:
            return .rexEndpointFailed(.unreachable(String(localized: "This device could not find the address")))
        case NWError.posix(.ECONNREFUSED):
            return .rexEndpointFailed(.unreachable(String(localized: "Nothing is listening there")))
        default:
            return .rexEndpointFailed(.unreachable(nil))
        }
    }

    private static func runsOverTailscale(_ path: NWPath?) -> Bool {
        guard let path, path.usesInterfaceType(.other), case .hostPort(let host, _) = path.remoteEndpoint else {
            return false
        }
        switch host {
        case .ipv4(let address):
            let bytes = [UInt8](address.rawValue)
            return bytes[0] == 100 && (64...127).contains(bytes[1])
        case .ipv6(let address):
            return address.rawValue.starts(with: [0xfd, 0x7a, 0x11, 0x5c, 0xa1, 0xe0])
        default:
            return false
        }
    }

    package func write(_ data: Data, timeout: Duration) async throws {
        let connection = connection
        let deadline = Task {
            try await Task.sleep(for: timeout)
            connection.cancel()
        }
        defer { deadline.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                connection.send(
                    content: data,
                    completion: .contentProcessed { error in
                        if let error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume()
                        }
                    })
            }
        } onCancel: {
            connection.cancel()
        }
    }

    package func read(maximumBytes: Int, timeout: Duration) async throws -> Data? {
        if received.isEmpty, ending == nil {
            try await waitForInput(timeout: timeout)
        }
        if !received.isEmpty {
            let chunk = Data(received.prefix(maximumBytes))
            received = Data(received.dropFirst(maximumBytes))
            return chunk
        }
        try ending?.get()
        return nil
    }

    package func close(timeout _: Duration) async throws {
        cancel()
    }

    package nonisolated func cancel() {
        connection.cancel()
    }

    private func waitForInput(timeout: Duration) async throws {
        lastReadID &+= 1
        let id = lastReadID
        let deadline = Task {
            try await Task.sleep(for: timeout)
            self.endWait(id, throwing: SSHError.timedOut)
        }
        defer { deadline.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                reader = (id, continuation)
                receive()
            }
        } onCancel: {
            Task { await self.endWait(id, throwing: CancellationError()) }
        }
    }

    private func endWait(_ id: UInt64, throwing error: any Error) {
        guard let reader, reader.id == id else { return }
        self.reader = nil
        reader.continuation.resume(throwing: error)
    }

    private func receive() {
        guard !isReceiving else { return }
        isReceiving = true
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.receiveChunkBytes) {
            [weak self] data, _, isComplete, error in
            Task { await self?.arrived(data, isComplete: isComplete, error: error) }
        }
    }

    private func arrived(_ data: Data?, isComplete: Bool, error: NWError?) {
        isReceiving = false
        if let data { received.append(data) }
        if let error {
            ending = .failure(error)
        } else if isComplete {
            ending = .success(())
        }
        guard let reader else { return }
        guard !received.isEmpty || ending != nil else {
            receive()
            return
        }
        self.reader = nil
        reader.continuation.resume()
    }
}
