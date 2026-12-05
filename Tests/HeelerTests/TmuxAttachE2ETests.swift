import Foundation
import GhosttyTerminal
import Testing

@testable import Heeler

@Suite("tmux real SSH attach", .enabled(if: RealSSHFixture.gate(TmuxSSHFixture.isConfigured),
    "requires scripts/fixtures/tmux-ssh.py"), E2ESuiteScope())
struct TmuxAttachE2ETests {
    private static let endOfTyping = "#end"

    @MainActor
    private func console(
        over fixture: TmuxSSHFixture, on defaults: UserDefaults
    ) throws -> (ConsoleStore, Host) {
        let pace = Duration.milliseconds(200)
        let host = Host(
            address: fixture.configuration.host, port: Int(fixture.configuration.port),
            username: fixture.configuration.username, serverKind: .tmux, sessionName: fixture.socketName,
            tmuxPaths: try fixture.paths())
        let store = ConsoleStore(
            pins: PinnedAgentsStore(defaults: defaults),
            makeSession: { _, subscriptions in
                EventsSession(
                    subscriptions: subscriptions,
                    connect: { throw TransportError.sshUnreachable(detail: "not a Herdr TUI Host") },
                    keepalive: nil)
            },
            makeTmuxSession: { host in
                TmuxHostSession(
                    storedPaths: host.storedTmuxPaths,
                    connect: { paths in
                        try await fixture.connectTmux(storedPaths: paths)
                    },
                    reconnectPolicy: ReconnectPolicy(initialDelay: pace, multiplier: 1, maxDelay: pace),
                    keepalive: KeepalivePolicy(interval: pace))
            },
            coreHostMemory: HerdrCoreHostMemory(defaults: defaults))
        return (store, host)
    }

    private func followingPane(
        _ words: [String], on fixture: TmuxSSHFixture
    ) async throws -> (pane: String, file: String) {
        let file = "\(fixture.configuration.homePath)/pane-\(UUID().uuidString.prefix(8)).out"
        try await fixture.require(": > " + GitProbe.singleQuoted(file))
        let pane = try await fixture.require(
            fixture.tmuxLine(words + ["-P", "-F", "#{pane_id}", "/usr/bin/tail", "-n", "+1", "-f", file]))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(TmuxAttachScript.isPaneID(pane))
        return (pane, file)
    }

    private func append(_ format: String, to file: String, on fixture: TmuxSSHFixture) async throws {
        try await fixture.require("printf \(GitProbe.singleQuoted(format)) >> \(GitProbe.singleQuoted(file))")
    }

    private func waitUntilShown(_ text: String, in pane: String, on fixture: TmuxSSHFixture) async throws {
        try await fixture.eventually {
            try await fixture.tmux(nil, "capture-pane", "-p", "-t", pane).contains(text)
        }
    }

    private func request(for pane: String, on fixture: TmuxSSHFixture) async throws -> TerminalAttachRequest {
        var request = TerminalAttachRequest(target: .terminal(pane), surfaceHasHistory: false, cols: 80, rows: 24)
        request.coreID = try await fixture.serverInstance().id
        return request
    }

    private func read(
        until text: String, from output: inout AsyncThrowingStream<Data, any Error>.Iterator
    ) async throws -> String {
        try await read(from: &output) { $0.contains(text) }
    }

    private func read(
        from output: inout AsyncThrowingStream<Data, any Error>.Iterator, until done: (String) -> Bool
    ) async throws -> String {
        var read = ""
        while !done(read) {
            guard let bytes = try await output.next() else { break }
            read += String(decoding: bytes, as: UTF8.self)
        }
        return read
    }

    private func attachSessions(on fixture: TmuxSSHFixture) async throws -> [String] {
        try await fixture.sessionNames().filter { $0.hasPrefix(TmuxAttachScript.sessionPrefix) }
    }

    private func clients(on fixture: TmuxSSHFixture) async throws -> [String] {
        try await fixture.tmux(nil, "list-clients", "-F", "#{client_session} #{client_control_mode} #{client_flags}")
            .split(separator: "\n").map(String.init)
    }

    private func windowDimensions(_ target: String, on fixture: TmuxSSHFixture) async throws -> String {
        try await fixture.tmux(nil, "display-message", "-p", "-t", target, "#{window_width}x#{window_height}")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func typed(into file: String, on fixture: TmuxSSHFixture) async throws -> String {
        let end = Self.hex(Data(Self.endOfTyping.utf8))
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var read = ""
        repeat {
            if !read.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
            read = try await fixture.require("od -An -tx1 -v \(GitProbe.singleQuoted(file)) | tr -d ' \\n'")
        } while !read.hasSuffix(end) && ContinuousClock.now < deadline
        return read
    }

    private static func hex(_ bytes: Data) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private struct DesktopClient: Sendable {
        let pid: Int
        let fixture: TmuxSSHFixture

        func stop() async {
            _ = try? await fixture.run("kill \(pid) 2>/dev/null; true")
            try? await fixture.eventually {
                let ps = (try? await fixture.require("ps -p \(pid) -o pid= || true")) ?? ""
                return ps.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }

    private func attachDesktopClient(
        to target: String, windowColumns: Int, windowRows: Int, on fixture: TmuxSSHFixture
    ) async throws -> DesktopClient {
        let home = fixture.configuration.homePath
        let program = "\(home)/bin/desktop-client-\(fixture.socketName)"
        try await fixture.writeProgram(
            at: program,
            """
            #!/usr/bin/python3
            import fcntl, os, pty, signal, struct, subprocess, sys, termios
            tmux_exec, sock, target, cols, rows, pid_file = sys.argv[1:7]
            if os.fork() > 0:
                os._exit(0)
            os.setsid()
            devnull = os.open("/dev/null", os.O_RDWR)
            for fd in (0, 1, 2):
                os.dup2(devnull, fd)
            if devnull > 2:
                os.close(devnull)
            master, slave = pty.openpty()
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", int(rows), int(cols), 0, 0))
            env = {
                "HOME": os.environ["HOME"],
                "TMUX_TMPDIR": os.environ["TMUX_TMPDIR"],
                "TERM": "xterm-256color",
                "PATH": "/usr/bin:/bin",
            }
            child = subprocess.Popen(
                [tmux_exec, "-N", "-S", sock, "attach-session", "-t", target],
                stdin=slave, stdout=slave, stderr=slave, env=env, start_new_session=True,
            )
            os.close(slave)
            def shutdown(_sig, _frame):
                try:
                    child.terminate()
                except OSError:
                    pass
                try:
                    os.close(master)
                except OSError:
                    pass
                os._exit(0)
            for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
                signal.signal(sig, shutdown)
            with open(pid_file, "w") as handle:
                handle.write(f"{os.getpid()}\\n")
            try:
                while os.read(master, 16384):
                    pass
            except OSError:
                pass
            try:
                os.close(master)
            except OSError:
                pass
            child.wait()
            """)
        let pidFile = "\(home)/desktop-\(UUID().uuidString.prefix(8)).pid"
        let ptyRows = windowRows + 1
        let command = [
            "/usr/bin/python3", program, fixture.configuration.tmuxExecutable, fixture.socketPath(),
            target, "\(windowColumns)", "\(ptyRows)", pidFile,
        ].map(GitProbe.singleQuoted).joined(separator: " ")
        do {
            try await fixture.require(command)
            try await fixture.eventually {
                guard try await fixture.exists(pidFile) else { return false }
                let clients = try await fixture.tmux(
                    nil, "list-clients", "-F", "#{client_control_mode} #{client_width}x#{client_height}")
                return clients.contains("0 \(windowColumns)x\(ptyRows)\n")
            }
            let pidText = try await fixture.require("cat " + GitProbe.singleQuoted(pidFile))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let pid = try #require(Int(pidText))
            return DesktopClient(pid: pid, fixture: fixture)
        } catch {
            if let pidText = try? await fixture.require("cat \(GitProbe.singleQuoted(pidFile)) 2>/dev/null || true"),
                let pid = Int(pidText.trimmingCharacters(in: .whitespacesAndNewlines))
            {
                await DesktopClient(pid: pid, fixture: fixture).stop()
            }
            throw error
        }
    }

    @Test("an Attach watches one Pane through a session of its own, which ends with it")
    func anAttachWatchesAPaneThroughASessionOfItsOwn() async throws {
        try await TmuxSSHFixture.with { fixture in
            try await fixture.startServer()
            let (pane, file) = try await followingPane(["new-window", "-d", "-t", "main:", "-n", "watched"], on: fixture)
            let window = try await fixture.tmux(nil, "display-message", "-p", "-t", pane, "#{window_id}")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let (other, otherFile) = try await followingPane(["split-window", "-d", "-t", pane], on: fixture)
            try await append((1...40).map { "line \($0)\\n" }.joined(), to: file, on: fixture)
            try await waitUntilShown("line 40", in: pane, on: fixture)

            let transport = try await fixture.connectTmux(storedPaths: try fixture.paths())
            do {
                let session = try await transport.attachPane(pane, request: try await request(for: pane, on: fixture))
                var output = session.output.makeAsyncIterator()
                let painted = try await read(until: "line 40", from: &output)
                #expect(painted.hasPrefix(TmuxPanePaint.reset))
                #expect(painted.contains("line 1\r\n"))

                let mine = try #require(try await attachSessions(on: fixture).first)
                #expect(try await fixture.sessionNames() == ["main", mine].sorted())
                let target = "=\(mine):"
                #expect(try await fixture.tmux(nil, "show-options", "-v", "-t", target, "@heeler-attach") == "\(pane)\n")
                #expect(try await fixture.tmux(nil, "show-options", "-v", "-t", target, "destroy-unattached") == "off\n")
                #expect(try await fixture.tmux(nil, "show-options", "-v", "-t", target, "detach-on-destroy") == "on\n")
                #expect(try await fixture.tmux(nil, "list-windows", "-t", "=\(mine)", "-F", "#{window_id}") == "\(window)\n")
                let client = try #require(try await clients(on: fixture).first)
                #expect(try await clients(on: fixture).count == 1)
                #expect(client.hasPrefix("\(mine) 1 "))
                #expect(client.contains("pause-after=\(TmuxSSHTransport.pauseAfter)"))

                let bare = try await fixture.tmux(nil, "-C", "attach")
                #expect(bare.contains("%session-changed $0 main\n"))

                try await append("elsewhere\\n", to: otherFile, on: fixture)
                try await waitUntilShown("elsewhere", in: other, on: fixture)
                try await append("fresh\\n", to: file, on: fixture)
                let live = try await read(until: "fresh", from: &output)
                #expect(!live.contains("elsewhere"))
                #expect(!live.contains(TmuxPanePaint.reset))

                await session.end()
                try await fixture.eventually { try await fixture.sessionNames() == ["main"] }
                #expect(try await clients(on: fixture).isEmpty)
                let panes = try await fixture.tmux(nil, "list-panes", "-a", "-F", "#{pane_id}")
                #expect(panes.contains("\(pane)\n") && panes.contains("\(other)\n"))
                try await transport.close()
            } catch {
                try? await transport.close()
                throw error
            }
        }
    }

    @Test("hiding a retained Attach turns on ignore-size and hands the window back; showing it again takes the size back")
    func hidingARetainedAttachHandsTheWindowBackAndShowingTakesItAgain() async throws {
        try await TmuxSSHFixture.with { fixture in
            try await fixture.startServer()
            let (pane, file) = try await followingPane(["new-window", "-t", "main:", "-n", "retained"], on: fixture)
            try await append("retained ready\\n", to: file, on: fixture)
            try await waitUntilShown("retained ready", in: pane, on: fixture)
            let desktop = try await attachDesktopClient(to: "main", windowColumns: 150, windowRows: 44, on: fixture)
            do {
                try await fixture.eventually { try await windowDimensions(pane, on: fixture) == "150x44" }
                try await exerciseRetentionHandBack(pane, desktop: desktop, on: fixture)
                await desktop.stop()
            } catch {
                await desktop.stop()
                throw error
            }
        }
    }

    @MainActor
    private func exerciseRetentionHandBack(
        _ pane: String, desktop: DesktopClient, on fixture: TmuxSSHFixture
    ) async throws {
        let suite = "tmux-e2e-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (store, host) = try console(over: fixture, on: defaults)
        store.setHosts([host])
        await store.resume()
        let attach = AttachTerminalStore(
            target: .terminal(pane), runTerminal: store.terminalRunner(for: host.id, keepingTo: store.corePin(on: host.id)))
        do {
            try await fixture.eventually { await store.terminals.contains { $0.paneID == pane } }
            attach.viewDidResize(cols: 70, rows: 20)
            try await fixture.eventually { await attach.status == .live }
            try await fixture.eventually { try await windowDimensions(pane, on: fixture) == "70x20" }

            let activeClient = try #require(
                try await clients(on: fixture).first { $0.hasPrefix(TmuxAttachScript.sessionPrefix) })
            #expect(activeClient.contains("pause-after=\(TmuxSSHTransport.pauseAfter)"))
            #expect(!activeClient.contains("ignore-size"))

            attach.setViewed(false)
            try await fixture.eventually { try await windowDimensions(pane, on: fixture) == "150x44" }
            #expect(try await attachSessions(on: fixture).count == 1)
            let hiddenClient = try #require(
                try await clients(on: fixture).first { $0.hasPrefix(TmuxAttachScript.sessionPrefix) })
            #expect(hiddenClient.contains("ignore-size"))
            #expect(hiddenClient.contains("pause-after=\(TmuxSSHTransport.pauseAfter)"))

            attach.setViewed(true)
            try await fixture.eventually { try await windowDimensions(pane, on: fixture) == "70x20" }
            let reshownClient = try #require(
                try await clients(on: fixture).first { $0.hasPrefix(TmuxAttachScript.sessionPrefix) })
            #expect(!reshownClient.contains("ignore-size"))

            await desktop.stop()
            attach.setViewed(false)
            try await fixture.eventually {
                let flags = try await clients(on: fixture).first { $0.hasPrefix(TmuxAttachScript.sessionPrefix) } ?? ""
                return flags.contains("ignore-size")
            }
            #expect(try await windowDimensions(pane, on: fixture) == "70x20")

            await attach.stop()
            try await fixture.eventually { try await attachSessions(on: fixture).isEmpty }
            store.setHosts([])
        } catch {
            await attach.stop()
            store.setHosts([])
            throw error
        }
    }

    @Test("Composer Send pastes CRLF, CJK and tmux syntax between bracketed paste markers, and typed text then Stop arrive in order")
    func composerSendAndStopDeliverExactBytesInOrder() async throws {
        try await TmuxSSHFixture.with { fixture in
            try await fixture.startServer()
            let home = fixture.configuration.homePath
            let program = "\(home)/bin/\(fixture.socketName)/claude.py"
            try await fixture.writeProgram(
                at: program,
                """
                #!/usr/bin/python3
                import os, sys, tty
                capture_path, ready_path = sys.argv[1:3]
                tty.setraw(0)
                os.write(1, b"\\x1b[?2004h")
                with open(capture_path, "wb"):
                    pass
                with open(ready_path, "w") as handle:
                    handle.write("ready\\n")
                with open(capture_path, "ab", buffering=0) as sink:
                    while True:
                        chunk = os.read(0, 65536)
                        if not chunk:
                            break
                        sink.write(chunk)
                """)
            let token = UUID().uuidString.prefix(8)
            let captureFile = "\(home)/send-\(token).bin"
            let readyFile = "\(home)/send-\(token).ready"
            let pane = try await fixture.require(
                fixture.tmuxLine([
                    "new-window", "-d", "-t", "main:", "-P", "-F", "#{pane_id}",
                    "/usr/bin/python3", program, captureFile, readyFile,
                ]))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(TmuxAttachScript.isPaneID(pane))
            try await fixture.eventually { try await fixture.exists(readyFile) }
            try await exerciseComposerSendAndStop(pane, captureFile: captureFile, on: fixture)
        }
    }

    @MainActor
    private func exerciseComposerSendAndStop(
        _ pane: String, captureFile: String, on fixture: TmuxSSHFixture
    ) async throws {
        let suite = "tmux-e2e-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (store, host) = try console(over: fixture, on: defaults)
        store.setHosts([host])
        await store.resume()

        var attachToLeave: AgentAttachStore?
        do {
            try await fixture.eventually { await store.agents.contains { $0.agent.paneID == pane } }
            let row = try #require(store.agents.first { $0.agent.paneID == pane })
            #expect(row.agent.kind == "claude")
            #expect(store.capabilities(for: host.id).composerSend)

            let session = store.composerSession(for: row)
            session.composer.open()
            let attach = AgentAttachStore(
                target: pane, paneTitle: "", transportGeneration: nil, isOnStage: { true },
                runTerminal: store.terminalRunner(for: host.id, keepingTo: session.corePin), closePane: {})
            attachToLeave = attach
            attach.viewDidResize(cols: 80, rows: 24)
            try await fixture.eventually { await attach.input.readySession != nil }

            var policy = ComposerDeliveryPolicy.terminal
            policy.coreAttach = attach

            let first = "SEND1 alpha\r\nbeta\n中文テスト $HOME ~ #{pane_id} ; 'q' \"dq\" \\ \\;"
            session.composer.replaceDraft(with: first)
            #expect(await session.composer.send(policy: policy) == .submittedViaAttach)
            #expect(session.composer.draft.isEmpty)

            #expect(attach.input.send(Data("ab".utf8)))
            let interrupt = try #require(
                store.terminalInterrupt(for: row, keepingTo: session.corePin, attach: attach) { .sent })
            #expect(await interrupt.perform() == .sent)
            #expect(attach.input.send(Data(Self.endOfTyping.utf8)))

            let expected = Data(("\u{1B}[200~" + first + "\u{1B}[201~\r").utf8)
                + Data("ab".utf8) + Data([0x1B]) + Data(Self.endOfTyping.utf8)
            #expect(try await typed(into: captureFile, on: fixture) == Self.hex(expected))
            #expect(try await fixture.tmux(nil, "list-buffers", "-F", "#{buffer_name}").isEmpty)

            await attach.leave().value
            try await fixture.eventually { try await attachSessions(on: fixture).isEmpty }
            store.setHosts([])
        } catch {
            if let attachToLeave { await attachToLeave.leave().value }
            store.setHosts([])
            throw error
        }
    }

    @Test("connecting cleans up unattached @heeler-attach leftovers without touching attached or unmarked sessions")
    func connectingCleansUpUnattachedMarkedAttachSessionsOnly() async throws {
        try await TmuxSSHFixture.with { fixture in
            try await fixture.startServer()
            let (pane, file) = try await followingPane(["new-window", "-d", "-t", "main:"], on: fixture)
            let userPrefixed = "\(TmuxAttachScript.sessionPrefix)user-owned"
            _ = try await fixture.require(
                fixture.tmuxLine(["new-session", "-d", "-s", userPrefixed, "-P", "-F", "#{pane_id}", "/bin/cat"]))
            let storedPaths = try fixture.paths()

            let deadSSH = try await fixture.connectSSH(storedPaths: storedPaths)
            let deadTransport = TmuxSSHTransport(
                connection: deadSSH, socketName: fixture.socketName, storedPaths: storedPaths)
            let liveSSH = try await fixture.connectSSH(storedPaths: storedPaths)
            let liveTransport = TmuxSSHTransport(
                connection: liveSSH, socketName: fixture.socketName, storedPaths: storedPaths)
            do {
                let doomedAttach = try await deadTransport.attachPane(
                    pane, request: try await request(for: pane, on: fixture))
                let clientAfterFirst = try await fixture.tmux(
                    nil, "list-clients", "-F", "#{session_id} #{session_name} #{client_pid}")
                    .split(whereSeparator: \.isNewline)
                    .map(String.init)
                #expect(clientAfterFirst.count == 1)
                let doomedParts = try #require(clientAfterFirst.first).split(separator: " ").map(String.init)
                #expect(doomedParts.count == 3)
                let doomedSessionID = doomedParts[0]
                let doomedSessionName = doomedParts[1]
                let doomedClientPID = try #require(Int(doomedParts[2]))

                let liveAttach = try await liveTransport.attachPane(
                    pane, request: try await request(for: pane, on: fixture))
                var liveOutput = liveAttach.output.makeAsyncIterator()
                let clientsBoth = try await fixture.tmux(
                    nil, "list-clients", "-F", "#{session_id} #{session_name}")
                    .split(whereSeparator: \.isNewline)
                    .map(String.init)
                let liveEntry = try #require(clientsBoth.first { !$0.hasPrefix("\(doomedSessionID) ") })
                let liveParts = liveEntry.split(separator: " ").map(String.init)
                let liveSessionName = liveParts[1]

                _ = try await fixture.require(
                    """
                    /usr/bin/python3 -c '
                    import os, signal, subprocess, sys
                    target = int(sys.argv[1])
                    rows = subprocess.check_output(["ps", "-axo", "pid=,ppid=,comm="], text=True).splitlines()
                    parent, children, comm = {}, {}, {}
                    for r in rows:
                        parts = r.split(None, 2)
                        if len(parts) < 3: continue
                        pid, ppid, name = int(parts[0]), int(parts[1]), parts[2].strip()
                        parent[pid] = ppid
                        comm[pid] = os.path.basename(name)
                        children.setdefault(ppid, []).append(pid)
                    root = target
                    while parent.get(root, 0) > 1 and "sshd" not in comm.get(parent[root], ""):
                        root = parent[root]
                    stack, tree = [root], []
                    while stack:
                        cur = stack.pop()
                        tree.append(cur)
                        stack.extend(children.get(cur, []))
                    for pid in tree:
                        try: os.kill(pid, signal.SIGKILL)
                        except ProcessLookupError: pass
                    ' \(doomedClientPID)
                    """)

                try await fixture.eventually {
                    let line = try await fixture.tmux(
                        nil, "display-message", "-p", "-t", "=\(doomedSessionName):",
                        "#{session_attached} #{@heeler-attach}")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return line == "0 \(pane)"
                }
                #expect(
                    try await fixture.sessionNames()
                        == [doomedSessionName, liveSessionName, "main", userPrefixed].sorted())

                try await cleanLeftoversViaConsole(
                    expectingGone: doomedSessionName,
                    preserving: [liveSessionName, "main", userPrefixed].sorted(),
                    on: fixture)

                try await append("still-streaming\\n", to: file, on: fixture)
                let received = try await read(until: "still-streaming", from: &liveOutput)
                #expect(received.contains("still-streaming"))
                await liveAttach.end()
                _ = doomedAttach
                try? await deadTransport.close()
                try await liveTransport.close()
            } catch {
                try? await deadTransport.close()
                try? await liveTransport.close()
                throw error
            }
            #expect(try await fixture.sessionNames() == ["main", userPrefixed].sorted())
        }
    }

    @MainActor
    private func cleanLeftoversViaConsole(
        expectingGone gone: String, preserving expected: [String], on fixture: TmuxSSHFixture
    ) async throws {
        let suite = "tmux-leftover-e2e-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (store, host) = try console(over: fixture, on: defaults)
        store.setHosts([host])
        await store.resume()
        do {
            try await fixture.eventually {
                try await fixture.sessionNames() == expected
            }
            let sessions = try await fixture.sessionNames()
            #expect(!sessions.contains(gone))
            store.setHosts([])
        } catch {
            store.setHosts([])
            throw error
        }
    }
}
