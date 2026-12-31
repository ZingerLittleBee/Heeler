import Foundation
import Network
import Synchronization

/// The device's network changing under the app: Wi-Fi joined or left, the
/// cellular link coming or going, another network on the same interface.
package enum NetworkPathChanges {
    /// What tells one network path from the next.
    package struct Signature: Hashable, Sendable {
        package let isSatisfied: Bool
        package let interfaces: [String]
        package let gateways: [String]
        package let defaultInterface: String?

        package init(
            isSatisfied: Bool,
            interfaces: [String],
            gateways: [String],
            defaultInterface: String? = nil
        ) {
            self.isSatisfied = isSatisfied
            self.interfaces = interfaces
            self.gateways = gateways
            self.defaultInterface = defaultInterface
        }

        package init(_ path: NWPath) {
            self.init(
                isSatisfied: path.status == .satisfied,
                interfaces: path.availableInterfaces.map { "\($0.type):\($0.name)" },
                gateways: path.gateways.map { "\($0)" },
                defaultInterface: path.status == .satisfied ? path.availableInterfaces.first?.name : nil)
        }
    }

    private static let latestDefaultInterface = Mutex<String?>(nil)

    package static var currentDefaultInterface: String? {
        latestDefaultInterface.withLock { $0 }
    }

    /// Whether `next` is a change worth acting on. The first path the monitor
    /// reports is where the device already was.
    package static func isChange(from previous: Signature?, to next: Signature) -> Bool {
        guard let previous else { return false }
        return previous != next
    }

    package static func freshSignature(timeout: Duration = .milliseconds(500)) async -> Signature? {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "dev.bybee.heeler.network-path.fresh")
        let signature: Signature? = await withCheckedContinuation { continuation in
            let answered = Mutex(false)
            let answer: @Sendable (Signature?) -> Void = { value in
                let first = answered.withLock { done in
                    defer { done = true }
                    return !done
                }
                if first { continuation.resume(returning: value) }
            }
            monitor.pathUpdateHandler = { path in answer(Signature(path)) }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(timeout / .milliseconds(1)))) {
                answer(nil)
            }
        }
        monitor.cancel()
        return signature
    }

    package static func stream() -> AsyncStream<Signature> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let monitor = NWPathMonitor()
            let last = Mutex<Signature?>(nil)
            monitor.pathUpdateHandler = { path in
                let next = Signature(path)
                latestDefaultInterface.withLock { $0 = next.defaultInterface }
                let changed = last.withLock { previous in
                    defer { previous = next }
                    return isChange(from: previous, to: next)
                }
                if changed { continuation.yield(next) }
            }
            continuation.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "dev.bybee.heeler.network-path"))
        }
    }
}
