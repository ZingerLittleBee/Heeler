import CryptoKit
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

/// The opt-in Linux Host that `scripts/verify-changes-linux-host.sh` runs in a
/// local container (#395): Debian git behind OpenSSH, with one account whose
/// login shell is fish and one whose login shell is POSIX sh.
///
/// The script hands its coordinates to the Simulator's launchd environment as
/// `HEELER_LINUX_HOST_E2E_CONFIG`, the way the merge gate hands over its own
/// fixtures. Nothing in CI sets it, so on a machine without Docker the field
/// suite simply has no Linux Hosts to visit.
package struct LinuxHostFixture: Sendable {
    package struct Account: Sendable, Decodable {
        package let username: String
        /// The account's login shell, named for the test's own labels.
        package let loginShell: String

        package init(
            username: String,
            loginShell: String
        ) {
            self.username = username
            self.loginShell = loginShell
        }
    }

    package let host: String
    package let port: UInt16
    package let accounts: [Account]
    package let deviceKey: Curve25519.Signing.PrivateKey

    package static let current: LinuxHostFixture? = {
        guard
            let encoded = ProcessInfo.processInfo.environment["HEELER_LINUX_HOST_E2E_CONFIG"],
            let data = Data(base64Encoded: encoded),
            let configuration = try? JSONDecoder().decode(Configuration.self, from: data),
            let deviceKey = try? RealSSHFixture.deviceKey(seed: configuration.deviceKeySeed)
        else { return nil }
        return LinuxHostFixture(
            host: configuration.host,
            port: configuration.port,
            accounts: configuration.accounts,
            deviceKey: deviceKey)
    }()

    /// Changes reads need no herdr, so the socket is never dialled.
    package func settings(for account: Account) -> SSHTransportSettings {
        SSHTransportSettings(
            host: host,
            port: Int(port),
            username: account.username,
            credentials: .ed25519(deviceKey),
            hostKeyPolicy: HostKeyPolicy(knownHosts: InMemoryKnownHostsStore()) { _ in true },
            socket: .absolutePath("/nonexistent/heeler-linux-host.sock"))
    }

    private struct Configuration: Decodable {
        package let host: String
        package let port: UInt16
        package let accounts: [Account]
        package let deviceKeySeed: String
    }

    package init(
        host: String,
        port: UInt16,
        accounts: [Account],
        deviceKey: Curve25519.Signing.PrivateKey
    ) {
        self.host = host
        self.port = port
        self.accounts = accounts
        self.deviceKey = deviceKey
    }
}
