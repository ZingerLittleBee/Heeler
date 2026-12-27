import Foundation
import HeelerCore
import HeelerDomain
import Synchronization
import UserNotifications

extension HeelerCore.Host {
    package static func fixture(
        id: UUID = UUID(),
        name: String = "",
        address: String = "host.example",
        username: String = "dev",
        authMethod: AuthMethod = .deviceKey
    ) -> HeelerCore.Host {
        HeelerCore.Host(id: id, name: name, address: address, username: username, authMethod: authMethod)
    }
}

package final class ScriptedPushRegistrationClient: PushRegistrationClient {
    package struct Failure: Error {
        package init() {}
    }

    private let scriptedStatus = Mutex<UNAuthorizationStatus>(.notDetermined)
    private let scriptedGrant = Mutex<Result<Bool, any Error>>(.success(false))
    private let registerCalls = Mutex<Int>(0)

    package init() {}

    package var status: UNAuthorizationStatus {
        get { scriptedStatus.withLock { $0 } }
        set { scriptedStatus.withLock { $0 = newValue } }
    }

    package var grantResult: Result<Bool, any Error> {
        get { scriptedGrant.withLock { $0 } }
        set { scriptedGrant.withLock { $0 = newValue } }
    }

    package var registerCallCount: Int {
        registerCalls.withLock { $0 }
    }

    package func authorizationStatus() async -> UNAuthorizationStatus {
        status
    }

    package func requestAuthorization() async throws -> Bool {
        try grantResult.get()
    }

    package func registerForRemoteNotifications() {
        registerCalls.withLock { $0 += 1 }
    }
}

package actor ScriptedTransportProvider: NotificationTransportProvider {
    private var transports: [HeelerCore.Host.ID: any Transport]

    package init(transports: [HeelerCore.Host.ID: any Transport]) {
        self.transports = transports
    }

    package func setTransport(_ transport: (any Transport)?, for hostID: HeelerCore.Host.ID) {
        transports[hostID] = transport
    }

    package func withNotificationTransport<Value: Sendable>(
        for hostID: HeelerCore.Host.ID,
        _ operation: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        guard let transport = transports[hostID] else {
            throw TransportError.sshUnreachable(detail: "The Host is not connected.")
        }
        return try await operation(transport)
    }
}
