import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif
import UserNotifications
import HeelerCore

/// Which APNs environment this build's device tokens belong to — the `env`
/// field of the Notification Registration file contract. Debug builds run
/// under development provisioning, whose tokens only exist on the sandbox
/// APNs host; Release builds (TestFlight, App Store) get production tokens.
/// The system boundary of push bootstrap: iOS permission state and APNs
/// registration. A protocol so the store's state machine is testable; the
/// token itself still arrives through `UIApplicationDelegate` callbacks,
/// which `PushRegistrationDelegate` forwards into the store.
package protocol PushRegistrationClient: Sendable {
    func authorizationStatus() async -> UNAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    @MainActor func registerForRemoteNotifications()
}

package struct SystemPushRegistrationClient: PushRegistrationClient {
    package func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    package func requestAuthorization() async throws -> Bool {
        try await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])
    }

    @MainActor package func registerForRemoteNotifications() {
        #if canImport(UIKit)
        UIApplication.shared.registerForRemoteNotifications()
        #endif
    }
}

/// App-side push bootstrap (#71): asks for notification permission, registers
/// with APNs, and captures the device token that Notification Registration
/// (#72) will write to a Host. Apple says tokens can change between
/// launches, so `refresh` silently re-registers whenever permission already
/// exists instead of caching a token across runs.
@MainActor
@Observable
package final class PushRegistrationStore {
    package enum State: Equatable {
        /// Not probed yet this launch.
        case unknown
        /// iOS has never asked; the permission prompt is still available.
        case needsPermission
        case denied
        /// Registration is in flight; the token callback has not fired yet.
        case waitingForToken
        case registered(APNSDeviceToken)
        case failed(String)
    }

    package private(set) var state: State = .unknown

    private let client: any PushRegistrationClient
    private let environment: APNSEnvironment

    package init(
        client: any PushRegistrationClient = SystemPushRegistrationClient(),
        environment: APNSEnvironment = .current
    ) {
        self.client = client
        self.environment = environment
    }

    /// The captured token, once APNs has answered.
    package var deviceToken: APNSDeviceToken? {
        if case .registered(let token) = state { return token }
        return nil
    }

    /// Launch/foreground sync: re-register silently when permission already
    /// exists, otherwise just reflect where the user left the permission.
    package func refresh() async {
        switch await client.authorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            if case .registered = state { return }
            state = .waitingForToken
            client.registerForRemoteNotifications()
        case .denied:
            state = .denied
        case .notDetermined:
            state = .needsPermission
        @unknown default:
            state = .needsPermission
        }
    }

    /// The user-initiated step: show the iOS permission prompt, then register.
    package func enable() async {
        do {
            if try await client.requestAuthorization() {
                state = .waitingForToken
                client.registerForRemoteNotifications()
            } else {
                state = .denied
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    package func deviceTokenDidArrive(_ tokenData: Data) {
        state = .registered(APNSDeviceToken(tokenData: tokenData, environment: environment))
    }

    package func registrationDidFail(_ error: any Error) {
        state = .failed(error.localizedDescription)
    }
}
