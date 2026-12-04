import Foundation
import HeelerSSH
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif

package enum TmuxSSHFailure: Error {
    case timeout
    case fixture(String)
}

/// The Swift side of `scripts/fixtures/tmux-ssh.py`, for every tmux Host suite
/// that runs over real SSH.
///
/// The fixture account has its own home and its own tmux directory, so no
/// socket here, `default` included, is ever the user's. The app never starts a
/// server: a test starts one over this fixture's own SSH connection, on a
/// socket in that directory, and `with` ends every server there by its `-S`
/// path before and after its body.
package struct TmuxSSHFixture: Sendable {
    package struct Configuration: Decodable, Sendable {
        package let tmuxFixture: Bool
        package let host: String
        package let port: UInt16
        package let username: String
        package let deviceKeySeed: String
        package let homePath: String
        /// Where the login shell finds tmux. The exec's own `PATH` has none.
        package let tmuxExecutable: String
        /// That tmux's version, as it names itself.
        package let tmuxVersion: String
        /// Before `tmuxExecutable` on the login shell's `PATH`, and empty.
        package let firstDirectory: String
        /// Where the login shell's `TMUX_TMPDIR` puts a named socket.
        package let socketDirectory: String
        /// Where the exec's own `TMUX_TMPDIR` would. Nothing listens there.
        package let execSocketDirectory: String

        package init(
            tmuxFixture: Bool,
            host: String,
            port: UInt16,
            username: String,
            deviceKeySeed: String,
            homePath: String,
            tmuxExecutable: String,
            tmuxVersion: String,
            firstDirectory: String,
            socketDirectory: String,
            execSocketDirectory: String
        ) {
            self.tmuxFixture = tmuxFixture
            self.host = host
            self.port = port
            self.username = username
            self.deviceKeySeed = deviceKeySeed
            self.homePath = homePath
            self.tmuxExecutable = tmuxExecutable
            self.tmuxVersion = tmuxVersion
            self.firstDirectory = firstDirectory
            self.socketDirectory = socketDirectory
            self.execSocketDirectory = execSocketDirectory
        }
    }

    private static let gate = E2EConcurrencyGate(maxShared: 4)

    package static var rawConfig: String? {
        let env = ProcessInfo.processInfo.environment
        if let dedicated = env["HEELER_TMUX_E2E_CONFIG"], !dedicated.isEmpty {
            return dedicated
        }
        if let fallback = env["HEELER_SSH_E2E_CONFIG"], !fallback.isEmpty {
            return fallback
        }
        return nil
    }

    package static var isConfigured: Bool {
        guard let raw = rawConfig,
            let data = Data(base64Encoded: raw),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return object["tmuxFixture"] as? Bool == true
    }

    package let configuration: Configuration
    package let connection: SSHConnection
    package let socketName: String

    package init(configuration: Configuration, connection: SSHConnection) {
        self.configuration = configuration
        self.connection = connection
        socketName = "h" + UUID().uuidString.lowercased().prefix(8)
    }

    package static func with(_ body: (TmuxSSHFixture) async throws -> Void) async throws {
        try await gate.withShared {
            let config = try decodeConfiguration()
            let connection = try await openControlConnection(config: config)
            let fixture = TmuxSSHFixture(configuration: config, connection: connection)
            do {
                try await body(fixture)
                try await fixture.cleanupOwnSockets()
                try await connection.close(timeout: .seconds(3))
            } catch {
                if (try? await fixture.cleanupOwnSockets()) == nil {
                    if let fallback = try? await openControlConnection(config: config) {
                        let cleanupFixture = TmuxSSHFixture(configuration: config, connection: fallback)
                        try? await cleanupFixture.cleanupOwnSockets()
                        try? await fallback.close(timeout: .seconds(3))
                    }
                }
                try? await connection.close(timeout: .seconds(3))
                throw error
            }
        }
    }

    package static func withExclusive(_ body: (TmuxSSHFixture) async throws -> Void) async throws {
        try await gate.withExclusive {
            let config = try decodeConfiguration()
            let connection = try await openControlConnection(config: config)
            let fixture = TmuxSSHFixture(configuration: config, connection: connection)
            var enteredBody = false
            do {
                try await fixture.reset()
                enteredBody = true
                try await body(fixture)
                try await fixture.reset()
                try await connection.close(timeout: .seconds(3))
            } catch {
                if enteredBody {
                    if (try? await fixture.reset()) == nil {
                        if let cleanupConnection = try? await openControlConnection(config: config) {
                            let cleanupFixture = TmuxSSHFixture(configuration: config, connection: cleanupConnection)
                            try? await cleanupFixture.reset()
                            try? await cleanupConnection.close(timeout: .seconds(3))
                        }
                    }
                }
                try? await connection.close(timeout: .seconds(3))
                throw error
            }
        }
    }

    private static func decodeConfiguration() throws -> Configuration {
        let raw = try #require(rawConfig)
        let data = try #require(Data(base64Encoded: raw))
        let config = try JSONDecoder().decode(Configuration.self, from: data)
        let root = URL(fileURLWithPath: config.homePath).deletingLastPathComponent().path
        for directory in [config.socketDirectory, config.execSocketDirectory] {
            guard directory.hasPrefix(root + "/"), !directory.hasPrefix("/tmp/tmux-"),
                !directory.hasPrefix("/private/tmp/tmux-")
            else { throw TmuxSSHFailure.fixture("\(directory) is not a directory of the fixture's own") }
        }
        return config
    }

    fileprivate static func openControlConnection(
        config: Configuration, attempts: Int = 3
    ) async throws -> SSHConnection {
        let key = DeviceKey(privateKey: try RealSSHFixture.deviceKey(seed: config.deviceKeySeed))
        let totalAttempts = max(1, attempts)
        for attempt in 1...totalAttempts {
            var opened: SSHConnection?
            do {
                let connection = try await SSHConnection.connect(
                    to: SSHEndpoint(host: config.host, port: config.port), timeout: RealSSHFixture.setupTimeout)
                opened = connection
                try await connection.authenticate(
                    username: config.username, publicKey: key.publicKeyBlob,
                    signer: { try key.privateKey.signature(for: $0) }, timeout: RealSSHFixture.setupTimeout)
                return connection
            } catch where attempt < totalAttempts && isTransientConnectTimeout(error) {
                if let opened {
                    try? await opened.close(timeout: .seconds(3))
                }
                continue
            } catch {
                if let opened {
                    try? await opened.close(timeout: .seconds(3))
                }
                throw error
            }
        }
        throw SSHError.timedOut
    }

    package static func connectWithRetry<T>(
        attempts: Int = 3, _ connect: () async throws -> T
    ) async throws -> T {
        let totalAttempts = max(1, attempts)
        for attempt in 1...totalAttempts {
            do {
                return try await connect()
            } catch where attempt < totalAttempts && isTransientConnectTimeout(error) {
                continue
            }
        }
        throw TransportError.timedOut
    }

    private static func isTransientConnectTimeout(_ error: any Error) -> Bool {
        if let sshError = error as? SSHError {
            return sshError == .timedOut
        }
        if let transportError = error as? TransportError {
            switch transportError {
            case .timedOut, .jumpHostFailed(.timedOut):
                return true
            default:
                return false
            }
        }
        return false
    }

    // MARK: The app's side

    package func settings(socketName: String? = nil, storedPaths: TmuxPaths? = nil) throws -> SSHTransportSettings {
        var result = SSHTransportSettings(
            host: configuration.host, port: Int(configuration.port), username: configuration.username,
            credentials: .ed25519(try RealSSHFixture.deviceKey(seed: configuration.deviceKeySeed)),
            hostKeyPolicy: HostKeyPolicy(knownHosts: InMemoryKnownHostsStore()) { _ in true },
            socket: .defaultSession)
        result.serverKind = .tmux
        result.tmuxSocketName = socketName ?? self.socketName
        result.tmuxPaths = storedPaths
        result.connectTimeout = RealSSHFixture.setupTimeout
        return result
    }

    package func connectTmux(socketName: String? = nil, storedPaths: TmuxPaths? = nil) async throws -> any TmuxTransport {
        let target = try settings(socketName: socketName, storedPaths: storedPaths)
        return try await Self.connectWithRetry {
            try await SSHTransportConnector().connectTmux(settings: target)
        }
    }

    package func connectSSH(socketName: String? = nil, storedPaths: TmuxPaths? = nil) async throws -> HeelerSSHTransport {
        let target = try settings(socketName: socketName, storedPaths: storedPaths)
        return try await Self.connectWithRetry {
            try await HeelerSSHTransport.connect(settings: target)
        }
    }

    /// What one fresh connection reads of the Host, and the paths it resolved.
    package func read(
        socketName: String? = nil, storedPaths: TmuxPaths? = nil
    ) async throws -> (status: Result<TmuxServerStatus, TransportError>, resolved: TmuxPaths?) {
        let transport = try await connectTmux(socketName: socketName, storedPaths: storedPaths)
        do {
            let status: Result<TmuxServerStatus, TransportError>
            do {
                status = .success(try await transport.status())
            } catch let error as TransportError {
                status = .failure(error)
            }
            let resolved = await transport.resolvedPaths()
            try await transport.close()
            return (status, resolved)
        } catch {
            try? await transport.close()
            throw error
        }
    }

    /// What an unconfirmed Host's one detection exec finds here.
    package func detect(typedSocket: String = "") async throws -> ServerKindDetection {
        var target = try settings()
        target.serverKind = .unconfirmed
        let detectionSettings = target
        let connection = try await Self.connectWithRetry {
            try await SSHTransportConnector().connectForDetection(settings: detectionSettings)
        }
        do {
            let found = try await ServerKindDetection.run(over: connection, session: typedSocket)
            try await connection.close()
            return found
        } catch {
            try? await connection.close()
            throw error
        }
    }

    // MARK: The Host's side, always by a socket path of the fixture's own

    package func socketPath(_ name: String? = nil) -> String {
        "\(configuration.socketDirectory)/\(name ?? socketName)"
    }

    /// What a Host confirmed on this socket stores.
    package func paths(_ name: String? = nil) throws -> TmuxPaths {
        try #require(TmuxPaths(executable: configuration.tmuxExecutable, socket: socketPath(name)))
    }

    package func run(_ command: String) async throws -> SSHExecResult {
        try await connection.execute(command, timeout: .seconds(45))
    }

    @discardableResult
    package func require(_ command: String) async throws -> String {
        let response = try await run(command)
        guard response.exitStatus == 0 else {
            throw TmuxSSHFailure.fixture("\(command): \(String(decoding: response.stderr, as: UTF8.self))")
        }
        return String(decoding: response.stdout, as: UTF8.self)
    }

    private func tmuxCommand(_ name: String?, _ words: [String], startsServer: Bool = false) -> String {
        ([configuration.tmuxExecutable] + (startsServer ? [] : ["-N"]) + ["-S", socketPath(name)] + words)
            .map(GitProbe.singleQuoted).joined(separator: " ")
    }

    /// Asks the server on a fixture socket. `-N`: asking never starts one.
    @discardableResult
    package func tmux(_ name: String? = nil, _ words: String...) async throws -> String {
        try await require(tmuxLine(words, on: name))
    }

    /// The command line of one ask, for words kept in a list.
    package func tmuxLine(_ words: [String], on name: String? = nil) -> String {
        tmuxCommand(name, words) + " </dev/null"
    }

    /// Starts a server with one session, the only way one starts here. It reads
    /// no configuration unless asked to, where `~/.tmux.conf` is the test's own.
    package func startServer(_ name: String? = nil, readingConfiguration: Bool = false) async throws {
        let words =
            (readingConfiguration ? [] : ["-f", "/dev/null"])
            + ["new-session", "-d", "-s", "main", "-x", "80", "-y", "24", "/bin/cat"]
        try await require(tmuxCommand(name, words, startsServer: true) + " </dev/null >/dev/null 2>&1")
        try await eventually { try await answers(name) }
    }

    package func answers(_ name: String? = nil) async throws -> Bool {
        try await run(tmuxCommand(name, ["display-message", "-p", "x"]) + " </dev/null >/dev/null 2>&1")
            .exitStatus == 0
    }

    package func stopServer(_ name: String? = nil) async throws {
        try await tmux(name, "kill-server")
        try await eventually { try await !answers(name) }
    }

    /// Kills the server outright, which leaves its socket file behind.
    package func killServer(_ name: String? = nil) async throws {
        let pid = try await serverInstance(name).pid
        try await require("kill -KILL \(pid)")
        try await eventually { try await !answers(name) }
    }

    package func serverInstance(_ name: String? = nil) async throws -> TmuxServerInstance {
        let fields = try await tmux(name, "display-message", "-p", "#{pid} #{start_time}")
            .split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, let pid = Int(fields[0]), let startTime = Int(fields[1]) else {
            throw TmuxSSHFailure.fixture("The server on \(socketPath(name)) did not name itself")
        }
        return TmuxServerInstance(pid: pid, startTime: startTime)
    }

    package func sessionNames(_ name: String? = nil) async throws -> [String] {
        try await tmux(name, "list-sessions", "-F", "#{session_name}")
            .split(separator: "\n").map(String.init).sorted()
    }

    /// Every process running the fixture's tmux or naming one of its sockets.
    package func tmuxProcesses() async throws -> Set<Int> {
        let listing = try await require("ps -axo pid=,command=")
        return Set(
            listing.split(separator: "\n").compactMap { line in
                let fields = line.split(separator: " ", maxSplits: 1)
                guard fields.count == 2 else { return nil }
                let command = fields[1]
                guard
                    command.hasPrefix(configuration.tmuxExecutable + " ")
                        || command.contains(configuration.socketDirectory + "/")
                        || command.contains(configuration.execSocketDirectory + "/")
                else { return nil }
                return Int(fields[0])
            })
    }

    /// The socket files in both of the fixture's tmux directories.
    package func socketFiles() async throws -> [String] {
        let directories = [configuration.socketDirectory, configuration.execSocketDirectory]
            .map(GitProbe.singleQuoted).joined(separator: " ")
        return try await require("for d in \(directories); do for f in \"$d\"/*; do [ -S \"$f\" ] && echo \"$f\"; done; done; true")
            .split(separator: "\n").map(String.init).sorted()
    }

    /// An executable at `path`, in a directory made for it.
    package func writeProgram(at path: String, _ body: String) async throws {
        let quoted = GitProbe.singleQuoted(path)
        try await require(
            "mkdir -p \"$(dirname \(quoted))\" && printf '%s\\n' \(GitProbe.singleQuoted(body)) > \(quoted) && chmod +x \(quoted)")
    }

    package func writeFile(at path: String, _ contents: String) async throws {
        try await require("printf '%s\\n' \(GitProbe.singleQuoted(contents)) > \(GitProbe.singleQuoted(path))")
    }

    package func exists(_ path: String) async throws -> Bool {
        try await run("test -e " + GitProbe.singleQuoted(path)).exitStatus == 0
    }

    /// A program named tmux that comes first on the login shell's `PATH` and
    /// only says which version it is, for a Host whose tmux is too old.
    package func withStandInTmux(versionLine: String, _ body: () async throws -> Void) async throws {
        try await writeProgram(
            at: "\(configuration.firstDirectory)/tmux",
            "#!/bin/sh\nif [ \"$1\" = -V ]; then echo \(GitProbe.singleQuoted(versionLine)); exit 0; fi\nexit 1")
        do {
            try await body()
            try await reset()
        } catch {
            try? await reset()
            throw error
        }
    }

    /// A Host with no tmux anywhere a login shell looks.
    package func hidingTmux(_ body: () async throws -> Void) async throws {
        let program = GitProbe.singleQuoted(configuration.tmuxExecutable)
        let aside = GitProbe.singleQuoted(Self.aside(configuration.tmuxExecutable))
        try await require("mv \(program) \(aside)")
        do {
            try await body()
            try await require("mv \(aside) \(program)")
        } catch {
            _ = try? await require("mv \(aside) \(program)")
            throw error
        }
    }

    private static func aside(_ path: String) -> String { path + ".aside" }

    /// Puts the fixture back as its script made it: tmux where it was, no
    /// stand-in, no configuration, and no server on any of its sockets.
    package func reset() async throws {
        let program = GitProbe.singleQuoted(configuration.tmuxExecutable)
        let aside = GitProbe.singleQuoted(Self.aside(configuration.tmuxExecutable))
        let directories = [configuration.socketDirectory, configuration.execSocketDirectory]
            .map(GitProbe.singleQuoted).joined(separator: " ")
        try await require(
            """
            [ ! -e \(aside) ] || mv \(aside) \(program)
            rm -f \(GitProbe.singleQuoted(configuration.firstDirectory))/*
            rm -f \(GitProbe.singleQuoted(configuration.homePath + "/.tmux.conf"))
            for d in \(directories); do
                for f in "$d"/*; do
                    [ -S "$f" ] || continue
                    \(program) -N -S "$f" kill-server </dev/null >/dev/null 2>&1 &
                    kp=$!
                    i=0
                    while kill -0 "$kp" 2>/dev/null && [ "$i" -lt 30 ]; do
                        sleep 0.1
                        i=$((i + 1))
                    done
                    kill -KILL "$kp" 2>/dev/null || true
                    wait "$kp" 2>/dev/null || true
                    rm -f "$f"
                done
            done
            true
            """)
        if try await waitUntilNoTmuxProcesses(within: .seconds(3)) {
            return
        }
        let lingering = try await tmuxProcesses().filter { $0 > 1 }.sorted()
        if !lingering.isEmpty {
            let pidList = lingering.map(String.init).joined(separator: " ")
            _ = try? await run("kill -TERM \(pidList) 2>/dev/null; true")
        }
        if try await waitUntilNoTmuxProcesses(within: .seconds(3)) {
            return
        }
        let stubborn = try await tmuxProcesses().filter { $0 > 1 }.sorted()
        if !stubborn.isEmpty {
            let pidList = stubborn.map(String.init).joined(separator: " ")
            _ = try? await run("kill -KILL \(pidList) 2>/dev/null; true")
        }
        _ = try? await run(
            """
            for d in \(directories); do
                for f in "$d"/*; do
                    [ -S "$f" ] || continue
                    rm -f "$f"
                done
            done
            true
            """)
        try await eventually { try await tmuxProcesses().isEmpty }
    }

    private func waitUntilNoTmuxProcesses(within timeout: Duration) async throws -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if try await tmuxProcesses().isEmpty {
                return true
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        return try await tmuxProcesses().isEmpty
    }

    package func cleanupOwnSockets() async throws {
        let program = GitProbe.singleQuoted(configuration.tmuxExecutable)
        let prefix = GitProbe.singleQuoted("\(configuration.socketDirectory)/\(socketName)")
        try await require(
            """
            for f in \(prefix) \(prefix)-*; do
                [ -S "$f" ] || continue
                \(program) -N -S "$f" kill-server </dev/null >/dev/null 2>&1 &
                kp=$!
                i=0
                while kill -0 "$kp" 2>/dev/null && [ "$i" -lt 30 ]; do
                    sleep 0.05
                    i=$((i + 1))
                done
                kill -KILL "$kp" 2>/dev/null || true
                wait "$kp" 2>/dev/null || true
                rm -f "$f"
            done
            true
            """)
    }

    package func eventually(
        within timeout: Duration = .seconds(20),
        _ predicate: @Sendable () async throws -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if try await predicate() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TmuxSSHFailure.timeout
    }

    package init(
        configuration: Configuration,
        connection: SSHConnection,
        socketName: String
    ) {
        self.configuration = configuration
        self.connection = connection
        self.socketName = socketName
    }
}
