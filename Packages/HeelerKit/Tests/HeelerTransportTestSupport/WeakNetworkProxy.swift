import Darwin
import Foundation
import HeelerCore
import HeelerChatCore
import HeelerTransport
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif

/// One impairment recipe for `scripts/fixtures/weak-network-proxy.py`.
///
/// Parameters and the per-connection jitter seed are fixed. Receive boundaries
/// and scheduling still vary with the OS; the jitter sequence repeats for the
/// same boundaries. Propagation is scheduled on receipt and can overlap across
/// chunks, while the byte budget and destination write limit remain bounded.
///
/// Applying a profile to a live link keeps the propagation delay of bytes the
/// proxy already holds, but meters and fragments those bytes under the new
/// budget. Restoring bandwidth therefore also releases bytes queued under a
/// starved profile, including a write still waiting for budget.
package struct WeakNetworkProfile: Sendable, Codable, Equatable {
    /// Delivery delay scheduled from each chunk's receipt, overlapping later chunks.
    package var latencyMillis: Double = 0
    package var jitterMillis: Double = 0
    package var jitterSeed: Int = 0
    /// Token-bucket cap per direction; zero leaves the link unmetered.
    package var bandwidthBytesPerSecond: Int = 0
    /// Largest single write onto the destination socket. Small values force
    /// the peer through many partial reads and EAGAIN cycles.
    package var segmentBytes: Int = 0

    /// A link that is slow and choppy but still workable: roughly a poor
    /// mobile connection. Sized so the product's default 15 s request deadline
    /// stays comfortable, since these tests are about correctness under
    /// degradation rather than about the deadline.
    package static let degraded = WeakNetworkProfile(
        latencyMillis: 40,
        jitterMillis: 15,
        jitterSeed: 7,
        bandwidthBytesPerSecond: 256 * 1_024,
        segmentBytes: 512)

    /// Barely alive: enough for a handshake, not enough to finish much else
    /// promptly. Fragmentation is aggressive so partial reads dominate.
    package static let severe = WeakNetworkProfile(
        latencyMillis: 120,
        jitterMillis: 40,
        jitterSeed: 11,
        bandwidthBytesPerSecond: 16 * 1_024,
        segmentBytes: 128)

    /// A hard rate limit no request can finish under. Used to produce a real
    /// bandwidth-starvation timeout rather than a scripted hang.
    package static let starved = WeakNetworkProfile(
        latencyMillis: 50,
        bandwidthBytesPerSecond: 64,
        segmentBytes: 32)

    package init(
        latencyMillis: Double = 0,
        jitterMillis: Double = 0,
        jitterSeed: Int = 0,
        bandwidthBytesPerSecond: Int = 0,
        segmentBytes: Int = 0
    ) {
        self.latencyMillis = latencyMillis
        self.jitterMillis = jitterMillis
        self.jitterSeed = jitterSeed
        self.bandwidthBytesPerSecond = bandwidthBytesPerSecond
        self.segmentBytes = segmentBytes
    }
}

package struct WeakNetworkProxyStats: Sendable, Equatable {
    package var acceptedConnections: Int
    package var liveConnections: Int
    package var cutConnections: Int
    package var bytesToServer: Int
    package var bytesToClient: Int

    package init(
        acceptedConnections: Int,
        liveConnections: Int,
        cutConnections: Int,
        bytesToServer: Int,
        bytesToClient: Int
    ) {
        self.acceptedConnections = acceptedConnections
        self.liveConnections = liveConnections
        self.cutConnections = cutConnections
        self.bytesToServer = bytesToServer
        self.bytesToClient = bytesToClient
    }
}

package enum WeakNetworkProxyError: Error, Equatable {
    case unreachable(String)
    case rejected(String)
}

/// Control client for the impairment proxy the merge fixture puts in front of
/// the fixture sshd. One JSON request line per connection, one response line
/// back — the same shape as the herdr API socket.
package struct WeakNetworkProxyControl: Sendable {
    package let host: String
    package let port: UInt16

    private static let queue = DispatchQueue(
        label: "dev.bybee.heeler.weak-network-control",
        qos: .userInitiated)
    private static let socketTimeoutSeconds = 15
    private static let maxAttempts = 3
    private static let retryDelays: [Duration] = [.milliseconds(200), .milliseconds(500)]

    /// Puts a profile in force and proves it landed.
    ///
    /// A proxy that accepted the request and ignored it would look identical to
    /// one that applied it, and four of the seven weak-network tests would pass
    /// over an undegraded link. Comparing the echoed profile against what was
    /// sent is what closes that: the impairment is verified, not assumed.
    package func apply(_ profile: WeakNetworkProfile) async throws {
        let response = try await send(ControlRequest(command: "profile", profile: profile))
        guard let applied = response.profile else {
            throw WeakNetworkProxyError.rejected("the proxy echoed no profile")
        }
        guard applied == profile else {
            throw WeakNetworkProxyError.rejected(
                "the proxy applied \(applied) rather than \(profile)")
        }
    }

    /// Restores pass-through forwarding and zeroes the byte counters.
    package func reset() async throws {
        _ = try await send(ControlRequest(command: "reset"))
    }

    /// Severs every live proxied connection abruptly, so the peer sees RST
    /// rather than an orderly close. Returns how many were cut.
    @discardableResult
    package func cut() async throws -> Int {
        try await send(ControlRequest(command: "cut"), retryAfterWrite: false).cutConnections ?? 0
    }

    package func stats() async throws -> WeakNetworkProxyStats {
        let response = try await send(ControlRequest(command: "stats"))
        return WeakNetworkProxyStats(
            acceptedConnections: response.acceptedConnections ?? 0,
            liveConnections: response.liveConnections ?? 0,
            cutConnections: response.cutConnections ?? 0,
            bytesToServer: response.bytesToServer ?? 0,
            bytesToClient: response.bytesToClient ?? 0)
    }

    private func send(
        _ request: ControlRequest,
        retryAfterWrite: Bool = true
    ) async throws -> ControlResponse {
        let payload = try JSONEncoder().encode(request) + Data("\n".utf8)
        let host = self.host
        let port = self.port
        var attempt = 0
        while true {
            do {
                let line: Data = try await withCheckedThrowingContinuation { continuation in
                    Self.queue.async {
                        continuation.resume(with: Result {
                            try Self.exchange(payload, host: host, port: port)
                        })
                    }
                }
                let response = try JSONDecoder().decode(ControlResponse.self, from: line)
                if let error = response.error {
                    throw WeakNetworkProxyError.rejected(error)
                }
                return response
            } catch let failure as ExchangeFailure {
                let canRetry = attempt + 1 < Self.maxAttempts && (!failure.afterWrite || retryAfterWrite)
                guard canRetry else {
                    throw failure.error
                }
                let delay = Self.retryDelays[min(attempt, Self.retryDelays.count - 1)]
                attempt += 1
                try await Task.sleep(for: delay)
            }
        }
    }

    private static func exchange(_ payload: Data, host: String, port: UInt16) throws -> Data {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            let code = errno
            throw ExchangeFailure(
                error: .unreachable("socket() failed with errno \(code)"),
                afterWrite: false)
        }
        defer { close(descriptor) }

        var one: Int32 = 1
        let int32Size = socklen_t(MemoryLayout<Int32>.size)
        _ = setsockopt(descriptor, IPPROTO_TCP, TCP_NODELAY, &one, int32Size)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, int32Size)

        var limit = timeval(tv_sec: socketTimeoutSeconds, tv_usec: 0)
        let limitSize = socklen_t(MemoryLayout<timeval>.size)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &limit, limitSize)
        _ = setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &limit, limitSize)

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            throw ExchangeFailure(
                error: .unreachable("\(host) is not an IPv4 address"),
                afterWrite: false)
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            let code = errno
            throw ExchangeFailure(
                error: .unreachable("connect() failed with errno \(code)"),
                afterWrite: false)
        }

        var sent = 0
        try payload.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            while sent < buffer.count {
                let written = write(descriptor, base + sent, buffer.count - sent)
                if written > 0 {
                    sent += written
                    continue
                }
                let code = errno
                if written < 0 && code == EINTR {
                    continue
                }
                throw ExchangeFailure(
                    error: .unreachable("write() failed with errno \(code)"),
                    afterWrite: sent > 0)
            }
        }

        var line = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while !line.contains(UInt8(ascii: "\n")) {
            let received = read(descriptor, &buffer, buffer.count)
            if received > 0 {
                line.append(contentsOf: buffer[0..<received])
                continue
            }
            if received == 0 {
                throw ExchangeFailure(
                    error: .unreachable("the control port closed early (EOF after \(line.count) bytes)"),
                    afterWrite: true)
            }
            let code = errno
            if code == EINTR {
                continue
            }
            if code == EAGAIN || code == EWOULDBLOCK {
                throw ExchangeFailure(
                    error: .unreachable("read() timed out after \(socketTimeoutSeconds)s (errno \(code))"),
                    afterWrite: true)
            }
            throw ExchangeFailure(
                error: .unreachable("read() failed with errno \(code)"),
                afterWrite: true)
        }
        return line
    }

    private struct ExchangeFailure: Error {
        package let error: WeakNetworkProxyError
        package let afterWrite: Bool
    }

    private struct ControlRequest: Encodable {
        package let command: String
        package var profile: WeakNetworkProfile?
    }

    private struct ControlResponse: Decodable {
        package var ok: Bool?
        package var error: String?
        package var profile: WeakNetworkProfile?
        package var cutConnections: Int?
        package var acceptedConnections: Int?
        package var liveConnections: Int?
        package var bytesToServer: Int?
        package var bytesToClient: Int?
    }

    package init(
        host: String,
        port: UInt16
    ) {
        self.host = host
        self.port = port
    }
}

/// How many file descriptors this process currently holds open.
///
/// A leak instrument rather than a diagnostic: an SSH session that fails to
/// reclaim its socket, its SFTP handles, or its pipes shows up here as growth
/// proportional to the number of rounds, which no amount of one-off warm-up
/// allocation can imitate.
package enum OpenFileDescriptorCount {
    package static var current: Int {
        var limit = rlimit()
        // Descriptors are dense from zero, and the cap can be unlimited, so
        // scan a bounded window rather than the reported soft limit.
        let ceiling = getrlimit(RLIMIT_NOFILE, &limit) == 0
            ? Int(min(limit.rlim_cur, 8_192))
            : 1_024
        var open = 0
        for descriptor in 0..<Int32(ceiling) where fcntl(descriptor, F_GETFD) != -1 {
            open += 1
        }
        return open
    }
}
