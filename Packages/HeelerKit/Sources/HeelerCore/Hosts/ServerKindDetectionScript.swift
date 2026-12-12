import Foundation

/// The one script that detects a Host's Server Kind (ADR 0031), and how to read
/// what it prints. Pure, like the locator it wraps: a caller runs the script in
/// one bounded exec.
///
/// `herdrRead` runs first, in a subshell of its own, so its PATH never reaches
/// the locator. The tmux probe follows, in another, through the login shell
/// (ADR 0044), and the Rex probe in a third, which only tests files (ADR 0049).
/// No part starts a server.
package enum ServerKindDetectionScript {
    /// What one run printed, before anyone decides what it means.
    package struct Output: Equatable, Sendable {
        package let herdrStatus: Int32
        package let herdrOutput: Data
        /// Nil when hc refuses the session's name, so no locator ran.
        package let location: HerdrCoreLocator.Location?
        /// Nil on native Windows, where no probe runs, and when the probe's part
        /// did not read, which says nothing of the other two.
        package var tmux: TmuxProbe.Report?
        /// Nil when the Rex part did not read. On native Windows it is the
        /// pipe probe's report.
        package var rex: RexProbe.Report?
        package var runningNamedCoreSessions: [String]
        package var savedMachines: [HerdrSavedMachine]

        package init(herdrStatus: Int32, herdrOutput: Data, location: HerdrCoreLocator.Location?, tmux: TmuxProbe.Report? = nil, rex: RexProbe.Report? = nil, runningNamedCoreSessions: [String] = [], savedMachines: [HerdrSavedMachine] = []) {
            self.herdrStatus = herdrStatus
            self.herdrOutput = herdrOutput
            self.location = location
            self.tmux = tmux
            self.rex = rex
            self.runningNamedCoreSessions = runningNamedCoreSessions
            self.savedMachines = savedMachines
        }
    }

    package static func script(
        session: String, nonce: String, herdrRead: String, herdrMachinesRead: String? = nil
    ) -> Data {
        var script = Data(
            """
            printf '\\n%s herdr-tui begin\\n' '\(nonce)'
            (
            \(herdrRead)
            ) </dev/null 2>/dev/null
            printf '\\n%s herdr-tui status %s\\n' '\(nonce)' "$?"
            """.utf8)
        if let herdrMachinesRead {
            script.append(
                Data(
                    """

                    printf '\\n%s herdr-machines begin\\n' '\(nonce)'
                    (
                    \(herdrMachinesRead)
                    ) </dev/null 2>/dev/null
                    printf '\\n%s herdr-machines status %s\\n' '\(nonce)' "$?"
                    """.utf8))
        }
        script.append(
            Data(
                """

                (
                \(TmuxProbe.script(.sockets, nonce: nonce))
                )

                """.utf8))
        script.append(Data(RexProbe.script(nonce: nonce).utf8))
        if let locator = try? HerdrCoreLocator.script(session: session, nonce: nonce) {
            script.append(Data(HerdrCoreLocator.namedSessionsScript(nonce: nonce).utf8))
            script.append(locator)
        } else {
            script.append(Data("exit 0\n".utf8))
        }
        return script
    }

    /// The same two parts for a native Windows Host, in one PowerShell, printing the
    /// same lines. `herdr session list` only looks there too.
    package static func windowsCommand(session: String, nonce: String) -> String {
        var script = HerdrCoreLocator.windowsPrelude + "\n" + """
            say ''
            say \(PowerShellCommand.literal("\(nonce) herdr-tui begin"))
            $c = 127
            if (Get-Command herdr.exe -ErrorAction SilentlyContinue) {
                $o = & herdr.exe session list --json 2>$null
                $c = $LASTEXITCODE
                if ($o) { say ($o -join "`n") }
            }
            say ''
            say (\(PowerShellCommand.literal("\(nonce) herdr-tui status ")) + $c)
            say ''
            say \(PowerShellCommand.literal("\(nonce) herdr-machines begin"))
            $mc = 127
            if (Get-Command herdr.exe -ErrorAction SilentlyContinue) {
                $mo = & herdr.exe machine list --json 2>$null
                $mc = $LASTEXITCODE
                if ($mo) { say ($mo -join "`n") }
            }
            say ''
            say (\(PowerShellCommand.literal("\(nonce) herdr-machines status ")) + $mc)
            """
        if let locator = try? HerdrCoreLocator.windowsLocatorBody(session: session, nonce: nonce) {
            script += "\n" + locator
        }
        script += "\n" + RexProbe.windowsBody(nonce: nonce)
        return PowerShellCommand.encoded(script + "\nexit 0")
    }

    /// A read that lacks either part was cut short. Whatever the user's shell
    /// printed around the markers is ignored, in any encoding.
    package static func parse(
        stdout: Data, session: String, nonce: String, platform: HostPlatform = .posix
    ) throws -> Output {
        let lines = stdout.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        let statusPrefix = Data("\(nonce) herdr-tui status ".utf8)
        guard let begin = lines.firstIndex(where: { $0.elementsEqual("\(nonce) herdr-tui begin".utf8) }),
            let statusLine = lines.lastIndex(where: { $0.starts(with: statusPrefix) }), begin < statusLine,
            let status = Int32(String(decoding: lines[statusLine].dropFirst(statusPrefix.count), as: UTF8.self))
        else { throw HerdrCoreLocator.MalformedOutput() }
        let ranLocator =
            platform == .nativeWindows
            ? HerdrCoreSessionName.windowsRefusal(session) == nil : HerdrCoreSessionName.isValid(session)
        let location =
            ranLocator
            ? try HerdrCoreLocator.parse(stdout: stdout, nonce: nonce) : nil
        return Output(
            herdrStatus: status,
            herdrOutput: Data(lines[(begin + 1)..<statusLine].joined(separator: [UInt8(ascii: "\n")])),
            location: location,
            tmux: platform == .nativeWindows ? nil : try? TmuxProbe.parse(stdout: stdout, nonce: nonce),
            rex: try? RexProbe.parse(stdout: stdout, nonce: nonce),
            runningNamedCoreSessions: ranLocator && platform != .nativeWindows
                ? HerdrCoreLocator.parseRunningNamedSessions(stdout: stdout, nonce: nonce) : [],
            savedMachines: parseSavedMachines(lines: lines, nonce: nonce))
    }

    private static func parseSavedMachines(lines: [Data.SubSequence], nonce: String) -> [HerdrSavedMachine] {
        let stripped = lines.map { line -> Data.SubSequence in
            line.last == UInt8(ascii: "\r") ? line.dropLast() : line
        }
        let statusPrefix = Data("\(nonce) herdr-machines status ".utf8)
        guard let begin = stripped.firstIndex(where: { $0.elementsEqual("\(nonce) herdr-machines begin".utf8) }),
            let statusLine = stripped.lastIndex(where: { $0.starts(with: statusPrefix) }),
            begin < statusLine,
            let status = Int32(String(decoding: stripped[statusLine].dropFirst(statusPrefix.count), as: UTF8.self)),
            status == 0
        else {
            return []
        }
        let payload = Data(stripped[(begin + 1)..<statusLine].joined(separator: [UInt8(ascii: "\n")]))
        return HerdrSavedMachine.decodeList(from: payload)
    }
}
