import Foundation
import HeelerCore
import HeelerChatCore
import HeelerTransport

/// The evidence ADR 0034 names for Codex, Grok Build, OpenCode and Antigravity
/// CLI. None of it
/// counts until the recorded shape in `ChatFixtures/host-evidence` matches, and a
/// shape it does not know binds nothing.
extension HerdrCoreSessionBinder {
    // MARK: Codex

    /// A bound check reads only the rollouts the process holds, and a process
    /// holding more than this reads as holding too many to say.
    package static let heldRolloutLimit = 8
    package static let codexHomeVariable = "CODEX_HOME"
    /// `app-server --managed-daemon`, and its `app-server daemon pid-update-loop`.
    package static let codexDaemonArguments = ["--managed-daemon", "app-server", "pid-update-loop"]
    package static let codexLaunchArguments = Array(Set(codexDaemonArguments + CodexLaunch.launchWords)).sorted()

    /// Embedded Codex holds its own rollout from the first prompt. The shared
    /// daemon holds every window's and no window holds any, so a daemon under the
    /// Agent, or a launch on the shared server while its socket exists, gets no
    /// binding (ADR 0034).
    package func checkCodex(
        _ record: HerdrCoreTerminalRecord, tree: HerdrCoreTerminalProcesses
    ) async throws -> ChatSessionEvidence {
        guard let pid = codexAgent(in: tree), let process = tree.facts[pid], let codexHome = codexHome(of: process)
        else { return cannotTell }
        if try await isCodexOnSharedDaemon(record, tree: tree, process: process) {
            return .unavailable(.codexSharedDaemon)
        }
        let rollouts = Self.rollouts(heldBy: process)
        guard !rollouts.isEmpty else {
            return Self.holdsSingleFreshThreadLock(process) ? .unavailable(.noConversationYet(program)) : cannotTell
        }
        if rollouts.count > Self.heldRolloutLimit || Self.holdsALockWithoutItsRollout(process, rollouts: rollouts) {
            return multipleSessions
        }
        guard let roots = try await readCodexRolloutRoots(rollouts) else { return cannotTell }
        if roots.count > 1 { return multipleSessions }
        guard let root = roots.first else { return cannotTell }
        return .bound(sessionID: root.threadID, transcriptRoot: codexHome, directory: startDirectory(root.cwd))
    }

    func readCodexRolloutRoots(_ rollouts: [CodexRolloutSegment]) async throws -> [CodexRolloutHead]? {
        let cache = ProcessIdentityCache.current
        var roots: [CodexRolloutHead] = []
        var uncached: [CodexRolloutSegment] = []
        for rollout in rollouts {
            if let cached = cache?.lookupCodexRolloutHead(forPath: rollout.path) {
                if cached.isRoot { roots.append(cached) }
            } else {
                uncached.append(rollout)
            }
        }
        if !uncached.isEmpty {
            let files = files
            let fetched = try await withThrowingTaskGroup(
                of: (String, CodexRolloutHead?).self,
                returning: [CodexRolloutHead]?.self
            ) { group in
                for rollout in uncached {
                    group.addTask {
                        (rollout.path, try await CodexRolloutHead.read(rollout, files: files))
                    }
                }
                var collected: [CodexRolloutHead] = []
                for try await (path, head) in group {
                    guard let head else {
                        group.cancelAll()
                        return nil
                    }
                    cache?.storeCodexRolloutHead(head, forPath: path)
                    if head.isRoot { collected.append(head) }
                }
                return collected
            }
            guard let fetched else { return nil }
            roots.append(contentsOf: fetched)
        }
        return roots
    }

    func isCodexCacheable(tree: HerdrCoreTerminalProcesses, process: HostProcessReader.Facts) -> Bool {
        process.name == "codex"
            && codexHome(of: process) != nil
            && !tree.descendants.contains(where: { Self.isManagedDaemon(tree.facts[$0]) })
    }

    func checkCachedCodex(
        pid: String, start: String, facts: HostProcessReader.Facts
    ) async throws -> ChatSessionEvidence? {
        guard let codexHome = codexHome(of: facts) else { return nil }
        let fastFacts = try await processes(
            HostProcessReader.Request(pids: [pid], readsStart: true, readsOpenFiles: true))
        guard let live = fastFacts[pid], live.start == .value(start), case .value = live.openFiles else {
            return nil
        }
        var merged = facts
        merged.openFiles = live.openFiles
        let rollouts = Self.rollouts(heldBy: merged)
        guard !rollouts.isEmpty else { return nil }
        if rollouts.count > Self.heldRolloutLimit || Self.holdsALockWithoutItsRollout(merged, rollouts: rollouts) {
            return multipleSessions
        }
        guard let roots = try await readCodexRolloutRoots(rollouts) else { return nil }
        if roots.count > 1 { return multipleSessions }
        guard let root = roots.first else { return nil }
        return .bound(sessionID: root.threadID, transcriptRoot: codexHome, directory: root.directory)
    }

    /// A daemon under the Agent, or a launch on the shared server, holding no
    /// rollout of its own, while the server's socket exists. A thread-writer lock is
    /// a thread of its own, which a window on the daemon never holds (Codex CLI
    /// 0.165.0, `host-evidence/codex/no-daemon.json` and `default-daemon.json`), and
    /// which a script under Codex's name can hide `--no-daemon` from the arguments of.
    /// Rex names no command line, and on Windows the foreground can be the shell or
    /// the shim a Codex runs under, so there the launch is read from the Codex's own
    /// arguments (`codexProcessAsk`).
    package func isCodexOnSharedDaemon(
        _ record: HerdrCoreTerminalRecord, tree: HerdrCoreTerminalProcesses, process: HostProcessReader.Facts
    ) async throws -> Bool {
        if tree.descendants.contains(where: { Self.isManagedDaemon(tree.facts[$0]) }) { return true }
        let launchesOnSharedServer: Bool? =
            if readsLaunchFromItsProcess {
                process.name == "codex"
                    ? CodexLaunch.launchesOnSharedServer(orderedArguments: process.argumentVector) : nil
            } else {
                CodexLaunch.launchesOnSharedServer(foreground: record.foreground)
            }
        guard Self.rollouts(heldBy: process).isEmpty, !Self.holdsAThreadLock(process),
            let codexHome = codexHome(of: process), launchesOnSharedServer == true
        else { return false }
        return try await files.status(CodexLaunch.controlSocketPath(codexHome: codexHome)) != nil
    }

    private var readsLaunchFromItsProcess: Bool {
        if case .rex = processScope { true } else { isOnWindows }
    }

    /// On a Rex terminal and on Windows, also the words of each process's own command
    /// line that say how a Codex was launched, in order, with every other word left out.
    package var codexProcessAsk: ProcessAsk {
        guard readsLaunchFromItsProcess else {
            return ProcessAsk(
                values: [Self.homeVariable, Self.codexHomeVariable], arguments: Self.codexDaemonArguments,
                readsOpenFiles: true)
        }
        return ProcessAsk(
            values: [Self.homeVariable, Self.codexHomeVariable],
            arguments: Self.codexLaunchArguments,
            preservesArgumentOrder: true, readsOpenFiles: true)
    }

    package func codexAgent(in tree: HerdrCoreTerminalProcesses) -> String? {
        tree.agent(isAgent: { $0?.name == "codex" }, skips: Self.isCodexDaemon)
    }

    package func codexHome(of process: HostProcessReader.Facts) -> String? {
        Self.configRoot(of: process, variable: Self.codexHomeVariable, underHome: ".codex")
    }

    private static func isManagedDaemon(_ process: HostProcessReader.Facts?) -> Bool {
        carries("--managed-daemon", process)
    }

    package static func isCodexDaemon(_ process: HostProcessReader.Facts?) -> Bool {
        guard case .value(let arguments)? = process?.arguments else { return false }
        return arguments.contains("--managed-daemon")
            || (arguments.contains("app-server") && arguments.contains("pid-update-loop"))
    }

    package static func holdsAThreadLock(_ process: HostProcessReader.Facts) -> Bool {
        guard case .value(let files) = process.openFiles else { return false }
        return files.contains { $0.contains("/thread-writer-locks/") }
    }

    /// A fresh `--no-daemon` Codex at its prompt holds one canonical-UUID
    /// thread-writer lock and no rollout or session file yet (`host-evidence/codex/no-daemon.json`,
    /// `at-prompt`). Chat can treat it as an empty new conversation so the user can
    /// send the first message directly from Chat, just like Claude Code and Antigravity CLI.
    private static func holdsSingleFreshThreadLock(_ process: HostProcessReader.Facts) -> Bool {
        guard case .value(let files) = process.openFiles else { return false }
        var locks: Set<String> = []
        for path in files {
            if path.contains("/sessions/") || path.contains("/archived_sessions/") {
                return false
            }
            guard path.contains("/thread-writer-locks/") else { continue }
            guard let leaf = path.split(separator: "/").last, leaf.hasSuffix(".lock"),
                let thread = ConversationReference.canonicalUUID(String(leaf.dropLast(".lock".count)))
            else { return false }
            locks.insert(thread)
        }
        return locks.count == 1
    }

    /// A thread-writer lock with no held rollout of its thread is a thread with
    /// nothing to read yet, and the screen may be on it: the first prompt after
    /// `/new` leaves this while the old rollout stays held (Codex CLI 0.165.0,
    /// `host-evidence/codex/no-daemon-after-new.json`). A name no recording shows
    /// could be any thread's.
    private static func holdsALockWithoutItsRollout(
        _ process: HostProcessReader.Facts, rollouts: [CodexRolloutSegment]
    ) -> Bool {
        guard case .value(let files) = process.openFiles else { return false }
        let threads = Set(rollouts.compactMap { ConversationReference.canonicalUUID($0.name.threadID) })
        return files.contains { path in
            guard path.contains("/thread-writer-locks/"), let leaf = path.split(separator: "/").last else {
                return false
            }
            guard leaf.hasSuffix(".lock"),
                let thread = ConversationReference.canonicalUUID(String(leaf.dropLast(".lock".count)))
            else { return true }
            return !threads.contains(thread)
        }
    }

    /// The process's open files that are rollouts. Its thread-writer locks and
    /// anything else it holds are not.
    package static func rollouts(heldBy process: HostProcessReader.Facts) -> [CodexRolloutSegment] {
        guard case .value(let files) = process.openFiles else { return [] }
        return files.compactMap { path in
            guard path.contains("/sessions/") || path.contains("/archived_sessions/"),
                let leaf = path.split(separator: "/").last,
                let name = CodexRolloutFileName(fileName: String(leaf)), !name.isCompressed
            else { return nil }
            return CodexRolloutSegment(path: path, name: name)
        }
    }

    package static func codexThreads(heldBy process: HostProcessReader.Facts) -> Set<String> {
        guard case .value(let files) = process.openFiles else { return [] }
        var threads = Set(rollouts(heldBy: process).compactMap { ConversationReference.canonicalUUID($0.name.threadID) })
        for path in files where path.contains("/thread-writer-locks/") {
            guard let leaf = path.split(separator: "/").last, leaf.hasSuffix(".lock"),
                let thread = ConversationReference.canonicalUUID(String(leaf.dropLast(".lock".count)))
            else { continue }
            threads.insert(thread)
        }
        return threads
    }

    // MARK: Grok Build

    private static let grokHomeVariable = "GROK_HOME"
    /// Rows go when their process ends, so a Host never holds many.
    private static let activeSessionsLimit = 1024 * 1024

    /// The one row whose `pid` and `pid_start` match the Agent's process, or on
    /// Windows, where rows have no `pid_start`, its `pid` and an `opened_at` no
    /// earlier than the process's creation. `/new` adds a second row for the same
    /// process and keeps the first, and nothing says which the screen shows, so two
    /// bind nothing (ADR 0034).
    package func checkGrokBuild(_ tree: HerdrCoreTerminalProcesses) async throws -> ChatSessionEvidence {
        guard let pid = agentProcess(in: tree), let process = tree.facts[pid],
            case .value(let start) = process.start, let grokHome = grokHome(of: process)
        else { return cannotTell }
        return try await checkGrokBuild(pid: pid, start: start, grokHome: grokHome)
    }

    func checkCachedGrokBuild(
        pid: String, start: String, facts: HostProcessReader.Facts
    ) async throws -> ChatSessionEvidence? {
        guard let grokHome = grokHome(of: facts) else { return nil }
        let evidence = try await checkGrokBuild(pid: pid, start: start, grokHome: grokHome)
        switch evidence {
        case .bound:
            return evidence
        case .unavailable(let reason) where reason == hostSystem.multipleSessions(program):
            return evidence
        default:
            return nil
        }
    }

    private func checkGrokBuild(pid: String, start: String, grokHome: String) async throws -> ChatSessionEvidence {
        let path = RemoteFilePath.join(grokHome, "active_sessions.json")
        let slice = try await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: Self.activeSessionsLimit))
        guard slice.length != nil, slice.data.count < Self.activeSessionsLimit,
            let rows = try? JSONDecoder().decode([ActiveSession].self, from: slice.data),
            rows.allSatisfy(hasGrokStart)
        else { return cannotTell }
        let matching = rows.filter { String($0.pid) == pid && matchesGrokStart($0, start: start) }
        if matching.count > 1 { return multipleSessions }
        guard let row = matching.first,
            let session = ConversationReference.lowercaseUUID(row.sessionID)
        else { return cannotTell }
        return .bound(sessionID: session, transcriptRoot: grokHome, directory: startDirectory(row.cwd))
    }

    /// Whether a row says when its process started, in a form this Host's read compares.
    private func hasGrokStart(_ row: ActiveSession) -> Bool {
        row.pidStart != nil || (isOnWindows && row.openedAt != nil)
    }

    /// macOS's read says the second, and the row its microseconds. Windows's says the
    /// creation FILETIME: a row with no `pid_start` matches when Grok Build opened it
    /// after its process was created, so a row an earlier process with a reused pid
    /// left behind cannot.
    private func matchesGrokStart(_ row: ActiveSession, start: String) -> Bool {
        guard let pidStart = row.pidStart else {
            guard isOnWindows, let created = Int64(start),
                let opened = row.openedAt.flatMap(Self.windowsFileTime(ofUTC:))
            else { return false }
            return opened >= created
        }
        guard isOnMacOS else { return String(pidStart) == start }
        return HostProcessReader.macOSStartSeconds(start) == pidStart / 1_000_000
    }

    /// `2026-11-03T07:56:52.816690400Z` as a FILETIME, 100-nanosecond ticks since
    /// 1601 in UTC, exact to its seventh decimal. Nil for any other form.
    package static func windowsFileTime(ofUTC text: String) -> Int64? {
        let pattern = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?Z$/
        guard let match = text.wholeMatch(of: pattern),
            let year = Int(match.1), let month = Int(match.2), let day = Int(match.3),
            let hour = Int(match.4), let minute = Int(match.5), let second = Int(match.6),
            (1...12).contains(month), (1...31).contains(day), hour < 24, minute < 60, second < 60
        else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        guard let date = calendar.date(from: components), calendar.component(.day, from: date) == day else {
            return nil
        }
        let digits = String((match.7.map(String.init) ?? "").prefix(7))
        let ticks = Int64(digits.padding(toLength: 7, withPad: "0", startingAt: 0)) ?? 0
        let seconds = Int64(date.timeIntervalSince1970.rounded()) + Self.fileTimeEpochOffset
        return seconds * 10_000_000 + ticks
    }

    package static func date(ofWindowsFileTime text: String) -> Date? {
        Int64(text).map { Date(timeIntervalSince1970: Double($0) / 10_000_000 - Double(fileTimeEpochOffset)) }
    }

    /// Seconds from 1601 to 1970.
    private static let fileTimeEpochOffset: Int64 = 11_644_473_600

    package var grokProcessAsk: ProcessAsk {
        ProcessAsk(values: [Self.homeVariable, Self.grokHomeVariable])
    }

    package func grokHome(of process: HostProcessReader.Facts) -> String? {
        Self.configRoot(of: process, variable: Self.grokHomeVariable, underHome: ".grok")
    }

    /// One row of `active_sessions.json`. `pid_start` is a JSON number, field 22
    /// of `/proc/<pid>/stat` (Grok Build 1.0.70, `host-evidence/grok/s-flag.json`), and
    /// microseconds since the epoch on macOS (the same, `host-evidence/macos`).
    /// On Windows Grok Build 1.0.70's rows had no `pid_start` at all, only
    /// `opened_at`, such as `2026-11-03T07:56:52.816690400Z`, 2 s after the process's
    /// creation (one machine, herdr-core 0.1.16, 2026-11-03). A row there that has a
    /// `pid_start` is taken to hold the creation FILETIME, and any other number binds
    /// nothing (herdr compatibility).
    private struct ActiveSession: Decodable {
        let sessionID: String
        let pid: Int
        let pidStart: Int64?
        let openedAt: String?
        let cwd: String?

        private enum CodingKeys: String, CodingKey {
            case pid, cwd
            case sessionID = "session_id"
            case pidStart = "pid_start"
            case openedAt = "opened_at"
        }
    }

    // MARK: OpenCode

    package func checkOpenCode(
        _ record: HerdrCoreTerminalRecord, tree: HerdrCoreTerminalProcesses
    ) async throws -> ChatSessionEvidence {
        guard let pid = agentProcess(in: tree), let process = tree.facts[pid], process.name == "opencode",
            case .value(let start) = process.start
        else { return cannotTell }
        for hint in await readHints(in: record, tree: tree, pid: pid, start: start) {
            if let session = OpenCodeSessionID(hint.session) {
                return .bound(sessionID: session.rawValue, transcriptRoot: nil, directory: nil)
            }
        }
        if case .rex = processScope,
            let session = try await rexOpenCodeSession(of: process, pid: pid, start: start)
        {
            return .bound(sessionID: session, transcriptRoot: nil, directory: nil)
        }
        guard let session = launchSession(of: process, in: record), let argv = launchArguments(of: process, in: record),
            Self.startsOpenCode(on: session, argv)
        else { return cannotTell }
        return .bound(sessionID: session.rawValue, transcriptRoot: nil, directory: nil)
    }

    private func launchSession(
        of process: HostProcessReader.Facts, in record: HerdrCoreTerminalRecord
    ) -> OpenCodeSessionID? {
        if let label = record.labels[HerdrCoreLaunch.sessionHintLabel] { return OpenCodeSessionID(label) }
        guard case .tmux = processScope,
            case .value(let hint)? = process.variables[HerdrCoreLaunch.sessionHintVariable]
        else { return nil }
        return OpenCodeSessionID(hint)
    }

    private func launchArguments(
        of process: HostProcessReader.Facts, in record: HerdrCoreTerminalRecord
    ) -> [String]? {
        guard isOnWindows else { return record.foreground?.argv }
        guard case .value(let arguments) = process.argumentVector else { return nil }
        return arguments
    }

    func checkCachedOpenCode(
        labels: [String: String], pid: String, start: String, facts: HostProcessReader.Facts
    ) async throws -> ChatSessionEvidence? {
        if let value = labels[HerdrCoreSessionHint.sessionLabel],
            let hint = HerdrCoreSessionHint(label: value),
            String(hint.pid) == pid,
            hint.start == start,
            let session = OpenCodeSessionID(hint.session)
        {
            return .bound(sessionID: session.rawValue, transcriptRoot: nil, directory: nil)
        }
        if case .rex = processScope,
            let session = try await rexOpenCodeSession(of: facts, pid: pid, start: start)
        {
            return .bound(sessionID: session, transcriptRoot: nil, directory: nil)
        }
        return nil
    }

    func checkCachedAntigravity(pid: String, start: String) async throws -> ChatSessionEvidence? {
        let fastFacts = try await processes(
            HostProcessReader.Request(pids: [pid], readsStart: true, readsOpenFiles: true))
        guard let live = fastFacts[pid], live.start == .value(start),
            case .value(let openFiles) = live.openFiles
        else { return nil }
        let held = Set(openFiles.compactMap(Self.antigravityLock(held:)))
        if held.count == 1, let lock = held.first {
            return .bound(sessionID: lock.session, transcriptRoot: lock.root, directory: nil)
        }
        return nil
    }

    private static func startsOpenCode(on session: OpenCodeSessionID, _ argv: [String]) -> Bool {
        zip(argv, argv.dropFirst()).contains { $0 == "-s" && $1 == session.rawValue }
    }

    private static let rexOpenCodeSessionLimit = 16 * 1024

    private func rexOpenCodeSession(
        of process: HostProcessReader.Facts, pid: String, start: String
    ) async throws -> String? {
        if let session = try await rexOpenCodePluginSession(of: process, pid: pid, start: start) { return session }
        return try await rexOpenCodeLaunchSession(of: process, pid: pid, start: start)
    }

    private func rexOpenCodeLaunchSession(
        of process: HostProcessReader.Facts, pid: String, start: String
    ) async throws -> String? {
        guard case .value(let hint)? = process.variables[HerdrCoreLaunch.sessionHintVariable],
            let session = OpenCodeSessionID(hint)
        else { return nil }
        let facts = try await processes(
            HostProcessReader.Request(
                pids: [pid], readsStart: true, argumentsAmong: ["-s", session.rawValue], preservesArgumentOrder: true))
        guard let live = facts[pid], live.start == .value(start), case .value(let argv) = live.argumentVector,
            Self.startsOpenCode(on: session, argv)
        else { return nil }
        return session.rawValue
    }

    private func rexOpenCodePluginSession(
        of process: HostProcessReader.Facts, pid: String, start: String
    ) async throws -> String? {
        guard case .value(let home)? = process.variables[Self.homeVariable], RemoteFilePath.isAcceptable(home) else {
            return nil
        }
        let xdgConfigHome: String?
        switch process.variables[Self.xdgConfigHomeVariable] {
        case .value(let value): xdgConfigHome = value
        case .unset: xdgConfigHome = nil
        case .unavailable, nil: return nil
        }
        guard let directory = OpenCodePluginEdit.configDirectory(xdgConfigHome: xdgConfigHome, home: home) else {
            return nil
        }
        let path = RemoteFilePath.join(directory, HostHelperScript.rexSessionFolderName, "\(pid).json")
        let slice = try await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: Self.rexOpenCodeSessionLimit))
        guard slice.length != nil, slice.data.count < Self.rexOpenCodeSessionLimit,
            let hint = HerdrCoreSessionHint(label: String(decoding: slice.data, as: UTF8.self)),
            String(hint.pid) == pid, hint.start == start,
            let session = OpenCodeSessionID(hint.session)
        else { return nil }
        return session.rawValue
    }

    // MARK: Antigravity CLI

    /// A conversation's presence lock, and the data root it is under.
    package struct AntigravityLock: Hashable {
        package let session: String
        package let root: String
    }

    /// agy holds `<data root>/presence/<conversation id>.lock` under an exclusive
    /// lock for the conversation on its screen: from the first prompt of a new one,
    /// and from its start for one it resumes by id. `/clear` and `/fork` move it at
    /// once (agy 1.5.3 on macOS, `host-evidence/agy/presence-lock-1.5.3.json`). Lock
    /// files outlive their process, and a second agy on a conversation already open
    /// holds none, so only a lock the Agent holds open counts, and the brain folder
    /// and database of a conversation it left with `/clear` or `/fork` stay open
    /// and never bind. One lock is the whole proof, so a check reads no file.
    ///
    /// A new agy makes its conversation (folder, database and lock) only with its
    /// first prompt, so before that there is none to tell, and a Send starts it. That
    /// holds only for an agy with nothing to say otherwise: the Terminal's own
    /// foreground, or on Windows one under it, holding no file of any conversation,
    /// with no other `agy` there, which a walk that did not answer cannot rule out,
    /// and started with no flag that opens a conversation it already has. One opened
    /// that way on a conversation another agy holds never locks it and, on Linux, holds
    /// none of its files about 30 s after it starts (agy 1.5.23), so only its argv tells
    /// it from a new one. Any other argument does not count. A launcher in front is the
    /// foreground in agy's place, and one that goes by `agy` itself has the real one
    /// under it. The name rules out a shell left in the foreground after agy exits,
    /// which the Agent's rule takes for the Agent when nothing runs under it (ADR 0034).
    ///
    /// Heeler's own launch of `agy` that the core has not sampled yet reads as
    /// launching while its shell has no agy under it, and on macOS and Linux also when
    /// the shell has just become that agy, which would otherwise read the same until
    /// the core's first sample.
    package func checkAntigravity(_ record: HerdrCoreTerminalRecord, tree: HerdrCoreTerminalProcesses) -> ChatSessionEvidence {
        let launch = unsampledAntigravityLaunch(record, tree: tree)
        let agyBelow = tree.descendants.filter { tree.facts[$0]?.name == "agy" }
        if let launch, tree.walkAnswered, agyBelow.isEmpty,
            tree.facts[tree.root]?.name == HerdrCoreShellLaunch.processName(of: launch)
        {
            return .launching
        }
        guard let pid = agentProcess(in: tree), let process = tree.facts[pid],
            case .value(let files) = process.openFiles
        else { return cannotTell }
        // lsof lists a file once per descriptor, so the same lock twice is one.
        let held = Set(files.compactMap(Self.antigravityLock(held:)))
        // One process holds one: anything else is a release no recording shows.
        if held.count == 1, let lock = held.first {
            // The root the process really writes under, whatever its `HOME` says.
            return .bound(sessionID: lock.session, transcriptRoot: lock.root, directory: nil)
        }
        guard process.name == "agy", !files.contains(where: Self.isAntigravityConversationFile),
            tree.walkAnswered, agyBelow.allSatisfy({ $0 == pid })
        else { return cannotTell }
        // The agy the launch's `exec` made of its shell, under the same pid.
        if launch != nil, pid == tree.root { return .launching }
        guard isOnWindows || record.foreground?.pid.map(String.init) == pid,
            let argv = antigravityArguments(record.foreground, process: process), !argv.isEmpty,
            !Self.antigravityOpensAConversation(argv)
        else { return cannotTell }
        return .unavailable(.noConversationYet(program))
    }

    /// The agy's argv: the core's record of the foreground, or on a Rex Host, which
    /// names none, and on Windows, where that can be the shell or script in front of
    /// it, the process's own, with only ``antigravityConversationWords`` kept.
    private func antigravityArguments(
        _ foreground: HerdrCoreForeground?, process: HostProcessReader.Facts
    ) -> [String]? {
        guard readsLaunchFromItsProcess else { return foreground?.argv }
        guard case .value(let argv) = process.argumentVector else { return nil }
        return argv
    }

    /// agy's flags that open a conversation it already has: `--conversation` and its
    /// aliases `--resume` and `-r`, which take its id, and `--continue` and `-c`, for
    /// the most recent one. agy parses them with Go's flag package, so each takes one
    /// dash or two, and a value after `=`.
    package static let antigravityConversationFlags: Set<String> = ["conversation", "resume", "r", "continue", "c"]
    package static let antigravityConversationIDFlags: Set<String> = ["conversation", "resume", "r"]

    /// Every spelling of those flags, the only words a Rex or Windows Host reports from
    /// agy's argv.
    package static var antigravityConversationWords: [String] {
        antigravityConversationFlags.sorted().flatMap { ["-" + $0, "--" + $0] }
    }

    /// A word's flag name and its value after `=`, for a word with one dash or two.
    package static func antigravityFlag(_ word: String) -> (name: String, value: String?)? {
        guard word.hasPrefix("-"), !word.hasPrefix("---") else { return nil }
        let body = word.hasPrefix("--") ? word.dropFirst(2) : word.dropFirst()
        let parts = body.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard let name = parts.first, !name.isEmpty else { return nil }
        return (String(name), parts.count == 2 ? String(parts[1]) : nil)
    }

    /// Whether an argv opens a conversation agy already has. Every word counts, since
    /// a value cannot be told from a flag's without knowing which flags take one.
    package static func antigravityOpensAConversation(_ argv: [String]) -> Bool {
        argv.dropFirst().contains { word in
            antigravityFlag(word).map { antigravityConversationFlags.contains($0.name) } ?? false
        }
    }

    /// The shell of Heeler's own launch of `agy`, with or without arguments
    /// (`HerdrCoreShellLaunch`), from the Terminal's record. Nil for any other Terminal.
    package func antigravityLaunch(in record: HerdrCoreTerminalRecord) -> String? {
        guard program == .agy else { return nil }
        if isOnWindows {
            let launched = HerdrCoreForeground(pid: record.pid, name: "", argv: record.argv, cwd: record.cwd)
            guard record.argv.first == HerdrCoreShellLaunch.windowsShell,
                HerdrCoreAgentRule.windowsTerminalEndsWithItsProgram(launched),
                HerdrCoreAgentRule.arguments(of: launched, runningKind: ChatProgram.agy.rawValue) != nil
            else { return nil }
            return HostProcessReader.windowsProgramName(HerdrCoreShellLaunch.windowsShell)
        }
        guard let launch = HerdrCoreShellLaunch.launch(in: record.argv), launch.program.first == "agy" else { return nil }
        return launch.shell
    }

    /// That launch's shell while the core has sampled nothing but the launch itself: no
    /// foreground, as a new Terminal's record starts, or the Terminal's own process
    /// still running the launch's argv. The walk must start at that process, which
    /// the `exec` on macOS and Linux keeps (herdr compatibility). A restarted Terminal
    /// runs the core's shell under another argv, so a shell left there never reads as a
    /// launch.
    private func unsampledAntigravityLaunch(
        _ record: HerdrCoreTerminalRecord, tree: HerdrCoreTerminalProcesses
    ) -> String? {
        guard let shell = antigravityLaunch(in: record), let terminal = record.pid, tree.root == String(terminal)
        else { return nil }
        if let foreground = record.foreground {
            let runsTheLaunch =
                isOnWindows
                ? foreground.argv.dropFirst() == record.argv.dropFirst() : foreground.argv == record.argv
            guard foreground.pid == terminal, runsTheLaunch else { return nil }
        }
        return shell
    }

    /// Whether an open file is one conversation's: its lock, anything in its brain
    /// folder, or its database with `-wal` and `-shm`, under any root. A new agy at
    /// its prompt holds none (`host-evidence/agy`, `at-prompt`).
    package static func isAntigravityConversationFile(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return zip(parts, parts.dropFirst()).contains { folder, leaf in
            switch folder {
            case "brain": ConversationReference.canonicalUUID(String(leaf)) != nil
            case "presence", "conversations": ConversationReference.canonicalUUID(String(leaf.prefix { $0 != "." })) != nil
            default: false
            }
        }
    }

    /// `<root>/presence/<uuid>.lock`, with a root a read can take. The folder must be
    /// `presence` itself: agy also holds `config/projects/<uuid>.json` and
    /// `brain/<uuid>`, and neither says what the screen shows.
    package static func antigravityLock(held path: String) -> AntigravityLock? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3, parts[parts.count - 2] == "presence", let leaf = parts.last, leaf.hasSuffix(".lock"),
            let session = ConversationReference.canonicalUUID(String(leaf.dropLast(".lock".count)))
        else { return nil }
        let root = parts.dropLast(2).joined(separator: "/")
        guard RemoteFilePath.isAcceptable(root) else { return nil }
        return AntigravityLock(session: session, root: root)
    }

    /// A conversation whose files an agy process holds: its lock, its brain folder
    /// or its database. A second agy on a conversation already open holds the last
    /// two alone on macOS, which only a confirmation can take (`host-evidence/agy`).
    /// On Linux it holds none, and only its command line names the conversation.
    package static func antigravityConversation(held path: String) -> String? {
        if let lock = antigravityLock(held: path) { return lock.session }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3, RemoteFilePath.isAcceptable(path), let leaf = parts.last else { return nil }
        switch parts[parts.count - 2] {
        case "brain": return ConversationReference.canonicalUUID(String(leaf))
        case "conversations" where leaf.hasSuffix(".db"):
            return ConversationReference.canonicalUUID(String(leaf.dropLast(".db".count)))
        default: return nil
        }
    }

    /// `HOME`, for the data root a pick and the candidate list read under, and on a
    /// Rex or Windows Host the flags of agy's argv that open a conversation.
    package var antigravityProcessAsk: ProcessAsk {
        guard readsLaunchFromItsProcess else {
            return ProcessAsk(values: [Self.homeVariable], readsOpenFiles: true)
        }
        return ProcessAsk(
            values: [Self.homeVariable], arguments: Self.antigravityConversationWords, preservesArgumentOrder: true,
            readsOpenFiles: true)
    }

    /// `~/.gemini/antigravity-cli` under the Agent's own `HOME`. No variable is known
    /// to move it: agy 1.5.3 kept it in place with `ANTIGRAVITY_APP_DATA_DIR` set, and
    /// the binary's other `ANTIGRAVITY_*` names were not tried. So nothing else is asked.
    package func antigravityRoot(of process: HostProcessReader.Facts) -> String? {
        guard case .value(let home)? = process.variables[Self.homeVariable], RemoteFilePath.isAcceptable(home) else {
            return nil
        }
        return RemoteFilePath.join(home, AgyTranscriptLocator.defaultRoot)
    }
}
