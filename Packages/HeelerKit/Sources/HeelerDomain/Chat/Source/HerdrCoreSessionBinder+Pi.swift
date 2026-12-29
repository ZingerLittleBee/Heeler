import Foundation
import HeelerCore
import HeelerChatCore
import HeelerTransport

/// Pi and Oh My Pi's evidence (ADR 0034). Neither keeps a record of its running
/// session, so what names it is a `heeler.*` label the Agent's own extension wrote,
/// the launch hint for a Pi Heeler started with `--session-id`, or, for Oh My Pi
/// with no extension, its terminal breadcrumb once the process holds that file open.
/// With none of those, and the extension in the Agent's own extension folder, the
/// reason says it isn't loaded rather than asking for a Helper that is there.
///
/// A Rex terminal has no labels, so there the extension keeps what a label would
/// hold in a file of its process's own under the Agent's directory, read over SFTP
/// and held against the same process (ADR 0056).
extension HerdrCoreSessionBinder {
    private static let breadcrumbLimit = 16 * 1024
    private static let rexSessionLimit = 16 * 1024
    private static let supervisedOhMyPi = "__omp_supervised"
    /// Past this no copy of the extension was ever this long, so it is not read further.
    private static let extensionLimit = 256 * 1024

    func checkPiFamilyWithCacheability(
        _ record: HerdrCoreTerminalRecord, tree: HerdrCoreTerminalProcesses
    ) async throws -> (evidence: ChatSessionEvidence, cacheable: Bool) {
        guard let pid = piFamilyAgent(in: tree), let process = tree.facts[pid],
            case .value(let start) = process.start
        else { return (cannotTell, false) }

        let hints = await readHints(in: record, tree: tree, pid: pid, start: start)
        let places = PiSessionLayout(program: program).places(in: process.variables)
        for hint in hints {
            guard let session = hint.piSession(onWindows: isOnWindows) else { continue }
            if places != nil || session.hasPrefix("/") {
                return (.bound(sessionID: session, transcriptRoot: places?.sessions, directory: nil), true)
            }
        }
        guard let places else { return (cannotTell, false) }
        func bound(_ session: String) -> ChatSessionEvidence {
            .bound(sessionID: session, transcriptRoot: places.sessions, directory: nil)
        }
        if let session = try await rexSession(agentDirectory: places.agent, pid: pid, start: start) {
            return (bound(session), true)
        }
        if !isOnWindows {
            if program == .pi, pid == record.pid.map(String.init), let id = record.piLaunchSession,
                await !isDroppedPick(id)
            {
                return (.picked(sessionID: id, transcriptRoot: places.sessions), false)
            }
            if program == .omp, let file = try await confirmedBreadcrumbFile(of: process, agentDirectory: places.agent) {
                return (bound(file), false)
            }
        }
        if case .rex = processScope {
            guard await holdsHeelersExtension(agentDirectory: places.agent) else { return (cannotTell, false) }
            return (.unavailable(.cannotTellSessionOnRex(program, extensionInPlace: true)), false)
        }
        guard !isOnWindows else { return (cannotTell, false) }
        guard await holdsHeelersExtension(agentDirectory: places.agent) else { return (cannotTell, false) }
        return (
            .unavailable(
                .extensionNotLoaded(program, turnedOff: turnsExtensionsOff(process, pid: pid, record: record))),
            false
        )
    }

    func checkCachedPiFamily(
        labels: [String: String], pid: String, start: String, facts: HostProcessReader.Facts
    ) async throws -> ChatSessionEvidence? {
        let places = PiSessionLayout(program: program).places(in: facts.variables)
        if let value = labels[HerdrCoreSessionHint.sessionLabel],
            let hint = HerdrCoreSessionHint(label: value),
            String(hint.pid) == pid,
            hint.start == start,
            let session = hint.piSession(onWindows: isOnWindows)
        {
            if places != nil || session.hasPrefix("/") {
                return .bound(sessionID: session, transcriptRoot: places?.sessions, directory: nil)
            }
        }
        if case .rex = processScope, let places,
            let session = try await rexSession(agentDirectory: places.agent, pid: pid, start: start)
        {
            return .bound(sessionID: session, transcriptRoot: places.sessions, directory: nil)
        }
        return nil
    }

    /// Whether a Pi's launch hint is there and no send guard dropped it, for a check
    /// that cannot see the process to hold it against.
    package func launchHintStands(in record: HerdrCoreTerminalRecord) async -> Bool {
        guard program == .pi, !isOnWindows, let id = record.piLaunchSession else { return false }
        return await !isDroppedPick(id)
    }

    package var piFamilyProcessAsk: ProcessAsk {
        ProcessAsk(
            values: [Self.homeVariable] + PiSessionLayout(program: program).variables,
            arguments: extensionsOffFlags + (isOnWindows && program == .omp ? [Self.supervisedOhMyPi] : []),
            readsOpenFiles: program == .omp && !isOnWindows)
    }

    /// What turns every extension off for a run (herdr compatibility, Pi 1.4.0 and
    /// Oh My Pi 18.13.3).
    private var extensionsOffFlags: [String] {
        program == .pi ? ["--no-extensions", "-ne"] : ["--no-extensions"]
    }

    /// Whether Heeler's extension is where this Agent loads its extensions from. It
    /// only chooses the words, so a read that fails says no, and the check still
    /// answers that it can't tell, as it did before it read this. On a Rex Host a
    /// copy from before the extension reported there is none: the Agent would load
    /// it and still name nothing, so Chat offers the one this build carries.
    private func holdsHeelersExtension(agentDirectory: String) async -> Bool {
        let baseDirectory = isOnWindows ? RemoteFilePath.windowsForSFTP(agentDirectory) : agentDirectory
        let path = RemoteFilePath.join(
            baseDirectory, HostHelperScript.extensionFolderName, HostHelperScript.extensionFileName)
        guard case .rex = processScope else {
            return (try? await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: 1)))?.length != nil
        }
        guard let slice = try? await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: Self.extensionLimit)),
            slice.length != nil
        else { return false }
        return slice.data.range(of: Data(HostHelperScript.rexExtensionMark.utf8)) != nil
    }

    /// What Heeler's extension wrote for this process in a Rex terminal:
    /// `<agent directory>/heeler-session/<pid>.json`, holding what a label holds on
    /// herdr-core. It names a session only for the process it was written by, by
    /// pid and start, so a file a reused pid left names nothing. The extension
    /// renames it into place, so a read never sees half of one.
    private func rexSession(agentDirectory: String, pid: String, start: String) async throws -> String? {
        guard case .rex = processScope else { return nil }
        let baseDirectory = isOnWindows ? RemoteFilePath.windowsForSFTP(agentDirectory) : agentDirectory
        let path = RemoteFilePath.join(baseDirectory, HostHelperScript.rexSessionFolderName, "\(pid).json")
        let slice = try await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: Self.rexSessionLimit))
        guard slice.length != nil, slice.data.count < Self.rexSessionLimit,
            let hint = HerdrCoreSessionHint(label: String(decoding: slice.data, as: UTF8.self)),
            String(hint.pid) == pid, hint.start == start
        else { return nil }
        return hint.piSession(onWindows: isOnWindows)
    }

    /// The folder this Agent loads its extensions from, by its own environment, for
    /// a Rex Host's Chat to offer Heeler's extension into (ADR 0056). Nil when the
    /// read finds no such Agent in the terminal or cannot say where it keeps them.
    package func piFamilyExtensionFolder(of record: HerdrCoreTerminalRecord) async throws -> String? {
        guard program.namesItsSessionThroughHeelersExtension,
            let tree = try await readTerminalProcesses(of: record, ask: piFamilyProcessAsk),
            let pid = piFamilyAgent(in: tree), let process = tree.facts[pid],
            let places = PiSessionLayout(program: program).places(in: process.variables)
        else { return nil }
        let baseDirectory = isOnWindows ? RemoteFilePath.windowsForSFTP(places.agent) : places.agent
        return RemoteFilePath.join(baseDirectory, HostHelperScript.extensionFolderName)
    }

    /// Pi takes its title as its process's arguments, which drops its flags (herdr
    /// compatibility), so a Terminal whose own process is the Agent counts with the
    /// arguments it was started with. Oh My Pi keeps its own.
    private func turnsExtensionsOff(
        _ process: HostProcessReader.Facts, pid: String, record: HerdrCoreTerminalRecord
    ) -> Bool {
        let flags = Set(extensionsOffFlags)
        if case .value(let arguments) = process.arguments, !arguments.isDisjoint(with: flags) { return true }
        return pid == record.pid.map(String.init) && record.argv.contains(where: flags.contains)
    }

    /// Where this process keeps its sessions, from its own environment.
    package func piFamilySessions(of process: HostProcessReader.Facts) -> String? {
        PiSessionLayout(program: program).places(in: process.variables)?.sessions
    }

    /// The nearest process to the foreground that calls itself the program, since
    /// both take their name as their title (herdr compatibility). Nil when two are
    /// equally near. Oh My Pi's own broker and worker sit further from the foreground
    /// than it, and a worker takes the same name.
    package func piFamilyAgent(in tree: HerdrCoreTerminalProcesses) -> String? {
        let isNamedForIt: (HostProcessReader.Facts?) -> Bool = { $0?.name == program.rawValue }
        guard isOnWindows else {
            return tree.nearestAgent(isAgent: isNamedForIt) ?? tree.nearestScriptInterpreter()
        }
        guard let found = tree.agentOnWindows(isAgent: isNamedForIt, runtimes: Self.windowsRuntimes) else { return nil }
        return tree.onlyChild(of: found) {
            $0?.name == tree.facts[found]?.name && Self.carries(Self.supervisedOhMyPi, $0)
        } ?? found
    }

    func isWindowsRuntime(_ process: HostProcessReader.Facts) -> Bool {
        isOnWindows && process.name.map(Self.windowsRuntimes.contains) == true
    }

    func isSupervisedOhMyPi(_ process: HostProcessReader.Facts, under parent: String) -> Bool {
        isOnWindows && program == .omp && process.parent == parent && Self.carries(Self.supervisedOhMyPi, process)
    }

    /// The session file `<agent dir>/terminal-sessions/<tty>` names, when this
    /// process holds it open. A breadcrumb alone says nothing: it names a file before
    /// the file exists, and it outlives its process on a reused terminal name. The
    /// process's session lock would answer sooner, but no read-only check of it
    /// exists, since the hash in its name is unknown. So this binds only once the
    /// first message opens the file.
    private func confirmedBreadcrumbFile(
        of process: HostProcessReader.Facts, agentDirectory: String
    ) async throws -> String? {
        guard case .value(let openFiles) = process.openFiles, let terminal = terminalName(in: openFiles)
        else { return nil }
        let path = RemoteFilePath.join(agentDirectory, "terminal-sessions", terminal)
        let slice = try await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: Self.breadcrumbLimit))
        guard slice.length != nil, slice.data.count < Self.breadcrumbLimit else { return nil }
        let lines = String(decoding: slice.data, as: UTF8.self).components(separatedBy: "\n")
        guard lines.count >= 2, !lines.dropFirst(2).contains("fresh") else { return nil }
        let file = lines[1]
        guard RemoteFilePath.isAcceptable(file), file.hasSuffix(".jsonl"), openFiles.contains(file) else { return nil }
        return file
    }

    /// The name Oh My Pi files a breadcrumb under: `/dev/pts/3` is `pts-3`, and on macOS
    /// `/dev/ttys006` is `ttys006`. Its stdin is the Terminal, but the read does not say
    /// which descriptor is which, so more than one terminal names none. On Linux a
    /// `/dev/ttyS0` is a serial port, so macOS's form counts only there.
    private func terminalName(in openFiles: [String]) -> String? {
        let terminals = Set(
            openFiles.filter { path in
                isOnMacOS
                    ? path.wholeMatch(of: /\/dev\/ttys[0-9]+/) != nil
                    : path.wholeMatch(of: /\/dev\/pts\/[0-9]+/) != nil
            })
        guard terminals.count == 1, let terminal = terminals.first else { return nil }
        return String(terminal.dropFirst("/dev/".count)).replacingOccurrences(of: "/", with: "-")
    }
}

extension HerdrCoreSessionHint {
    /// What an extension's label names: its file when the label gives one, which
    /// must be under the session's own name, else its id. A label whose file holds
    /// another session's name names nothing. On Windows the file reads as SFTP opens it.
    package func piSession(onWindows: Bool) -> String? {
        guard let file = file.map({ onWindows ? RemoteFilePath.windowsForSFTP($0) : $0 }) else {
            return ConversationReference.canonicalUUID(session)
        }
        guard RemoteFilePath.isAcceptable(file), ConversationReference.file(file, isNamedFor: session) else {
            return nil
        }
        return file
    }
}

extension HerdrCoreTerminalRecord {
    /// The id Heeler started a Pi with: the launch label, while the Terminal's
    /// launch arguments still carry it after `--session-id`. `hc run` and a Template
    /// write no such label, and `restarted` replaces the arguments.
    fileprivate var piLaunchSession: String? {
        guard let hint = labels[HerdrCoreLaunch.sessionHintLabel],
            let id = ConversationReference.canonicalUUID(hint)
        else { return nil }
        let carries = zip(argv, argv.dropFirst()).contains { flag, value in
            flag == "--session-id" && value == hint
        }
        return carries ? id : nil
    }
}

/// Where Pi or Oh My Pi keeps its sessions, from the Agent's own environment and
/// never the core's, read by name. Each program's own rules, which come from its
/// source (herdr compatibility).
private struct PiSessionLayout {
    /// `agent` holds Oh My Pi's breadcrumbs, and `sessions` is where a session id is
    /// looked for.
    struct Places {
        let agent: String
        let sessions: String
    }

    let program: ChatProgram

    private static let home = "HOME"
    private static let agentDir = "PI_CODING_AGENT_DIR"
    private static let sessionDir = "PI_CODING_AGENT_SESSION_DIR"
    private static let configDir = "PI_CONFIG_DIR"
    private static let profile = "OMP_PROFILE"
    private static let legacyProfile = "PI_PROFILE"

    var variables: [String] {
        program == .pi
            ? [Self.agentDir, Self.sessionDir]
            : [Self.agentDir, Self.configDir, Self.profile, Self.legacyProfile]
    }

    func places(in variables: [String: HostProcessReader.Variable]) -> Places? {
        for name in self.variables where variables[name] == nil || variables[name] == .unavailable {
            return nil
        }
        guard case .value(let home)? = variables[Self.home], RemoteFilePath.isAcceptable(home) else { return nil }
        let reader = VariableReader(values: variables, home: home)
        return program == .pi ? pi(reader) : omp(reader)
    }

    /// `PI_CODING_AGENT_SESSION_DIR` holds files directly, unlike the folders per
    /// project under `sessions`. Pi expands a leading `~` in both variables.
    private func pi(_ reader: VariableReader) -> Places? {
        let agent: String
        if let value = reader.nonEmpty(Self.agentDir) {
            guard let directory = reader.directory(value, expandingTilde: true) else { return nil }
            agent = directory
        } else {
            agent = RemoteFilePath.join(reader.home, ".pi", "agent")
        }
        if let value = reader.nonEmpty(Self.sessionDir) {
            guard let sessions = reader.directory(value, expandingTilde: true) else { return nil }
            return Places(agent: agent, sessions: sessions)
        }
        return Places(agent: agent, sessions: RemoteFilePath.join(agent, "sessions"))
    }

    /// `OMP_PROFILE` when set at all, even blank, else `PI_PROFILE`, and a named
    /// profile ignores `PI_CODING_AGENT_DIR`. After `omp config init-xdg` its files
    /// move under the XDG folders, which the environment alone cannot show. There
    /// the breadcrumb reads as missing, which binds nothing.
    private func omp(_ reader: VariableReader) -> Places? {
        let configName = reader.nonEmpty(Self.configDir) ?? ".omp"
        let config = RemoteFilePath.join(reader.home, configName)
        guard RemoteFilePath.isAcceptable(config) else { return nil }
        let agent: String
        let profile = reader.value(Self.profile) ?? reader.value(Self.legacyProfile)
        switch profile?.trimmingCharacters(in: .whitespacesAndNewlines) {
        case let name? where !name.isEmpty && name != "default":
            guard Self.isProfileName(name) else { return nil }
            agent = RemoteFilePath.join(config, "profiles", name, "agent")
        default:
            if let value = reader.nonEmpty(Self.agentDir) {
                guard let directory = reader.directory(value, expandingTilde: false) else { return nil }
                agent = directory
            } else {
                agent = RemoteFilePath.join(config, "agent")
            }
        }
        return Places(agent: agent, sessions: RemoteFilePath.join(agent, "sessions"))
    }

    private static func isProfileName(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z0-9][a-z0-9._-]{0,63}/) != nil && !name.hasSuffix(".")
    }

    private struct VariableReader {
        let values: [String: HostProcessReader.Variable]
        let home: String

        func value(_ name: String) -> String? {
            if case .value(let value)? = values[name] { value } else { nil }
        }

        func nonEmpty(_ name: String) -> String? {
            value(name).flatMap { $0.isEmpty ? nil : $0 }
        }

        func directory(_ value: String, expandingTilde: Bool) -> String? {
            var path = value
            if expandingTilde {
                if path == "~" { path = home }
                if path.hasPrefix("~/") { path = RemoteFilePath.join(home, String(path.dropFirst(2))) }
            }
            guard RemoteFilePath.isAcceptable(path) else { return nil }
            return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        }
    }
}
