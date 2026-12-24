import Foundation

package struct ConnectionStamp: Hashable, Sendable {
    package let path: NetworkPathChanges.Signature?
    package let overlayEpoch: UInt64?

    package init(path: NetworkPathChanges.Signature?, overlayEpoch: UInt64?) {
        self.path = path
        self.overlayEpoch = overlayEpoch
    }
}

package struct ParkedConnectionPolicy: Sendable {
    package static let defaultMaxAge: Duration = .seconds(600)

    package var probeTimeout: Duration
    package var maxAge: Duration
    package var stamp: @Sendable (any Transport) async -> ConnectionStamp

    package init(
        probeTimeout: Duration = EventsSession.networkChangeProbeTimeout,
        maxAge: Duration = ParkedConnectionPolicy.defaultMaxAge,
        stamp: @escaping @Sendable (any Transport) async -> ConnectionStamp
    ) {
        self.probeTimeout = probeTimeout
        self.maxAge = maxAge
        self.stamp = stamp
    }
}
