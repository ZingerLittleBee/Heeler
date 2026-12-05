import CryptoKit
import Foundation
import HeelerCore
import HeelerChatCore
import HeelerTransport
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif

package struct HeelerSSHTransportBehaviorEnvironment: Sendable {
    package let host: String
    package let port: UInt16
    package let username: String
    package let deviceKey: Curve25519.Signing.PrivateKey
    package let rsaKey: RSAKey
    package let socketPath: String
    package let staleSocketPath: String
    package let wakeFailureStaleSocketPath: String
    package let countFilePath: String
    package let homePath: String
    package let jumpPort: UInt16
    package let targetHost: String
    package let targetPort: UInt16
    package let weakNetworkPort: UInt16?
    package let weakNetworkControlPort: UInt16?

    package static let current: HeelerSSHTransportBehaviorEnvironment? = {
        guard
            let directEncoded = ProcessInfo.processInfo.environment["HEELER_SSH_E2E_CONFIG"],
            let directData = Data(base64Encoded: directEncoded),
            let jumpEncoded = ProcessInfo.processInfo.environment["HEELER_SSH_JUMP_E2E_CONFIG"],
            let jumpData = Data(base64Encoded: jumpEncoded),
            let direct = try? JSONDecoder().decode(DirectFixture.self, from: directData),
            let jump = try? JSONDecoder().decode(JumpFixture.self, from: jumpData),
            let deviceKey = try? RealSSHFixture.deviceKey(seed: direct.deviceKeySeed),
            let rsaKeyData = Data(base64Encoded: direct.rsaKeyDER),
            let rsaKey = try? RSAKey(privateKeyDER: rsaKeyData)
        else { return nil }
        return HeelerSSHTransportBehaviorEnvironment(
            host: direct.host,
            port: direct.port,
            username: direct.username,
            deviceKey: deviceKey,
            rsaKey: rsaKey,
            socketPath: direct.socketPath,
            staleSocketPath: direct.staleSocketPath,
            wakeFailureStaleSocketPath: direct.wakeFailureStaleSocketPath,
            countFilePath: direct.countFilePath,
            homePath: direct.homePath,
            jumpPort: jump.jumpPort,
            targetHost: jump.targetHost,
            targetPort: jump.targetPort,
            weakNetworkPort: direct.weakNetworkPort,
            weakNetworkControlPort: direct.weakNetworkControlPort)
    }()

    package var credentials: SSHCredentials { .ed25519(deviceKey) }

    package func directSettings(
        socket: HerdrSocketLocation? = nil
    ) -> SSHTransportSettings {
        settings(
            host: host,
            port: port,
            credentials: credentials,
            jump: nil,
            socket: socket)
    }

    package func rsaSettings() -> SSHTransportSettings {
        settings(
            host: host,
            port: port,
            credentials: .rsaSHA512(rsaKey),
            jump: nil,
            socket: nil)
    }

    package func jumpRSASettings() -> SSHTransportSettings {
        let credentials = SSHCredentials.rsaSHA512(rsaKey)
        return settings(
            host: targetHost,
            port: targetPort,
            credentials: credentials,
            jump: SSHJumpSettings(
                host: host,
                port: Int(jumpPort),
                username: username,
                credentials: credentials),
            socket: nil)
    }

    package func jumpSettings(
        socket: HerdrSocketLocation? = nil
    ) -> SSHTransportSettings {
        let credentials = self.credentials
        return settings(
            host: targetHost,
            port: targetPort,
            credentials: credentials,
            jump: SSHJumpSettings(
                host: host,
                port: Int(jumpPort),
                username: username,
                credentials: credentials),
            socket: socket)
    }

    package func weakNetworkSettings(
        port: UInt16,
        socket: HerdrSocketLocation? = nil
    ) -> SSHTransportSettings {
        settings(
            host: host,
            port: port,
            credentials: credentials,
            jump: nil,
            socket: socket)
    }

    package func weakNetworkJumpSettings(port: UInt16) -> SSHTransportSettings {
        let credentials = self.credentials
        return settings(
            host: targetHost,
            port: targetPort,
            credentials: credentials,
            jump: SSHJumpSettings(
                host: host,
                port: Int(port),
                username: username,
                credentials: credentials),
            socket: nil)
    }

    package func directHost() -> HeelerCore.Host {
        HeelerCore.Host(
            name: "Fixture",
            address: host,
            port: Int(port),
            username: username,
            authMethod: .deviceKey)
    }

    package func jumpHost() -> HeelerCore.Host {
        HeelerCore.Host(
            name: "Fixture behind a Jump Host",
            address: targetHost,
            port: Int(targetPort),
            username: username,
            authMethod: .deviceKey,
            jumpAddress: host,
            jumpPort: Int(jumpPort))
    }

    private func settings(
        host: String,
        port: UInt16,
        credentials: SSHCredentials,
        jump: SSHJumpSettings?,
        socket: HerdrSocketLocation?
    ) -> SSHTransportSettings {
        var settings = SSHTransportSettings(
            host: host,
            port: Int(port),
            username: username,
            credentials: credentials,
            hostKeyPolicy: HostKeyPolicy(knownHosts: InMemoryKnownHostsStore()) { _ in true },
            socket: socket ?? .absolutePath(socketPath),
            jump: jump)
        settings.connectTimeout = RealSSHFixture.setupTimeout
        settings.sessionListCommand =
            "printf '%s\\n' '{\"sessions\":[{\"name\":\"fixture\","
            + "\"default\":true,\"running\":true}]}'"
        settings.agentDiscoveryCommand =
            "printf '__HEELER_AGENT_KIND__=codex\\n__HEELER_AGENT_KIND__=gemini\\n'"
        guard let quotedHome = RemoteShellPath.quotedAbsolute(homePath) else {
            return settings
        }
        settings.homeCommand =
            "/bin/sh -c 'printf \"__HEELER_HOME__=%s\\n\" \"$1\"' home \(quotedHome)"
        settings.attachCommand = "\(homePath)/.heeler-ci/fake-attach"
        settings.terminalAttachCommand = "\(homePath)/.heeler-ci/fake-attach"
        settings.stageDirectoryCommand =
            "/bin/sh -c 'umask 077; "
            + "directory=$(mktemp -d \"$1/heeler.XXXXXXXX\") || exit 1; "
            + "printf \"__HEELER_STAGE_DIR__=%s\\n\" \"$directory\"' stage \(quotedHome)/.heeler-ci"
        return settings
    }

    package var connectionCountCommand: String {
        let path = RemoteShellPath.quotedAbsolute(countFilePath) ?? "''"
        return "/bin/sh -c 'count=$(cat \"$1\"); "
            + "printf \"{\\\"sessions\\\":[{\\\"name\\\":\\\"count-%s\\\","
            + "\\\"default\\\":true,\\\"running\\\":true}]}\\n\" \"$count\"' count \(path)"
    }

    package func removeFileThenSessionListCommand(_ path: String) -> String {
        let quoted = RemoteShellPath.quotedAbsolute(path) ?? "''"
        return "/bin/sh -c 'rm -f \"$1\"; printf \"{\\\"sessions\\\":[]}\\n\"' reset \(quoted)"
    }

    package func countingHomeCommand(_ path: String) -> String {
        let quotedPath = RemoteShellPath.quotedAbsolute(path) ?? "''"
        let quotedHome = RemoteShellPath.quotedAbsolute(homePath) ?? "''"
        return "/bin/sh -c 'printf x >> \"$1\"; "
            + "printf \"__HEELER_HOME__=%s\\n\" \"$2\"' home \(quotedPath) \(quotedHome)"
    }

    package func failOnceHomeCommand(_ path: String) -> String {
        let quotedPath = RemoteShellPath.quotedAbsolute(path) ?? "''"
        let quotedHome = RemoteShellPath.quotedAbsolute(homePath) ?? "''"
        return "/bin/sh -c 'count=$(wc -c < \"$1\" 2>/dev/null || printf 0); "
            + "printf x >> \"$1\"; if [ \"$count\" -eq 0 ]; then "
            + "printf \"__HEELER_HOME__=relative\\n\"; else "
            + "printf \"__HEELER_HOME__=%s\\n\" \"$2\"; fi' home \(quotedPath) \(quotedHome)"
    }

    package func countAssertionCommand(_ path: String, expected: Int) -> String {
        let quoted = RemoteShellPath.quotedAbsolute(path) ?? "''"
        return "/bin/sh -c '[ \"$(wc -c < \"$1\")\" -eq \"$2\" ] && "
            + "printf \"__HEELER_AGENT_KIND__=codex\\n\"' count \(quoted) \(expected)"
    }

    package func resetStaleSocketCommand(_ path: String) -> String {
        let quoted = RemoteShellPath.quotedAbsolute(path) ?? "''"
        return "py=\"$HOME/.heeler-ci/python3\"; "
            + "[ -x \"$py\" ] || py=/usr/bin/python3; "
            + "\"$py\" -c 'import os,socket,sys; p=sys.argv[1]; "
            + "os.path.lexists(p) and os.unlink(p); s=socket.socket(socket.AF_UNIX); "
            + "s.bind(p); s.close()' \(quoted); "
            + "printf '%s\\n' '{\"sessions\":[]}'"
    }

    package var linkWakeCommand: String {
        let active = RemoteShellPath.quotedAbsolute(socketPath) ?? "''"
        return "rm -f \"$HERDR_SOCKET_PATH\"; "
            + "ln -s \(active) \"$HERDR_SOCKET_PATH\""
    }

    private struct DirectFixture: Decodable {
        let host: String
        let port: UInt16
        let username: String
        let deviceKeySeed: String
        let rsaKeyDER: String
        let socketPath: String
        let staleSocketPath: String
        let wakeFailureStaleSocketPath: String
        let countFilePath: String
        let homePath: String
        let weakNetworkPort: UInt16?
        let weakNetworkControlPort: UInt16?
    }

    private struct JumpFixture: Decodable {
        let jumpPort: UInt16
        let targetHost: String
        let targetPort: UInt16
    }
}

package struct WeakNetworkFixture: Sendable {
    package let environment: HeelerSSHTransportBehaviorEnvironment
    package let port: UInt16
    package let control: WeakNetworkProxyControl

    package static var current: WeakNetworkFixture? {
        guard
            let environment = HeelerSSHTransportBehaviorEnvironment.current,
            let port = environment.weakNetworkPort,
            let controlPort = environment.weakNetworkControlPort
        else { return nil }
        return WeakNetworkFixture(
            environment: environment,
            port: port,
            control: WeakNetworkProxyControl(host: environment.host, port: controlPort))
    }

    package func settings() -> SSHTransportSettings {
        environment.weakNetworkSettings(port: port)
    }

    package func jumpSettings() -> SSHTransportSettings {
        environment.weakNetworkJumpSettings(port: port)
    }
}

package enum ChangesFieldMeasurement {
    package static func timed<Value>(
        _ operation: () async throws -> Value
    ) async rethrows -> (Value, Duration) {
        let started = ContinuousClock.now
        let value = try await operation()
        return (value, started.duration(to: .now))
    }

    package static func milliseconds(_ duration: Duration) -> String {
        let components = duration.components
        let value = Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1e15
        return String(format: "%.0fms", value)
    }

    package static func spread(_ durations: [Duration]) -> String {
        let sorted = durations.sorted()
        guard let first = sorted.first, let last = sorted.last else { return "min=- median=- max=-" }
        return "min=\(milliseconds(first)) median=\(milliseconds(sorted[sorted.count / 2]))"
            + " max=\(milliseconds(last))"
    }
}
