import Darwin
import Foundation
import HeelerCore
import HeelerExtensionCore
import HeelerSSH

package enum RexTunnel {
    package static let flavor = "com.superlogical.tunnel.dial"
    package static let label = "heeler-tunnel"
    private static let chunkBytes = 32 * 1024

    package static func dial(
        _ path: String, in sessionID: String, on control: RexControlLink,
        openChannel: @escaping @Sendable () async throws -> any HeelerSSHAPIChannel
    ) async throws -> (stream: OverlayStream, carrying: Task<Void, Never>) {
        let address = try await makeBlock(dialing: path, in: sessionID, on: control)
        return try await dial(address, on: control, openChannel: openChannel)
    }

    package static func makeBlock(
        dialing path: String, in sessionID: String, on control: RexControlLink
    ) async throws -> RexPaneAddress {
        let made = try await control.call(RexLookup.newBlockMethod, payload: payload(dialing: path, in: sessionID))
            .result(JSONValue.self)
        guard let blockID = made["block_id"]?.stringValue else {
            throw TransportError.rexAnswerUnreadable(
                String(localized: "Rex opened a connection on the Host, but its answer did not name it."))
        }
        return RexPaneAddress(sessionID: sessionID, blockID: blockID)
    }

    package static func dial(
        _ address: RexPaneAddress, on control: RexControlLink,
        openChannel: @escaping @Sendable () async throws -> any HeelerSSHAPIChannel,
        upgrading: Task<WebSocketLink, any Error>? = nil, ticketing: Task<RexDataTicket, any Error>? = nil
    ) async throws -> (stream: OverlayStream, carrying: Task<Void, Never>) {
        do {
            let link = try await RexDataLink.open(
                session: address.sessionID, block: address.blockID, source: .tunnelConnection(),
                route: RexDataRoute(control: { control }, openChannel: openChannel),
                prepared: upgrading, ticketing: ticketing, parallelUpgrade: true)
            guard let ends = SocketPair() else {
                await link.disconnect()
                throw TransportError.channelFailed(detail: String(cString: strerror(errno)))
            }
            let carrying = Task {
                await carry(link, through: ends.near)
                await close(address, on: control)
            }
            return (OverlayStream(descriptor: ends.far) {}, carrying)
        } catch {
            await Task { await close(address, on: control) }.value
            throw error
        }
    }

    package static func leftovers(in sessionIDs: [String], on control: RexControlLink) async -> [RexPaneAddress] {
        await withTaskGroup(of: [RexPaneAddress].self) { group in
            for sessionID in sessionIDs {
                group.addTask {
                    let target = JSONValue.object(["session_id": .string(sessionID)])
                    guard
                        let listed = try? await control.call("session.list_blocks", payload: target)
                            .result(JSONValue.self),
                        let blocks = RexInventoryWire.blocks(listed)
                    else { return [] }
                    return blocks.map(\.facts).filter { isLeftover($0, of: control.clientID) }
                        .map { RexPaneAddress(sessionID: sessionID, blockID: $0.id) }
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    package static func close(_ leftovers: [RexPaneAddress], on control: RexControlLink) async {
        for (sessionID, blocks) in Dictionary(grouping: leftovers, by: \.sessionID) {
            let target = JSONValue.object(["session_id": .string(sessionID)])
            guard (try? await control.call("session.attach", payload: target)) != nil else { continue }
            for block in blocks { await close(block, on: control) }
        }
    }

    private static func isLeftover(_ block: RexInventoryWire.BlockFacts, of clientID: String?) -> Bool {
        guard block.flavor == flavor, block.label == label else { return false }
        return block.owner == nil || block.owner == clientID
    }

    private static func payload(dialing path: String, in sessionID: String) -> JSONValue {
        .object([
            "session_id": .string(sessionID), "flavor": .string(flavor), "label": .string(label),
            "options": .object(["path": .string(path)]),
        ])
    }

    package static func close(_ address: RexPaneAddress, on control: RexControlLink) async {
        _ = try? await control.call(
            RexLookup.closeBlockMethod, payload: RexLookup.blockPayload(address), deadline: .seconds(2))
    }

    private static func carry(_ link: RexDataLink, through end: SocketEnd) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                while let bytes = await end.read(maximumBytes: chunkBytes) {
                    guard (try? await link.send(bytes)) != nil else { return }
                }
            }
            group.addTask {
                while let bytes = try? await link.receive() {
                    guard await end.write(bytes) else { return }
                }
            }
            await group.next()
            end.shutDown()
            await link.close()
        }
        end.close()
    }
}

private struct SocketPair {
    let near: SocketEnd
    let far: Int32

    init?() {
        var descriptors: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else { return nil }
        for descriptor in descriptors {
            var on: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            var buffered: Int32 = 256 * 1024
            setsockopt(descriptor, SOL_SOCKET, SO_SNDBUF, &buffered, socklen_t(MemoryLayout<Int32>.size))
        }
        _ = fcntl(descriptors[0], F_SETFL, fcntl(descriptors[0], F_GETFL, 0) | O_NONBLOCK)
        far = descriptors[0]
        near = SocketEnd(descriptor: descriptors[1])
    }
}

private final class SocketEnd: Sendable {
    private let descriptor: Int32
    private let reads = DispatchQueue(label: "dev.bybee.heeler.rex-tunnel.reads", qos: .userInitiated)
    private let writes = DispatchQueue(label: "dev.bybee.heeler.rex-tunnel.writes", qos: .userInitiated)

    init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    func read(maximumBytes: Int) async -> Data? {
        await withCheckedContinuation { continuation in
            reads.async { [descriptor] in
                var bytes = Data(count: maximumBytes)
                let count = bytes.withUnsafeMutableBytes { buffer in
                    Self.uninterrupted { Darwin.read(descriptor, buffer.baseAddress, buffer.count) }
                }
                continuation.resume(returning: count > 0 ? Data(bytes.prefix(count)) : nil)
            }
        }
    }

    func write(_ bytes: Data) async -> Bool {
        await withCheckedContinuation { continuation in
            writes.async { [descriptor] in
                let isWritten = bytes.withUnsafeBytes { buffer in
                    var sent = 0
                    while sent < buffer.count {
                        let count = Self.uninterrupted {
                            Darwin.write(descriptor, buffer.baseAddress?.advanced(by: sent), buffer.count - sent)
                        }
                        guard count > 0 else { return false }
                        sent += count
                    }
                    return true
                }
                continuation.resume(returning: isWritten)
            }
        }
    }

    func shutDown() {
        shutdown(descriptor, SHUT_RDWR)
    }

    func close() {
        Darwin.close(descriptor)
    }

    private static func uninterrupted(_ call: () -> Int) -> Int {
        while true {
            let count = call()
            if count < 0, errno == EINTR { continue }
            return count
        }
    }
}
