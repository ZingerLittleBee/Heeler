import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

@Suite("Server Kind detection")
struct ServerKindDetectionTests {
    private static let sessionsJSON = #"""
        {
          "sessions": [
            {"name": "default", "default": true, "running": true},
            {"name": "work", "default": false, "running": false}
          ]
        }
        """#
    private static let sessions = [
        HerdrSession(name: "default", isDefault: true, isRunning: true),
        HerdrSession(name: "work", isDefault: false, isRunning: false),
    ]

    private func script(session: String = "work") -> String {
        String(decoding: ServerKindDetection.script(session: session, nonce: "n0nce"), as: UTF8.self)
    }

    private func detect(
        herdr: ScriptedCoreHost.HerdrRead = .notInstalled,
        locator: [String] = ScriptedCoreHost.locatorLines(),
        tmux: [String]? = ScriptedCoreHost.tmuxLines(),
        shellBanner: Data = Data(),
        session: String = "work"
    ) async throws -> ServerKindDetection {
        let host = ScriptedCoreHost(
            locator: locator, shellBanner: shellBanner, herdrRead: herdr, tmuxProbe: tmux, channel: .refused)
        return try await ServerKindDetection.run(over: host, session: session)
    }

    /// The kind of each Server a Host lists from `detection` (ADR 0047).
    private func listedKinds(_ detection: ServerKindDetection) -> [ServerKind] {
        HostServerScan(detection).servers.map(\.key.kind)
    }

    /// The kinds a Host names as looked for in vain.
    private func missingKinds(_ detection: ServerKindDetection) -> [ServerKind] {
        HostServerScan(detection).missing.map(\.kind)
    }

    // MARK: The script

    @Test func oneExecRunsTheHerdrTUIReadAndTheLocator() async throws {
        let host = ScriptedCoreHost(herdrRead: .answers(Self.sessionsJSON), channel: .refused)

        _ = try await ServerKindDetection.run(over: host, session: "work")

        #expect(await host.log == ["detection"])
        let scripts = await host.scripts
        #expect(scripts.count == 1)
        let body = try #require(scripts.first)
        #expect(body.components(separatedBy: "herdr session list --json").count == 2)
        #expect(body.contains("__session='work'\n"))
        #expect(body.contains(#""$1" --version"#))
    }

    @Test func theScriptNamesNoHCAndAsksTheCoreOnlyForItsVersion() {
        // The Rex part names the socket files it tests, `server.sock`, and
        // runs nothing (`RexServerKindDetectionTests`).
        let body = script().replacingOccurrences(of: RexProbe.script(nonce: "n0nce"), with: "")
        // `hc ` appears once, as the version text the locator accepts.
        #expect(body.components(separatedBy: "'hc '").count == 2)
        #expect(body.replacingOccurrences(of: "'hc '", with: "").range(
            of: #"\bhc\b"#, options: .regularExpression) == nil)
        for subcommand in ["server", "connect", "attach", " run ", " start", " stop"] {
            #expect(!body.contains(subcommand), "\(subcommand)")
        }
        // The one program the script runs by the core's name is the probe.
        let core = body.split(separator: "\n").filter { $0.contains("herdr-core") }
        #expect(core.allSatisfy {
            $0.contains("command -v herdr-core") || $0.contains("__probe")
                || $0.contains("/herdr-core") || $0.contains("'herdr-core '")
        }, "\(core)")
    }

    @Test func thePathFixStaysOutOfTheLocator() throws {
        let body = script()
        let locatorStart = try #require(body.range(of: "__session="))
        #expect(body[..<locatorStart.lowerBound].contains(HerdrHostPath.pathExport))
        #expect(!body[locatorStart.lowerBound...].contains("PATH="))
    }

    @Test func theLocatorReadsTheTypedSessionsLock() {
        #expect(script(session: "work team").contains("__session='work team'\n"))
        #expect(script(session: " work ").contains("__session='work'\n"))
        #expect(script(session: "").contains("__session='default'\n"))
    }

    @Test func aSessionNameHCRefusesRunsOnlyTheHerdrTUIRead() async throws {
        let body = script(session: "a/b")
        #expect(body.contains("herdr session list --json"))
        #expect(!body.contains("herdr-core"))
        #expect(!body.contains("a/b"))

        let detection = try await detect(herdr: .answers(Self.sessionsJSON), session: "a/b")

        #expect(detection.herdrTUI == .found(sessions: Self.sessions))
        #expect(detection.herdrCore == .sessionRefused(
            reason: ServerKind.herdrCore.sessionNameRefusal("a/b") ?? ""))
    }

    // MARK: What it found

    @Test func herdrTUIOnly() async throws {
        let detection = try await detect(
            herdr: .answers(Self.sessionsJSON),
            locator: ScriptedCoreHost.locatorLines(executable: nil))

        #expect(detection.herdrTUI == .found(sessions: Self.sessions))
        #expect(detection.herdrCore == .notInstalled)
        #expect(listedKinds(detection) == [.herdrTUI])
    }

    @Test func neither() async throws {
        let detection = try await detect(locator: ScriptedCoreHost.locatorLines(executable: nil))

        #expect(detection.herdrTUI == .notFound)
        #expect(detection.herdrCore == .notInstalled)
        #expect(listedKinds(detection).isEmpty)
    }

    @Test func both() async throws {
        let detection = try await detect(
            herdr: .answers(Self.sessionsJSON),
            locator: ScriptedCoreHost.locatorLines(socketFile: true))

        #expect(listedKinds(detection) == [.herdrTUI, .herdrCore])
    }

    @Test func herdrCoreOnlyInEachLocatorState() async throws {
        let socket = ScriptedCoreHost.socketPath
        let long = "/" + String(repeating: "a", count: 107)
        let cases: [([String], ServerKindDetection.CoreFinding)] = [
            (
                ScriptedCoreHost.locatorLines(),
                .notRunning(version: "0.1.13", socketPath: socket)
            ),
            (
                // A lock whose socket is gone outlived its core.
                ScriptedCoreHost.locatorLines(lock: "/run/old.sock", socketFile: false),
                .notRunning(version: "0.1.13", socketPath: "/run/old.sock")
            ),
            (
                ScriptedCoreHost.locatorLines(lock: "/run/live.sock", socketFile: true),
                .socketFilePresent(version: "0.1.13", socketPath: "/run/live.sock")
            ),
            (
                ScriptedCoreHost.locatorLines(socketFile: true),
                .socketFilePresent(version: "0.1.13", socketPath: socket)
            ),
            (
                ScriptedCoreHost.locatorLines(defaultPath: long),
                .socketPathTooLong(version: "0.1.13", socketPath: long, limit: 107)
            ),
        ]
        for (lines, finding) in cases {
            let detection = try await detect(locator: lines)
            #expect(detection.herdrCore == finding)
            #expect(detection.herdrTUI == .notFound)
            #expect(detection.tmux == .notInstalled)
            // A socket path past the limit is a core no connection can reach:
            // the Host names it instead of listing it.
            if case .socketPathTooLong = finding {
                #expect(listedKinds(detection).isEmpty)
            } else {
                #expect(listedKinds(detection) == [.herdrCore])
            }
        }
    }

    /// A `herdr` that does not answer like herdr is not Herdr TUI, whatever it
    /// printed, and it costs nothing of what the locator found.
    @Test(arguments: [
        ScriptedCoreHost.HerdrRead.notInstalled,
        .fails(status: 1, output: #"{"sessions":[]}"#),
        .answers("not json"),
        .answers(#"{"sessions":[{"name":"../x","default":false,"running":false}]}"#),
        .answers(#"{"other":true}"#),
    ])
    func aHerdrThatDoesNotAnswerIsNotFound(_ read: ScriptedCoreHost.HerdrRead) async throws {
        let detection = try await detect(herdr: read)

        #expect(detection.herdrTUI == .notFound)
        #expect(listedKinds(detection) == [.herdrCore])
    }

    @Test func startupOutputInAnyEncodingIsIgnored() async throws {
        let detection = try await detect(
            herdr: .answers(Self.sessionsJSON),
            shellBanner: Data("Welcome\n".utf8) + Data([0xFF, 0xFE, 0x20]))

        #expect(detection.herdrTUI == .found(sessions: Self.sessions))
    }

    @Test func outputCutShortIsNotAFinding() throws {
        let nonce = "n0nce"
        let framing = "\n\(nonce) herdr-tui begin\n{}\n"
        let whole = framing + "\n\(nonce) herdr-tui status 0\n\(nonce) begin\nkernel Linux\n"
            + "default /tmp/s.sock\nsocket-file 0\n\(nonce) end\n"
        #expect(throws: Never.self) {
            try ServerKindDetectionScript.parse(stdout: Data(whole.utf8), session: "work", nonce: nonce)
        }
        for cut in [
            Data(), Data(framing.utf8),
            Data((framing + "\n\(nonce) herdr-tui status 0\n").utf8),
            Data((framing + "\n\(nonce) herdr-tui status x\n\(nonce) begin\n\(nonce) end\n").utf8),
        ] {
            #expect(throws: (any Error).self) {
                try ServerKindDetectionScript.parse(stdout: cut, session: "work", nonce: nonce)
            }
        }
    }

    @Test func aFailedExecThrowsItsStatus() async throws {
        let host = ScriptedCoreHost(locatorStatus: 137, channel: .refused)

        await #expect(throws: TransportError.malformedResponse(
            "Server Kind detection exited with status 137.")
        ) {
            try await ServerKindDetection.run(over: host, session: "work")
        }
    }

    // MARK: What the user reads

    @Test func eachFindingSaysWhatWasFound() {
        let cases: [(ServerKindDetection.CoreFinding, String)] = [
            (.notInstalled, "Not installed"),
            (.notRunning(version: "0.1.13", socketPath: "/s"), "0.1.13, not running"),
            (.socketFilePresent(version: "0.1.13", socketPath: "/s"), "0.1.13, socket found"),
            (.socketPathTooLong(version: "0.1.13", socketPath: "/s", limit: 103), "0.1.13, socket path too long"),
            (.sessionRefused(reason: "why"), "Session name refused"),
        ]
        for (finding, summary) in cases {
            #expect(finding.summary == summary)
        }
    }

    // MARK: What a Host lists

    @Test func theFoundServersAreListedAndTheRestNamedMissing() async throws {
        let both = try await detect(herdr: .answers(Self.sessionsJSON))
        #expect(listedKinds(both) == [.herdrTUI, .herdrCore])
        #expect(missingKinds(both) == [.tmux])

        let tui = try await detect(
            herdr: .answers(Self.sessionsJSON),
            locator: ScriptedCoreHost.locatorLines(executable: nil))
        #expect(listedKinds(tui) == [.herdrTUI])
        #expect(missingKinds(tui) == [.herdrCore, .tmux])

        let core = try await detect()
        #expect(listedKinds(core) == [.herdrCore])
        #expect(missingKinds(core) == [.herdrTUI, .tmux])

        // Nothing there yet: every kind is named, for the user to set one up.
        let neither = try await detect(locator: ScriptedCoreHost.locatorLines(executable: nil))
        #expect(listedKinds(neither).isEmpty)
        #expect(missingKinds(neither) == [.herdrTUI, .herdrCore, .tmux])

        // A core whose session name was refused is named with the reason it was not read.
        let refused = try await detect(herdr: .answers(Self.sessionsJSON), session: "a/b")
        #expect(listedKinds(refused) == [.herdrTUI])
        #expect(
            HostServerScan(refused).missing.first { $0.kind == .herdrCore }?.note == "Session name refused")
    }

    // MARK: tmux

    private static let tmuxPath = "/home/dev/.local/bin/tmux"

    private func detectTmux(
        _ tmux: [String]?, herdr: ScriptedCoreHost.HerdrRead = .notInstalled,
        locator: [String] = ScriptedCoreHost.locatorLines(executable: nil)
    ) async throws -> ServerKindDetection {
        try await detect(herdr: herdr, locator: locator, tmux: tmux)
    }

    @Test func theSameExecAsksTmuxThroughTheLoginShellAndStartsNoServer() async throws {
        let host = ScriptedCoreHost(channel: .refused)
        _ = try await ServerKindDetection.run(over: host, session: "work")

        #expect(await host.log == ["detection"])
        let body = try #require(await host.scripts.first)
        #expect(body.contains(#""${SHELL:-/bin/sh}" -lic 'exec /bin/sh -c "$__heeler_tmux_probe"'"#))
        let tmuxCommands = body.split(separator: "\n").filter { $0.contains("display-message") }
        #expect(tmuxCommands.count == 1)
        #expect(tmuxCommands.allSatisfy { $0.contains("-N -S") })
        // The probe has its own subshell, between the Herdr TUI read and the locator.
        let probe = try #require(body.range(of: "__heeler_tmux_probe="))
        let status = try #require(body.range(of: "herdr-tui status"))
        let locator = try #require(body.range(of: "__session="))
        #expect(status.upperBound < probe.lowerBound && probe.upperBound < locator.lowerBound)
        // The typed session is a core session's name here, not a socket's.
        #expect(!body.contains("n='\\''work'\\''"))
    }

    @Test func aRunningTmuxIsFoundWithTheSocketsItsServersAnswerOn() async throws {
        let detection = try await detectTmux(
            ScriptedCoreHost.tmuxLines(executable: Self.tmuxPath, sockets: ["alpha", "default", "work"]))

        #expect(detection.tmux == .running(version: "3.4", sockets: ["default", "alpha", "work"]))
        // Each socket a server answers on is a Server of its own.
        let listed = HostServerScan(detection).servers
        #expect(listed.map(\.key.name) == ["default", "alpha", "work"])
        #expect(listed.allSatisfy { $0.key.kind == .tmux && $0.isRunning })
        #expect(detection.tmux.summary == "3.4, running")
    }

    @Test func allThreeAnswerInOneRun() async throws {
        let detection = try await detectTmux(
            ScriptedCoreHost.tmuxLines(executable: Self.tmuxPath, sockets: ["default"]),
            herdr: .answers(Self.sessionsJSON), locator: ScriptedCoreHost.locatorLines())

        #expect(listedKinds(detection) == [.herdrTUI, .herdrCore, .tmux])
        #expect(missingKinds(detection).isEmpty)
    }

    @Test func whatTheLoginShellResolvedIsWhatAConfirmedHostStores() async throws {
        let detection = try await detectTmux(
            ScriptedCoreHost.tmuxLines(
                executable: Self.tmuxPath, directory: "/home/dev/run/tmux-1000", sockets: ["default"]))

        #expect(detection.tmuxPaths(socketName: "") == TmuxPaths(
            executable: Self.tmuxPath, socket: "/home/dev/run/tmux-1000/default"))
        #expect(detection.tmuxPaths(socketName: "work")?.socket == "/home/dev/run/tmux-1000/work")

        // Nothing to store without a tmux Heeler can use.
        let old = try await detectTmux(ScriptedCoreHost.tmuxLines(executable: Self.tmuxPath, version: "tmux 3.2a"))
        #expect(old.tmuxPaths(socketName: "default") == nil)
        let none = try await detectTmux(ScriptedCoreHost.tmuxLines())
        #expect(none.tmuxPaths(socketName: "default") == nil)
    }

    /// Its Server connects once the user starts one (ADR 0044), so it is listed
    /// as not running.
    @Test func aTmuxWithNoServerRunningIsListedNotRunning() async throws {
        let alone = try await detectTmux(ScriptedCoreHost.tmuxLines(executable: Self.tmuxPath))
        #expect(alone.tmux == .notRunning(version: "3.4"))
        let listed = HostServerScan(alone).servers
        #expect(listed.map(\.key) == [HostServerKey(kind: .tmux, name: "")])
        #expect(listed.first?.isRunning == false)
        #expect(alone.tmux.summary == "3.4, no server running")

        let besideHerdr = try await detectTmux(
            ScriptedCoreHost.tmuxLines(executable: Self.tmuxPath), herdr: .answers(Self.sessionsJSON))
        #expect(listedKinds(besideHerdr) == [.herdrTUI, .tmux])
        #expect(HostServerScan(besideHerdr).servers.map(\.isRunning) == [true, false])
    }

    @Test func aTmuxHeelerCannotUseIsNamedAndNeverListed() async throws {
        let old = ScriptedCoreHost.tmuxLines(executable: Self.tmuxPath, version: "tmux 3.2a")
        let alone = try await detectTmux(old)
        #expect(alone.tmux == .updateRequired(version: "3.2a"))
        #expect(alone.tmux.summary == "3.2a, needs 3.3 or newer")
        #expect(listedKinds(alone).isEmpty)
        #expect(
            HostServerScan(alone).missing.first { $0.kind == .tmux }?.note == "3.2a, needs 3.3 or newer")

        let besideHerdr = try await detectTmux(old, herdr: .answers(Self.sessionsJSON))
        #expect(listedKinds(besideHerdr) == [.herdrTUI])

        let missing = try await detectTmux(ScriptedCoreHost.tmuxLines(), herdr: .answers(Self.sessionsJSON))
        #expect(missing.tmux == .notInstalled)
        #expect(missing.tmux.summary == "Not installed")
        #expect(listedKinds(missing) == [.herdrTUI])
        #expect(missingKinds(missing) == [.herdrCore, .tmux])
    }

    @Test(arguments: ["FreeBSD", "OpenBSD", "SunOS", ""])
    func tmuxIsOnlyListedOnMacOSAndLinux(kernel: String) async throws {
        let detection = try await detectTmux(
            ScriptedCoreHost.tmuxLines(executable: Self.tmuxPath, kernel: kernel, sockets: ["default"]))

        #expect(detection.tmux == .unsupported)
        #expect(listedKinds(detection).isEmpty)
        // Heeler drives no tmux there, so there is none to miss either.
        #expect(missingKinds(detection) == [.herdrTUI, .herdrCore])
    }

    @Test func aMacIsATmuxHostToo() async throws {
        let detection = try await detectTmux(
            ScriptedCoreHost.tmuxLines(
                executable: "/opt/homebrew/bin/tmux", version: "tmux 3.7b", kernel: "Darwin",
                directory: "/private/tmp/tmux-501", sockets: ["default"]))
        #expect(detection.tmux == .running(version: "3.7b", sockets: ["default"]))
    }

    /// The probe's part not reading says nothing of the other two.
    @Test func aProbeThatDidNotReadLeavesTheOtherFindingsStanding() async throws {
        let detection = try await detectTmux(nil, herdr: .answers(Self.sessionsJSON))

        #expect(detection.herdrTUI == .found(sessions: Self.sessions))
        #expect(detection.tmux == .unreadable)
        #expect(detection.tmux.summary == "Could not read")
        #expect(listedKinds(detection) == [.herdrTUI])
    }

    // MARK: A native Windows target

    private func detectOnWindows(
        herdr: ScriptedCoreHost.HerdrRead = .notInstalled,
        locator: [String] = ScriptedCoreHost.windowsLocatorLines(),
        shellBanner: Data = Data(), session: String = "work"
    ) async throws -> (ServerKindDetection, ScriptedCoreHost) {
        let host = ScriptedCoreHost(
            windowsLocator: locator, shellBanner: shellBanner, herdrRead: herdr, channel: .refused)
        return (try await ServerKindDetection.run(over: host, session: session), host)
    }

    @Test func aWindowsTargetsCoreIsReportedFromItsProbe() async throws {
        let (running, host) = try await detectOnWindows()
        #expect(await host.log == ["windows-detection"])
        #expect(running.herdrCore == .socketFilePresent(version: "0.1.16", socketPath: ScriptedCoreHost.windowsPipe))
        #expect(listedKinds(running) == [.herdrCore])
        #expect(HostServerScan(running).servers.first?.isRunning == true)
        #expect(HostServerScan(running).isNativeWindows)
        #expect(running.herdrCore.summary == "0.1.16, running")

        let (stopped, _) = try await detectOnWindows(
            locator: ScriptedCoreHost.windowsLocatorLines(lock: ScriptedCoreHost.windowsPipe, pipe: false))
        #expect(stopped.herdrCore == .notRunning(version: "0.1.16", socketPath: ScriptedCoreHost.windowsPipe))
        #expect(listedKinds(stopped) == [.herdrCore])
        #expect(HostServerScan(stopped).servers.first?.isRunning == false)

        let (absent, _) = try await detectOnWindows(
            locator: ScriptedCoreHost.windowsLocatorLines(executable: nil, pipe: false))
        #expect(absent.herdrCore == .notInstalled)
    }

    @Test func theWindowsProbeAlsoReadsHerdrTUIInTheSameExec() async throws {
        let (detection, host) = try await detectOnWindows(
            herdr: .answers(Self.sessionsJSON), shellBanner: Data("Windows banner\r\n".utf8))

        #expect(detection.herdrTUI == .found(sessions: Self.sessions))
        #expect(listedKinds(detection) == [.herdrTUI, .herdrCore])
        let body = try #require(await host.scripts.first)
        #expect(await host.scripts.count == 1)
        #expect(body.contains("session list --json"))
        #expect(body.contains(HerdrCoreLocator.windowsInstallPath))
        #expect(!body.lowercased().contains("hc.exe"))
        #expect(!body.contains("server start"))
        #expect(!body.contains("connect"))
    }

    @Test func aNameWindowsRefusesRunsNoLocatorAndSaysWhy() async throws {
        // A name Unix takes and no `cmd` line can carry.
        let (detection, host) = try await detectOnWindows(
            herdr: .answers(Self.sessionsJSON), session: "my work")

        guard case .sessionRefused(let reason) = detection.herdrCore else {
            Issue.record("expected a refusal, got \(detection.herdrCore)")
            return
        }
        #expect(reason == HerdrCoreSessionName.windowsRefusal("my work"))
        #expect(!reason.isEmpty)
        #expect(detection.herdrTUI == .found(sessions: Self.sessions))
        #expect(await host.scripts.first?.contains("$s = ") == false)
    }

    @Test func aNameHCRefusesIsRefusedOnWindowsToo() async throws {
        let (detection, _) = try await detectOnWindows(session: "a/b")

        #expect(detection.herdrCore == .sessionRefused(reason: try #require(ServerKind.herdrCore.sessionNameRefusal("a/b"))))
    }

    @Test func aWindowsProbeCutShortReadsAsAFailedRead() async throws {
        let host = ScriptedCoreHost(
            windowsLocator: ScriptedCoreHost.windowsLocatorLines(), locatorStatus: 1, channel: .refused)

        await #expect(throws: TransportError.self) {
            _ = try await ServerKindDetection.run(over: host, session: "work")
        }
    }

    @Test func theWindowsCommandFitsACmdLineWithRoomySessionNames() throws {
        let roomy = String(repeating: "a", count: 200)
        for session in ["", "default", "heeler-win-test", roomy] {
            let command = ServerKindDetectionScript.windowsCommand(session: session, nonce: UUID().uuidString)
            #expect(command.utf8.count <= PowerShellCommand.windowsCommandLimit, "session length \(session.count): \(command.utf8.count)")
            let decoded = try WindowsPowerShellTestSupport.decoded(command)
            #expect(decoded.contains("herdr.exe session list --json"))
            #expect(decoded.contains("herdr.exe machine list --json"))
        }
    }

    @Test func theWindowsProbeParsesSavedMachinesAlongsideOtherFindings() throws {
        let nonce = UUID().uuidString
        let stdout = [
            "",
            "\(nonce) herdr-tui begin",
            Self.sessionsJSON,
            "",
            "\(nonce) herdr-tui status 0",
            "",
            "\(nonce) herdr-machines begin",
            #"[{"id":"m1","label":"Prod","target":"dev@prod.example","session":"work","enabled":true}]"#,
            "",
            "\(nonce) herdr-machines status 0",
            "",
            "\(nonce) begin",
            "kernel Windows",
            "default \(ScriptedCoreHost.windowsPipe)",
            "socket-file 0",
            "\(nonce) end",
            "",
            "\(nonce) rex begin",
            "kernel Windows",
            "",
            "\(nonce) rex end",
        ].joined(separator: "\n")

        let output = try ServerKindDetectionScript.parse(
            stdout: Data(stdout.utf8), session: "heeler-win-test", nonce: nonce, platform: .nativeWindows)
        let detection = ServerKindDetection(output, session: "heeler-win-test", isNativeWindows: true)

        #expect(detection.herdrTUI == .found(sessions: Self.sessions))
        #expect(detection.savedMachines == [HerdrSavedMachine(id: "m1", label: "Prod", target: "dev@prod.example", session: "work")])
        #expect(detection.herdrCore == .notInstalled)
        #expect(detection.rex == .notInstalled)
    }
}
