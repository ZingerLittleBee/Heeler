import Foundation
import HeelerCore
import HeelerChatCore
import HeelerTransport

/// Which machine a core Host is, where its binder and Chat read differently: from the
/// kernel its locator printed, nil or any other reading as neither.
package enum HerdrCoreHostSystem: Hashable, Sendable {
    case windows
    case macOS
    case other

    package init(kernel: String?) {
        switch kernel {
        case HerdrCoreLocator.windowsKernel: self = .windows
        case HerdrCoreLocator.macOSKernel: self = .macOS
        default: self = .other
        }
    }

    /// What Chat says when nothing names the session, in this Host's form.
    package func cannotTellSession(_ program: ChatProgram) -> ChatUnavailableReason {
        self == .windows ? .cannotTellSessionOnWindows(program) : .cannotTellSession(program)
    }

    /// What Chat says when the process holds more than one conversation, in this Host's form.
    package func multipleSessions(_ program: ChatProgram) -> ChatUnavailableReason {
        .multipleSessions(program, offersPick: self != .windows)
    }
}

/// Binds a herdr-core Agent's Chat from what the Host shows about the Agent's own
/// process, never from a guess (ADR 0034). A check is one exec and at most one
/// SFTP read, past a Codex holding several rollouts and an Oh My Pi whose
/// breadcrumb names nothing yet, which also looks for Heeler's extension, and the
/// app makes it only when something says the answer may have changed.
///
/// It starts from the Terminal's foreground process, and goes through descendants
/// that share the Terminal's `HC_SCOPE` to reach the process behind a launcher.
/// The scope is the Terminal's own process's, since the core keeps it out of the
/// Terminal's record. On a Mac that withholds that process's environment the
/// foreground's stands in, or there is none (`readTerminalProcesses`). Only the
/// variables named here are read, on the Host, and `HERDR_*` is never among them.
/// A tmux Pane's and a Rex terminal's processes are followed the same way, by
/// their own scopes (`ProcessScope`).
///
/// Claude Code's `<config dir>/sessions/<pid>.json` is read by name, so the
/// `<pid>.<hash>.key` beside it before the prompt is never read or listed.
package struct HerdrCoreSessionBinder: Sendable {
    package enum ProcessScope: Hashable, Sendable {
        case herdrCore
        case tmux(paneID: String, socketPath: String, serverPID: Int)
        /// A Rex terminal: the session and block every process typed into it
        /// carries as `REX_SESSION` and `REX_BLOCK`, and the names Rex gave its
        /// foreground, its name and its first argument's last path part, one
        /// of which the process read must find on the pid Rex named.
        case rex(
            sessionID: String, blockID: String, foregroundNames: Set<String>, foregroundArguments: [String] = [])
    }

    package let program: ChatProgram
    /// Facts for each process the request reaches: one exec. An empty answer
    /// is an exec that failed on the Host, which tells nothing.
    package var processes: @Sendable (HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts]
    package var foregroundDroid: (@Sendable (String, String, String, String) async throws -> DroidForegroundSession?)?
    package var files: ChatHostFiles
    /// Removes labels from the Terminal, each with the value that was found stale.
    package var clearLabels: @Sendable ([String: String]) async throws -> Void
    /// The Terminal's labels as they stand now, nil when nothing newer than the
    /// record is known.
    package var currentLabels: @Sendable () async -> [String: String]? = { nil }
    /// Whether this value of the pick label is one a send guard already dropped,
    /// whose removal may not have reached the core.
    package var isDroppedPick: @Sendable (String) async -> Bool = { _ in false }
    package var now: @Sendable () -> Date = { Date() }
    package var hostSystem = HerdrCoreHostSystem.other
    /// The programs a macOS Host binds exactly. Any other reads as cannot tell there,
    /// which leaves it to the candidate list and one confirmation.
    package var macOSExactPrograms = HostCapabilities.macOSExactCoreChatPrograms
    /// How a Terminal's processes identify their Pane and server instance.
    package var processScope = ProcessScope.herdrCore

    package init(
        program: ChatProgram,
        processes: @escaping @Sendable (HostProcessReader.Request) async throws -> [String: HostProcessReader.Facts],
        foregroundDroid: (@Sendable (String, String, String, String) async throws -> DroidForegroundSession?)? = nil,
        files: ChatHostFiles,
        clearLabels: @escaping @Sendable ([String: String]) async throws -> Void,
        currentLabels: @escaping @Sendable () async -> [String: String]? = { nil },
        isDroppedPick: @escaping @Sendable (String) async -> Bool = { _ in false },
        now: @escaping @Sendable () -> Date = { Date() },
        hostSystem: HerdrCoreHostSystem = .other,
        processScope: ProcessScope = .herdrCore
    ) {
        self.program = program
        self.processes = processes
        self.foregroundDroid = foregroundDroid
        self.files = files
        self.clearLabels = clearLabels
        self.currentLabels = currentLabels
        self.isDroppedPick = isDroppedPick
        self.now = now
        self.hostSystem = hostSystem
        self.processScope = processScope
    }

    @TaskLocal package static var leavesLabels = false

    /// What an npm install runs as on Windows, where a program cannot retitle itself.
    package static let windowsRuntimes: Set<String> = ["node", "bun"]
    package static let homeVariable = "HOME"
    package static let xdgConfigHomeVariable = "XDG_CONFIG_HOME"
    private static let configVariable = "CLAUDE_CONFIG_DIR"
    private static let claudeSearchServer = "--ant-search-server"
    private static let factoryHomeOverride = "FACTORY_HOME_OVERRIDE"
    /// Past this no registry entry was ever this long, so it is not one.
    private static let entryLimit = 64 * 1024

    /// `coreCarries` is what the core's own environment holds, from the Host's
    /// leak check, so a reason can point at the Host notice.
    package func check(_ record: HerdrCoreTerminalRecord, coreCarries: Set<String> = []) async throws -> ChatSessionEvidence {
        if isOnWindows, !HostCapabilities.windowsCoreChatCandidates.contains(program) { return cannotTell }
        let bindsExactly = !isOnMacOS || macOSExactPrograms.contains(program)
        let isUnsampledLaunch = bindsExactly && record.foreground == nil && antigravityLaunch(in: record) != nil
        let cache = ProcessIdentityCache.current
        let cacheKey = (bindsExactly && !isUnsampledLaunch)
            ? cache.flatMap { processKey(for: record, cache: $0) }
            : nil
        if let cache, let cacheKey, let cached = cache.lookupProcess(cacheKey) {
            if let cachedEvidence = try await checkFromCachedProcess(
                record, key: cacheKey, cached: cached, cache: cache)
            {
                return cachedEvidence
            }
        }
        guard
            let tree = try await readTerminalProcesses(
                of: record, ask: checkAsk(for: record), from: isUnsampledLaunch ? record.pid : nil)
        else {
            return await evidenceWithoutProcesses(in: record)
        }
        let evidence: ChatSessionEvidence
        var piCacheable = false
        if !bindsExactly {
            evidence = try await evidenceOfAnUnconfirmedProgram(record, tree: tree)
        } else {
            switch program {
            case .claude:
                evidence = try await checkClaudeCode(record, tree: tree, coreCarries: coreCarries)
            case .codex:
                evidence = try await checkCodex(record, tree: tree)
            case .grok:
                evidence = try await checkGrokBuild(tree)
            case .devin:
                if let target = try await devinTarget(record, tree: tree, scope: ""), let id = target.sessionID {
                    evidence = .bound(sessionID: id, transcriptRoot: target.transcriptFolder, directory: target.directory)
                } else {
                    evidence = cannotTell
                }
            case .droid:
                evidence = try await checkDroid(tree, directory: record.foreground?.cwd ?? record.cwd)
            case .amp:
                evidence = .unavailable(.amp(.unidentified))
            case .opencode:
                evidence = try await checkOpenCode(record, tree: tree)
            case .pi, .omp:
                let result = try await checkPiFamilyWithCacheability(record, tree: tree)
                evidence = result.evidence
                piCacheable = result.cacheable
            case .agy:
                evidence = checkAntigravity(record, tree: tree)
            }
        }
        if let cache, let cacheKey, case .bound = evidence {
            cacheVerifiedProcess(key: cacheKey, tree: tree, cache: cache, piCacheable: piCacheable)
        }
        if evidence == .launching { return evidence }
        return await applyingPick(to: evidence, record: record, tree: tree)
    }

    private func checkFromCachedProcess(
        _ record: HerdrCoreTerminalRecord,
        key: ProcessIdentityCache.ProcessKey,
        cached: ProcessIdentityCache.ProcessEntry,
        cache: ProcessIdentityCache
    ) async throws -> ChatSessionEvidence? {
        let labels = await currentLabels() ?? record.labels
        if labels[HerdrCoreSessionHint.pickLabel] != nil {
            return nil
        }
        do {
            let evidence: ChatSessionEvidence?
            switch program {
            case .claude:
                evidence = try await checkCachedClaudeCode(
                    labels: labels, pid: cached.agentPID, start: cached.start, facts: cached.facts)
            case .grok:
                evidence = try await checkCachedGrokBuild(
                    pid: cached.agentPID, start: cached.start, facts: cached.facts)
            case .opencode:
                evidence = try await checkCachedOpenCode(
                    labels: labels, pid: cached.agentPID, start: cached.start, facts: cached.facts)
            case .pi, .omp:
                evidence = try await checkCachedPiFamily(
                    labels: labels, pid: cached.agentPID, start: cached.start, facts: cached.facts)
            case .droid:
                let directory = record.foreground?.cwd ?? record.cwd
                let result = try await checkDroid(
                    pid: cached.agentPID, start: cached.start, process: cached.facts, directory: directory)
                if case .bound = result {
                    evidence = result
                } else {
                    evidence = nil
                }
            case .codex:
                evidence = try await checkCachedCodex(
                    pid: cached.agentPID, start: cached.start, facts: cached.facts)
            case .agy:
                evidence = try await checkCachedAntigravity(
                    pid: cached.agentPID, start: cached.start)
            case .devin, .amp:
                return nil
            }
            if let evidence {
                return evidence
            }
            cache.invalidateProcess(key)
            return nil
        } catch {
            if error is CancellationError || error as? TransportError == .cancelled {
                throw error
            }
            cache.invalidateProcess(key)
            return nil
        }
    }

    private func processKey(
        for record: HerdrCoreTerminalRecord,
        cache: ProcessIdentityCache
    ) -> ProcessIdentityCache.ProcessKey? {
        guard let foreground = record.foreground, let pid = foreground.pid, pid > 0 else { return nil }
        return ProcessIdentityCache.ProcessKey(
            scope: processScope,
            program: program,
            address: record.address,
            terminalIdentity: record.identity,
            foregroundPID: pid,
            foregroundName: foreground.name,
            foregroundArgv: foreground.argv,
            hostSystem: hostSystem,
            serverInstance: cache.serverInstance)
    }

    private func cacheVerifiedProcess(
        key: ProcessIdentityCache.ProcessKey,
        tree: HerdrCoreTerminalProcesses,
        cache: ProcessIdentityCache,
        piCacheable: Bool
    ) {
        guard let pid = agentProcess(in: tree), let process = tree.facts[pid] else { return }
        switch program {
        case .claude:
            guard Self.isClaudeCode(process),
                Self.hasNoTranscriptOff(process),
                transcriptRoot(of: process) != nil
            else { return }
        case .grok:
            guard HerdrCoreAgentRule.names(process.name, "grok"), grokHome(of: process) != nil else { return }
        case .opencode:
            guard process.name == "opencode" else { return }
        case .pi, .omp:
            guard piCacheable, process.name == program.rawValue || isWindowsRuntime(process) else { return }
        case .droid:
            guard process.name == "droid",
                case .value(let home)? = process.variables[Self.homeVariable],
                RemoteFilePath.isAcceptable(home)
            else { return }
        case .codex:
            guard isCodexCacheable(tree: tree, process: process) else { return }
        case .agy:
            guard process.name == "agy",
                tree.walkAnswered,
                !tree.descendants.contains(where: { tree.facts[$0]?.name == "agy" })
            else { return }
        case .devin, .amp:
            return
        }
        cacheProcessIfEligible(key: key, pid: pid, process: process, tree: tree, cache: cache)
    }

    private func cacheProcessIfEligible(
        key: ProcessIdentityCache.ProcessKey,
        pid: String,
        process: HostProcessReader.Facts,
        tree: HerdrCoreTerminalProcesses,
        cache: ProcessIdentityCache
    ) {
        guard pid == tree.root || isSupervisedOhMyPi(process, under: tree.root) || isOnWindows && program == .droid,
            tree.root == String(key.foregroundPID),
            tree.rootIsForeground,
            tree.sharesScope(pid),
            let scope = tree.scope,
            case .value(let start) = process.start
        else { return }
        var stripped = process
        stripped.openFiles = .unavailable
        stripped.descendants = .unavailable
        cache.storeProcess(
            ProcessIdentityCache.ProcessEntry(
                agentPID: pid,
                start: start,
                facts: stripped,
                scope: scope,
                scriptInterpreter: tree.scriptInterpreter,
                storedAt: .now),
            for: key)
    }

    private static func hasNoTranscriptOff(_ process: HostProcessReader.Facts) -> Bool {
        guard case .value(let names) = process.nonEmptyNames else { return false }
        return !ChatTranscriptOffVariable.allCases.contains { names.contains($0.rawValue) }
    }

    private func checkCachedClaudeCode(
        labels: [String: String],
        pid: String,
        start: String,
        facts: HostProcessReader.Facts
    ) async throws -> ChatSessionEvidence? {
        guard let configRoot = transcriptRoot(of: facts) else { return nil }
        if let entry = try await readEntry(under: configRoot, pid: pid, start: start) {
            return .bound(sessionID: entry.sessionID, transcriptRoot: configRoot, directory: entry.directory)
        }
        if let value = labels[HerdrCoreSessionHint.sessionLabel],
            let hint = HerdrCoreSessionHint(label: value),
            String(hint.pid) == pid,
            hint.start == start,
            let session = ConversationReference.canonicalUUID(hint.session)
        {
            return .bound(sessionID: session, transcriptRoot: configRoot, directory: nil)
        }
        return nil
    }

    /// Nothing binds exactly, and a Codex on the shared daemon still gets only its
    /// message, because a confirmation could not hold there either (ADR 0034).
    private func evidenceOfAnUnconfirmedProgram(
        _ record: HerdrCoreTerminalRecord, tree: HerdrCoreTerminalProcesses
    ) async throws -> ChatSessionEvidence {
        guard program == .codex, let pid = codexAgent(in: tree), let process = tree.facts[pid],
            try await isCodexOnSharedDaemon(record, tree: tree, process: process)
        else { return cannotTell }
        return .unavailable(.codexSharedDaemon)
    }

    package var cannotTell: ChatSessionEvidence {
        .unavailable(cannotTellReason)
    }

    package var multipleSessions: ChatSessionEvidence {
        .unavailable(hostSystem.multipleSessions(program))
    }

    /// A Pi or Oh My Pi in a Rex terminal has its own reason, since what names
    /// its session there is offered in Chat and by no Host Helper (ADR 0056).
    package var cannotTellReason: ChatUnavailableReason {
        if case .rex = processScope, program.namesItsSessionThroughHeelersExtension {
            return .cannotTellSessionOnRex(program, extensionInPlace: false)
        }
        return hostSystem.cannotTellSession(program)
    }

    /// A native Windows Host, whose foreground can be the PowerShell a program runs
    /// under, and up to herdr-core 0.1.20 is always the Terminal's first process, and
    /// whose processes go by their image's name (herdr compatibility). Only the programs in
    /// `HostCapabilities.windowsCoreChatCandidates` are checked there.
    package var isOnWindows: Bool { hostSystem == .windows }

    /// A macOS Host, where Grok Build's start, Oh My Pi's terminal name and a Terminal
    /// that runs one of Apple's own binaries each read differently (herdr compatibility).
    package var isOnMacOS: Bool { hostSystem == .macOS }

    /// Where a program says its session started, in the form the Host writes paths.
    package func startDirectory(_ directory: String?) -> String? {
        directory.flatMap { RemoteHostPath.isStartDirectory($0, allowingWindows: isOnWindows) ? $0 : nil }
    }

    /// What one exec asks of a Terminal's processes, for this program's agent and
    /// its evidence.
    package struct ProcessAsk {
        package var values: [String] = []
        package var namesOf: [String] = []
        package var arguments: [String] = []
        package var preservesArgumentOrder = false
        package var readsOpenFiles = false
    }

    package var processAsk: ProcessAsk {
        switch program {
        case .claude:
            ProcessAsk(
                values: [Self.homeVariable, Self.configVariable],
                namesOf: ChatTranscriptOffVariable.allCases.map(\.rawValue),
                arguments: isOnWindows ? [Self.claudeSearchServer] : [])
        case .codex: codexProcessAsk
        case .grok: grokProcessAsk
        case .devin: ProcessAsk(arguments: DevinSession.arguments, readsOpenFiles: true)
        case .droid:
            if case .tmux = processScope {
                ProcessAsk(values: [Self.homeVariable, Self.factoryHomeOverride])
            } else {
                ProcessAsk(values: [Self.homeVariable])
            }
        case .opencode:
            if case .rex = processScope {
                ProcessAsk(values: [Self.homeVariable, Self.xdgConfigHomeVariable])
            } else {
                ProcessAsk()
            }
        case .amp: ProcessAsk()
        case .pi, .omp: piFamilyProcessAsk
        case .agy: antigravityProcessAsk
        }
    }

    private func checkAsk(for record: HerdrCoreTerminalRecord) -> ProcessAsk {
        var ask = processAsk
        if program == .opencode, isOnWindows,
            let session = record.labels[HerdrCoreLaunch.sessionHintLabel].flatMap(OpenCodeSessionID.init)
        {
            ask.arguments = ["-s", session.rawValue]
            ask.preservesArgumentOrder = true
        }
        return ask
    }

    /// The process that is this program's Agent, by ADR 0034's rule for it. Nil when
    /// two are equally near, or, for Pi and Oh My Pi, when no process is named for it.
    package func agentProcess(in tree: HerdrCoreTerminalProcesses) -> String? {
        switch program {
        case .claude:
            isOnWindows
                ? tree.agentOnWindows(
                    isAgent: Self.isClaudeCode, followsLauncher: true,
                    isTool: { Self.isToolOfClaudeCode($0) || Self.carries(Self.claudeSearchServer, $0) },
                    runtimes: Self.windowsRuntimes)
                : (tree.agent(
                    isAgent: Self.isClaudeCode, followsLauncher: true, isTool: Self.isToolOfClaudeCode)
                    ?? (tree.rootIsForeground ? nil : tree.leafRuntimeAgent(runtimes: Self.windowsRuntimes)))
        case .codex: codexAgent(in: tree)
        case .grok:
            isOnWindows
                ? tree.agentOnWindows(isAgent: { HerdrCoreAgentRule.names($0?.name, "grok") })
                : tree.agent(isAgent: { HerdrCoreAgentRule.names($0?.name, "grok") })
        case .devin: tree.nearestAgent(isAgent: { $0?.name == "devin" })
        case .droid:
            isOnWindows
                ? tree.agentOnWindows(isAgent: { $0?.name == "droid" }) : tree.agent(isAgent: { $0?.name == "droid" })
        case .amp: tree.agent(isAgent: { $0?.name == "amp" })
        case .opencode:
            isOnWindows
                ? tree.agentOnWindows(isAgent: { $0?.name == "opencode" })
                : tree.agent(isAgent: { $0?.name == "opencode" })
        case .pi, .omp: piFamilyAgent(in: tree)
        // A native binary that calls itself `agy`, with nothing of its own under
        // it at the prompt (agy 1.5.3, `host-evidence/agy`).
        case .agy:
            isOnWindows
                ? tree.agentOnWindows(isAgent: { $0?.name == "agy" }) : tree.agent(isAgent: { $0?.name == "agy" })
        }
    }

    /// Where the Agent's own process says its Transcripts are, which a program with
    /// no files lacks (ADR 0034). Nil also when the process cannot say.
    package func transcriptRoot(of process: HostProcessReader.Facts) -> String? {
        switch program {
        case .claude: Self.configRoot(of: process, variable: Self.configVariable, underHome: ".claude")
        case .codex: codexHome(of: process)
        case .grok: grokHome(of: process)
        case .opencode, .droid, .devin, .amp: nil
        case .pi, .omp: piFamilySessions(of: process)
        case .agy: antigravityRoot(of: process)
        }
    }

    package func devinTarget(_ record: HerdrCoreTerminalRecord, tree: HerdrCoreTerminalProcesses, scope: String) async throws -> DroidDialogTarget? {
        guard let pid = agentProcess(in: tree) else { return nil }
        return try await DevinSession.target(root: pid, members: tree.descendants.filter(tree.sharesScope), facts: tree.facts,
            directory: record.foreground?.cwd ?? record.cwd, scope: scope, files: files)
    }

    package func ampProcess(in tree: HerdrCoreTerminalProcesses, foreground: HerdrCoreForeground?) -> String? {
        if let pid = agentProcess(in: tree) { return pid }
        guard tree.rootIsForeground, tree.sharesScope(tree.root),
            let executable = foreground?.argv.first
        else { return nil }
        let base = executable.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last?.lowercased() ?? ""
        if base == "amp" { return tree.root }
        let runtimes: Set<String> = ["node", "nodejs", "bun", "deno"]
        if runtimes.contains(base), let foreground,
            HerdrCoreAgentRule.program(arguments: foreground.argv, name: foreground.name) == .known(ChatProgram.amp.rawValue)
        {
            return tree.root
        }
        return nil
    }

    /// The hook atomically replaces one file per foreground Droid, except on
    /// Windows, where nothing reads it. A label can wake Chat, but only the
    /// process's current record authorizes a send.
    package func droidDialogTarget(_ record: HerdrCoreTerminalRecord, scope: String) async throws -> DroidDialogTarget? {
        let directory = record.foreground?.cwd ?? record.cwd
        if program == .droid, let cache = ProcessIdentityCache.current,
            let key = processKey(for: record, cache: cache),
            let cached = cache.lookupProcess(key)
        {
            do {
                if case .bound(let id, let folder, _) = try await checkDroid(
                    pid: cached.agentPID, start: cached.start, process: cached.facts, directory: directory)
                {
                    return .init(
                        scope: scope, pid: cached.agentPID, start: cached.start, directory: directory,
                        sessionID: id, transcriptFolder: folder, userHooksDisabled: false)
                }
            } catch {
                if error is CancellationError || error as? TransportError == .cancelled { throw error }
            }
            cache.invalidateProcess(key)
        }
        guard let tree = try await readTerminalProcesses(of: record, ask: processAsk) else { return nil }
        if program == .devin { return try await devinTarget(record, tree: tree, scope: scope) }
        guard let pid = agentProcess(in: tree), let process = tree.facts[pid], process.name == "droid",
              case .value(let start) = process.start else { return nil }
        let id: String?
        let folder: String?
        switch try await checkDroid(pid: pid, start: start, process: process, directory: directory) {
        case .bound(let session, let root, _):
            (id, folder) = (session, root)
            if let cache = ProcessIdentityCache.current, let key = processKey(for: record, cache: cache) {
                cacheProcessIfEligible(key: key, pid: pid, process: process, tree: tree, cache: cache)
            }
        case .unavailable(.cannotTellSession(.droid)), .unavailable(.cannotTellSessionOnWindows(.droid)),
            .unavailable(.droidSessionUnconfirmed): (id, folder) = (nil, nil)
        default: return nil
        }
        var disabled = false
        if id == nil, !isOnWindows, case .value(let home)? = process.variables[Self.homeVariable], RemoteFilePath.isAcceptable(home),
           let settings = try? await files.read(.init(path: RemoteFilePath.join(home, ".factory", "settings.json"), offset: 0, maxBytes: 256 << 10)) {
            disabled = DroidChatHook.disabled(in: settings.data)
        }
        return .init(scope: scope, pid: pid, start: start, directory: directory,
                     sessionID: id, transcriptFolder: folder, userHooksDisabled: disabled)
    }

    private func checkDroid(_ tree: HerdrCoreTerminalProcesses, directory: String) async throws -> ChatSessionEvidence {
        guard let pid = agentProcess(in: tree), let process = tree.facts[pid], process.name == "droid",
              case .value(let start) = process.start else { return cannotTell }
        return try await checkDroid(pid: pid, start: start, process: process, directory: directory)
    }

    private func checkDroid(
        pid: String, start: String, process: HostProcessReader.Facts, directory: String
    ) async throws -> ChatSessionEvidence {
        guard case .value(let home)? = process.variables[Self.homeVariable],
              RemoteFilePath.isAcceptable(home) else { return cannotTell }
        if isOnWindows {
            guard let active = try await foregroundDroid?(pid, start, home, directory),
                  let id = ConversationReference.canonicalUUID(active.session),
                  let folder = DroidTranscriptLocator.reportedFolder(file: active.file, sessionID: id)
            else { return cannotTell }
            return .bound(sessionID: id, transcriptRoot: folder, directory: nil)
        }
        let path = RemoteFilePath.join(home, ".factory", "heeler-session", "\(pid).json")
        let slice = try await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: Self.entryLimit))
        guard slice.length != nil, slice.data.count < Self.entryLimit,
              let hint = HerdrCoreSessionHint(label: String(decoding: slice.data, as: UTF8.self)),
              String(hint.pid) == pid, hint.start == start,
              let id = ConversationReference.canonicalUUID(hint.session), let file = hint.file,
              let folder = DroidTranscriptLocator.reportedFolder(file: file, sessionID: id)
        else { return cannotTell }
        if let foregroundDroid {
            var factoryHome = home
            if case .tmux = processScope, case .value(let override)? = process.variables[Self.factoryHomeOverride],
               !override.isEmpty {
                guard RemoteFilePath.isAcceptable(override) else { return cannotTell }
                factoryHome = override
            }
            guard let active = try await foregroundDroid(pid, start, factoryHome, directory),
                  active.session == id, active.file == file else { return .unavailable(.droidSessionUnconfirmed) }
        }
        return .bound(sessionID: id, transcriptRoot: folder, directory: nil)
    }

    private func checkClaudeCode(
        _ record: HerdrCoreTerminalRecord, tree: HerdrCoreTerminalProcesses, coreCarries: Set<String>
    ) async throws -> ChatSessionEvidence {
        guard let pid = agentProcess(in: tree), let process = tree.facts[pid], case .value(let start) = process.start
        else { return cannotTell }

        let hints = await readHints(in: record, tree: tree, pid: pid, start: start)

        var transcriptOff: ChatSessionEvidence?
        if case .value(let names) = process.nonEmptyNames,
            let variable = ChatTranscriptOffVariable.allCases.first(where: { names.contains($0.rawValue) })
        {
            transcriptOff = .unavailable(
                .transcriptOff(variable, coreCarriesIt: coreCarries.contains(variable.rawValue)))
            // Claude Code saves no Transcript whatever this one holds, and still
            // keeps a registry entry, so an entry proves nothing.
            if names.contains(ChatTranscriptOffVariable.skipPromptHistory.rawValue), let transcriptOff {
                return transcriptOff
            }
        }
        guard let configRoot = transcriptRoot(of: process) else { return transcriptOff ?? cannotTell }
        // Claude Code honors `CLAUDE_CODE_CHILD_SESSION` only for some values and
        // surroundings: 2.1.316 ignored `made-up` and kept both an entry and a
        // Transcript (#579). Its own entry says which happened.
        if let entry = try await readEntry(under: configRoot, pid: pid, start: start) {
            return .bound(sessionID: entry.sessionID, transcriptRoot: configRoot, directory: entry.directory)
        }
        if let transcriptOff { return transcriptOff }
        for hint in hints {
            if let session = ConversationReference.canonicalUUID(hint.session) {
                return .bound(sessionID: session, transcriptRoot: configRoot, directory: nil)
            }
        }
        return cannotTell
    }

    // MARK: Process

    /// One exec's facts about a Terminal: its own process and the foreground's
    /// descendants. Nil when it shows no scope to follow, which on macOS takes more:
    /// the Terminal's own process is usually `/bin/zsh`, whose environment a Mac with
    /// SIP on withholds, so the foreground's scope stands in for it. With both withheld, a
    /// walk that answered still says which processes are there, and no process is the
    /// Agent (herdr compatibility). `root` stands in for a foreground the core has not
    /// sampled yet.
    package func readTerminalProcesses(
        of record: HerdrCoreTerminalRecord, ask: ProcessAsk, from root: Int? = nil
    ) async throws -> HerdrCoreTerminalProcesses? {
        let isAmpLocationAsk = program == .amp && root == nil
            && ask.values == [Self.homeVariable, Self.xdgConfigHomeVariable]
            && ask.namesOf.isEmpty && ask.arguments.isEmpty && !ask.readsOpenFiles
        if isAmpLocationAsk, !isOnWindows, let cache = ProcessIdentityCache.current,
            let key = processKey(for: record, cache: cache),
            let cached = cache.lookupProcess(key)
        {
            return HerdrCoreTerminalProcesses(
                facts: [cached.agentPID: cached.facts],
                root: cached.agentPID,
                scope: cached.scope,
                rootIsForeground: true,
                scriptInterpreter: cached.scriptInterpreter)
        }
        guard let tree = try await readTerminalProcessesUncached(of: record, ask: ask, from: root) else {
            return nil
        }
        if isAmpLocationAsk, !isOnWindows, let cache = ProcessIdentityCache.current,
            let key = processKey(for: record, cache: cache),
            let pid = ampProcess(in: tree, foreground: record.foreground),
            let process = tree.facts[pid],
            AmpPluginLocation(pid: key.foregroundPID, facts: process) != nil
        {
            cacheProcessIfEligible(key: key, pid: pid, process: process, tree: tree, cache: cache)
        }
        return tree
    }

    private func readTerminalProcessesUncached(
        of record: HerdrCoreTerminalRecord, ask: ProcessAsk, from root: Int? = nil
    ) async throws -> HerdrCoreTerminalProcesses? {
        switch processScope {
        case .herdrCore:
            guard let terminalPid = record.pid, let foreground = record.foreground?.pid ?? root else { return nil }
            let root = String(foreground)
            let scopeVariable = HerdrCoreTerminalProcesses.scopeVariable
            let request = HostProcessReader.Request(
                pids: Array(Set([String(terminalPid), root])).sorted(),
                readsStart: true,
                valuesOf: [scopeVariable] + ask.values,
                namesOf: ask.namesOf,
                readsOpenFiles: ask.readsOpenFiles,
                argumentsAmong: ask.arguments,
                preservesArgumentOrder: ask.preservesArgumentOrder,
                descendantsOf: root)
            let facts = try await processes(request)
            func scope(of pid: String) -> String? {
                guard case .value(let scope)? = facts[pid]?.variables[scopeVariable], !scope.isEmpty else { return nil }
                return scope
            }
            if let scope = scope(of: String(terminalPid)) {
                return HerdrCoreTerminalProcesses(
                    facts: facts, root: root, scope: scope, scriptInterpreter: scriptInterpreter(of: record))
            }
            guard isOnMacOS, facts[String(terminalPid)]?.variables[scopeVariable] == .unavailable else { return nil }
            let tree = HerdrCoreTerminalProcesses(
                facts: facts, root: root, scope: scope(of: root), scriptInterpreter: scriptInterpreter(of: record))
            return tree.scope != nil || tree.walkAnswered ? tree : nil
        case .tmux(let paneID, let socketPath, let serverPID):
            let foregroundPID = record.foreground?.pid
            guard let rootPID = foregroundPID ?? root ?? record.pid else { return nil }
            let root = String(rootPID)
            let terminal = record.pid.map(String.init)
            let pids = terminal.map { Array(Set([$0, root])).sorted() } ?? [root]
            let request = HostProcessReader.Request(
                pids: pids,
                readsStart: true,
                valuesOf: [
                    HerdrCoreTerminalProcesses.tmuxVariable,
                    HerdrCoreTerminalProcesses.tmuxPaneVariable,
                ] + ask.values,
                namesOf: ask.namesOf,
                readsOpenFiles: ask.readsOpenFiles,
                argumentsAmong: ask.arguments,
                preservesArgumentOrder: ask.preservesArgumentOrder,
                descendantsOf: root)
            let facts = try await processes(request)
            let expected = HerdrCoreTerminalProcesses.Scope.tmux(
                paneID: paneID, socketPath: socketPath, serverPID: serverPID, macOS: isOnMacOS)
            let tree = HerdrCoreTerminalProcesses(
                facts: facts, root: root, scope: expected, rootIsForeground: foregroundPID != nil,
                scriptInterpreter: scriptInterpreter(of: record))
            if tree.sharesScope(root) || terminal.map(tree.sharesScope) == true {
                return tree
            }
            let withheld = terminal.map(tree.scopeIsUnavailable) ?? tree.scopeIsUnavailable(root)
            guard isOnMacOS, withheld, tree.walkAnswered else { return nil }
            return tree
        case .rex(let sessionID, let blockID, let foregroundNames, _):
            return try await readRexTerminalProcesses(
                of: record, ask: ask, from: root,
                sessionID: sessionID, blockID: blockID, foregroundNames: foregroundNames)
        }
    }

    private func scriptInterpreter(of record: HerdrCoreTerminalRecord) -> String? {
        let arguments: [String]
        if case .rex(_, _, _, let words) = processScope {
            arguments = words
        } else {
            arguments = record.foreground?.argv ?? []
        }
        return HerdrCoreAgentRule.interpreter(arguments: arguments, runningKind: program.rawValue)
    }

    /// A Rex terminal's processes, from the foreground Rex names, the group
    /// leader holding its terminal. Rex gives no process of the terminal's
    /// own, so the foreground's scope is the one to follow. That pid is the
    /// foreground only while the read finds it under a name Rex gave it: one
    /// reused since says nothing. A multiplexer run inside the terminal sets
    /// its own variables for its panes, which keep the terminal's `REX_*`,
    /// so a process whose tmux or herdr-core variables differ from the
    /// foreground's is in another terminal. On a Mac that withholds the
    /// foreground's environment, a walk that answered still says which
    /// processes are there, and only one carrying none of those variables
    /// is in scope (rex-compatibility.md).
    ///
    /// The walk names processes, the foreground included, only when it answers:
    /// past its cap it names none. The foreground then counts only by carrying
    /// the terminal's own variables, and nothing under it is in sight, as on the
    /// other kinds.
    private func readRexTerminalProcesses(
        of record: HerdrCoreTerminalRecord, ask: ProcessAsk, from root: Int?,
        sessionID: String, blockID: String, foregroundNames: Set<String>
    ) async throws -> HerdrCoreTerminalProcesses? {
        guard let rootPID = record.foreground?.pid ?? root else { return nil }
        let root = String(rootPID)
        let nested = HerdrCoreTerminalProcesses.nestedMultiplexerVariables(onWindows: isOnWindows)
        let request = HostProcessReader.Request(
            pids: [root],
            readsStart: true,
            valuesOf: [HerdrCoreTerminalProcesses.rexSessionVariable, HerdrCoreTerminalProcesses.rexBlockVariable]
                + nested + ask.values,
            namesOf: ask.namesOf,
            readsOpenFiles: ask.readsOpenFiles,
            argumentsAmong: ask.arguments,
            preservesArgumentOrder: ask.preservesArgumentOrder,
            descendantsOf: root,
            prefersDarwinChildPIDs: isOnMacOS && program == .devin)
        let facts = try await processes(request)
        guard let rootFacts = facts[root] else { return nil }
        if let name = rootFacts.name {
            guard HerdrCoreTerminalProcesses.isNamed(name, oneOf: foregroundNames) else { return nil }
        } else if case .value = rootFacts.descendants {
            // A walk that answered without it: the process is gone.
            return nil
        }
        var outer: [String: HostProcessReader.Variable] = [:]
        for variable in nested {
            if case .value(let value)? = facts[root]?.variables[variable] {
                outer[variable] = .value(value)
            } else {
                outer[variable] = .unset
            }
        }
        let tree = HerdrCoreTerminalProcesses(
            facts: facts, root: root, scope: .rex(sessionID: sessionID, blockID: blockID, outer: outer),
            scriptInterpreter: scriptInterpreter(of: record))
        if tree.sharesScope(root) { return tree }
        guard isOnMacOS, tree.scopeIsUnavailable(root), tree.walkAnswered else { return nil }
        return tree
    }

    private static func isToolOfClaudeCode(_ process: HostProcessReader.Facts?) -> Bool {
        guard case .value(let names)? = process?.nonEmptyNames else { return false }
        return names.contains(ChatTranscriptOffVariable.childSession.rawValue)
    }

    static func carries(_ argument: String, _ process: HostProcessReader.Facts?) -> Bool {
        guard case .value(let arguments)? = process?.arguments else { return false }
        return arguments.contains(argument)
    }

    /// Node takes the title `claude`, and the native installer's binary is
    /// `claude`, or its version when run from `versions/` directly.
    static func isClaudeCode(_ process: HostProcessReader.Facts?) -> Bool {
        guard let name = process?.name else { return false }
        return name == "claude" || name.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil
    }

    /// A program's config root: the Agent's own variable, or a folder under its
    /// `HOME`. The Host's Default Account follows the core's environment, which
    /// can differ (ADR 0034).
    package static func configRoot(
        of process: HostProcessReader.Facts, variable: String, underHome folder: String
    ) -> String? {
        switch process.variables[variable] {
        case .value(let directory)?:
            guard RemoteFilePath.isAcceptable(directory) else { return nil }
            return directory.count > 1 && directory.hasSuffix("/") ? String(directory.dropLast()) : directory
        case .unset?:
            guard case .value(let home)? = process.variables[homeVariable], RemoteFilePath.isAcceptable(home) else {
                return nil
            }
            return RemoteFilePath.join(home, folder)
        case .unavailable?, nil:
            return nil
        }
    }

    // MARK: Registry

    /// On Windows Claude Code 2.1.286 and 2.1.316 wrote the creation FILETIME as
    /// decimal digits in `procStart`, with no `procStartFt` (one machine, herdr-core
    /// 0.1.16, 2026-11-03), though 2.1.316's source text names `procStartFt` there.
    /// A Windows read takes `procStartFt` and falls back to `procStart` (herdr
    /// compatibility).
    private struct RegistryEntry: Decodable {
        let pid: Int?
        let sessionId: String
        let procStart: String?
        let procStartFt: String?
        let cwd: String?
    }

    func readEntry(
        under configRoot: String, pid: String, start: String
    ) async throws -> (sessionID: String, directory: String?)? {
        let path = RemoteFilePath.join(configRoot, "sessions", "\(pid).json")
        let slice = try await files.read(RemoteFileRange(path: path, offset: 0, maxBytes: Self.entryLimit))
        guard slice.length != nil, slice.data.count < Self.entryLimit,
            let entry = try? JSONDecoder().decode(RegistryEntry.self, from: slice.data),
            (isOnWindows ? entry.procStartFt ?? entry.procStart : entry.procStart) == start,
            entry.pid.map(String.init) == pid,
            let sessionID = ConversationReference.canonicalUUID(entry.sessionId)
        else { return nil }
        return (sessionID, startDirectory(entry.cwd))
    }

    // MARK: Hints

    /// The session hint for this process. The labels
    /// are read after the exec, not taken from the record the check began on: a
    /// process writes its label once, as its session starts, which may be while the
    /// exec runs. A failure to clear leaves it for the next check. For that reason a
    /// label from a process of the Agent's own name still running below the foreground
    /// stays and binds nothing: under a wrapper of that name it may be the real Agent,
    /// or a subagent, and the real one would not write the label again (ADR 0034).
    package func readHints(
        in record: HerdrCoreTerminalRecord, tree: HerdrCoreTerminalProcesses, pid: String, start: String
    ) async -> [HerdrCoreSessionHint] {
        let labels = await currentLabels() ?? record.labels
        guard let value = labels[HerdrCoreSessionHint.sessionLabel] else { return [] }
        if let hint = HerdrCoreSessionHint(label: value) {
            if String(hint.pid) == pid, hint.start == start { return [hint] }
            if tree.isRunning(String(hint.pid), from: hint.start, underTheNameOf: pid) { return [] }
        }
        if !Self.leavesLabels { try? await clearLabels([HerdrCoreSessionHint.sessionLabel: value]) }
        return []
    }
}

/// What one exec shows of a Terminal's processes, and which of them is the Agent.
package struct HerdrCoreTerminalProcesses: Sendable {
    package static let scopeVariable = "HC_SCOPE"
    package static let tmuxVariable = "TMUX"
    package static let tmuxPaneVariable = "TMUX_PANE"
    /// What Rex sets for every program in a terminal: its block id, and up
    /// to 0.1.0-preview.14 its session id. Rex 0.1.0-preview.23 sets
    /// `REX_BLOCK` and no `REX_SESSION`, on macOS and Windows alike, and a
    /// block id names one block on the server (rex-compatibility.md).
    package static let rexSessionVariable = "REX_SESSION"
    package static let rexBlockVariable = "REX_BLOCK"
    /// What a multiplexer Heeler knows sets for the programs in its own
    /// panes, so a process run in one inside a Rex terminal shows it.
    package static let nestedMultiplexerVariables = [tmuxVariable, tmuxPaneVariable, scopeVariable]

    /// Those a read asks for. Native Windows runs no tmux, so it asks for
    /// herdr-core's alone.
    package static func nestedMultiplexerVariables(onWindows: Bool) -> [String] {
        onWindows ? [scopeVariable] : nestedMultiplexerVariables
    }

    package struct TmuxEnvironment: Equatable, Sendable {
        package let socketPath: String
        package let serverPID: Int

        /// tmux keeps the spelling it started with in TMUX. On a Mac the
        /// locator can report the physical /private/tmp or /private/var path.
        package func matches(socket: String, pid: Int, macOS: Bool) -> Bool {
            guard serverPID == pid else { return false }
            if socketPath == socket { return true }
            guard macOS else { return false }
            func physical(_ path: String) -> String {
                if RemoteFilePath.isAcceptable(path), path.hasPrefix("/tmp/") || path.hasPrefix("/var/") {
                    return "/private" + path
                }
                return path
            }
            return physical(socketPath) == physical(socket)
        }

        package init(
            socketPath: String,
            serverPID: Int
        ) {
            self.socketPath = socketPath
            self.serverPID = serverPID
        }
    }

    package enum Scope: Equatable, Sendable {
        case herdrCore(String)
        case tmux(paneID: String, socketPath: String, serverPID: Int, macOS: Bool = false)
        /// `outer` is what the terminal's foreground carries of each of
        /// `nestedMultiplexerVariables` the read asked for, a value or unset,
        /// which a process in the terminal carries too.
        case rex(sessionID: String, blockID: String, outer: [String: HostProcessReader.Variable])
        case wholeTree
    }

    package let facts: [String: HostProcessReader.Facts]
    package let root: String
    /// Nil when macOS withheld every process that could say it, so none is the Agent.
    package let scope: Scope?
    /// True when `root` is `record.foreground.pid`; false when `root` is a tmux Pane's
    /// `pane_pid` (often an interactive shell rather than the foreground job).
    package let rootIsForeground: Bool
    package let scriptInterpreter: String?

    package init(
        facts: [String: HostProcessReader.Facts], root: String, scope: Scope?,
        rootIsForeground: Bool = true, scriptInterpreter: String? = nil
    ) {
        self.facts = facts
        self.root = root
        self.scope = scope
        self.rootIsForeground = rootIsForeground
        self.scriptInterpreter = scriptInterpreter
    }

    package init(
        facts: [String: HostProcessReader.Facts], root: String, scope: String?, scriptInterpreter: String? = nil
    ) {
        self.init(
            facts: facts, root: root, scope: scope.map(Scope.herdrCore), rootIsForeground: true,
            scriptInterpreter: scriptInterpreter)
    }

    /// Parses `<socket>,<server pid>,<session>` from `TMUX`, allowing commas inside
    /// `<socket>`.
    package static func parseTmuxEnvironment(_ value: String) -> TmuxEnvironment? {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }
        let session = parts[parts.count - 1]
        let pidPart = parts[parts.count - 2]
        let socketPath = parts.dropLast(2).joined(separator: ",")
        guard socketPath.hasPrefix("/"),
            !session.isEmpty, session.allSatisfy({ $0.isASCII && $0.isNumber }),
            !pidPart.isEmpty, pidPart.allSatisfy({ $0.isASCII && $0.isNumber }),
            let serverPID = Int(pidPart), serverPID > 0
        else { return nil }
        return TmuxEnvironment(socketPath: socketPath, serverPID: serverPID)
    }

    /// Whether this process is in the Terminal, as far as its environment says.
    package func sharesScope(_ pid: String) -> Bool {
        guard let scope, let variables = facts[pid]?.variables else { return false }
        switch scope {
        case .herdrCore(let expected):
            return variables[Self.scopeVariable] == .value(expected)
        case .tmux(let paneID, let socketPath, let serverPID, let macOS):
            guard variables[Self.tmuxPaneVariable] == .value(paneID),
                case .value(let rawTmux)? = variables[Self.tmuxVariable],
                let parsed = Self.parseTmuxEnvironment(rawTmux)
            else { return false }
            return parsed.matches(socket: socketPath, pid: serverPID, macOS: macOS)
        case .rex(let sessionID, let blockID, let outer):
            // A server that sets no session id leaves the block's to say it.
            guard variables[Self.rexBlockVariable] == .value(blockID),
                variables[Self.rexSessionVariable] == .value(sessionID)
                    || variables[Self.rexSessionVariable] == .unset
            else { return false }
            return outer.allSatisfy { name, value in variables[name] == value }
        case .wholeTree:
            return true
        }
    }

    package func scopeIsUnavailable(_ pid: String) -> Bool {
        guard let variables = facts[pid]?.variables else { return false }
        switch scope {
        case .herdrCore, nil:
            return variables[Self.scopeVariable] == .unavailable
        case .tmux:
            return variables[Self.tmuxVariable] == .unavailable || variables[Self.tmuxPaneVariable] == .unavailable
        case .rex:
            return variables[Self.rexBlockVariable] == .unavailable
        case .wholeTree:
            return false
        }
    }

    /// Whether a process read's `name` is one of `names`: Linux gives the
    /// kernel's name, cut to 15 bytes.
    package static func isNamed(_ name: String, oneOf names: Set<String>) -> Bool {
        names.contains { candidate in
            candidate == name
                || (candidate.utf8.count > 15 && String(decoding: candidate.utf8.prefix(15), as: UTF8.self) == name)
        }
    }

    /// Whether this process, from this start, runs below the foreground under the
    /// name `agent` goes by.
    package func isRunning(_ pid: String, from start: String, underTheNameOf agent: String) -> Bool {
        descendants.contains(pid) && sharesScope(pid) && facts[pid]?.start == .value(start)
            && facts[pid]?.name == facts[agent]?.name
    }

    /// On Windows the foreground can be a PowerShell that is never the Agent, for the
    /// Terminal's whole life up to herdr-core 0.1.20, and a program under npm goes by
    /// its runtime's image. So: the nearest process named for the program, the
    /// foreground included, else the nearest runtime under the foreground,
    /// with no following past it, since its children go by the same name whatever they
    /// are. What then proves it the Agent is its pid and start matching what the
    /// program recorded (ADR 0034).
    package func agentOnWindows(
        isAgent: (HostProcessReader.Facts?) -> Bool, followsLauncher: Bool = false,
        isTool: (HostProcessReader.Facts?) -> Bool = { _ in false }, runtimes: Set<String> = []
    ) -> String? {
        if let found = nearestAgent(isAgent: isAgent, followsLauncher: followsLauncher, isTool: isTool) {
            return found
        }
        return nearestAgent(isAgent: { $0?.name.map(runtimes.contains) ?? false })
    }

    /// As ``agent(isAgent:followsLauncher:isTool:skips:)``, without its fallback to the
    /// foreground: only a process `isAgent` itself says is one.
    package func nearestAgent(
        isAgent: (HostProcessReader.Facts?) -> Bool, followsLauncher: Bool = false,
        isTool: (HostProcessReader.Facts?) -> Bool = { _ in false }
    ) -> String? {
        agent(isAgent: isAgent, followsLauncher: followsLauncher, isTool: isTool).flatMap {
            isAgent(facts[$0]) ? $0 : nil
        }
    }

    package func onlyChild(of pid: String, where matches: (HostProcessReader.Facts?) -> Bool) -> String? {
        let children = descendants.filter { sharesScope($0) && facts[$0]?.parent == pid && matches(facts[$0]) }
        return children.count == 1 ? children[0] : nil
    }

    package func nearestScriptInterpreter() -> String? {
        guard let scriptInterpreter else { return nil }
        return nearestAgent(isAgent: { $0?.name?.lowercased() == scriptInterpreter })
    }

    /// The foreground's descendants, whatever scope they carry.
    package var descendants: [String] {
        guard case .value(let descendants)? = facts[root]?.descendants else { return [] }
        return descendants
    }

    /// Whether ``descendants`` is the whole tree, so a process it leaves out is not there.
    package var walkAnswered: Bool {
        if case .value? = facts[root]?.descendants { true } else { false }
    }

    /// The nearest process to the foreground that calls itself the program, or
    /// the foreground itself when nothing under it could be, which a process whose
    /// environment cannot be read could. Nil when two are equally near. A process
    /// `skips` names counts for nothing, and neither do those of another scope.
    /// `followsLauncher` goes on past a launcher into the process it started under
    /// the same name, unless `isTool` says that one is the program's own tool and its
    /// parent is not.
    package func agent(
        isAgent: (HostProcessReader.Facts?) -> Bool, followsLauncher: Bool = false,
        isTool: (HostProcessReader.Facts?) -> Bool = { _ in false },
        skips: (HostProcessReader.Facts?) -> Bool = { _ in false }
    ) -> String? {
        let rootInScope = sharesScope(root)
        let allowsWithheldRoot: Bool =
            switch scope {
            case .tmux, .rex: scopeIsUnavailable(root)
            case .herdrCore, .wholeTree, nil: false
            }
        guard rootInScope || allowsWithheldRoot else { return nil }
        var children: [String: [String]] = [:]
        for pid in descendants where sharesScope(pid) && !skips(facts[pid]) {
            if let parent = facts[pid]?.parent { children[parent, default: []].append(pid) }
        }
        var level = rootInScope ? [root] : (children[root] ?? [])
        while !level.isEmpty {
            let named = level.filter { isAgent(facts[$0]) }
            if named.count > 1 { return nil }
            if let found = named.first {
                guard followsLauncher else { return found }
                var current = found
                while true {
                    let next = (children[current] ?? []).filter { child in
                        isAgent(facts[child]) && isTool(facts[child]) == isTool(facts[current])
                    }
                    guard next.count == 1 else { return current }
                    current = next[0]
                }
            }
            level = level.flatMap { children[$0] ?? [] }
        }
        let isOutOfSight = descendants.contains { scopeIsUnavailable($0) }
        return rootInScope && rootIsForeground && (children[root] ?? []).isEmpty && !isOutOfSight ? root : nil
    }

    /// On tmux `root` is `pane_pid` (often the Pane's shell), so when nothing is named
    /// for the program, only a leaf runtime (`node`, `bun`, `deno`) with no withheld
    /// descendant can stand in for a script-launched Agent.
    package func leafRuntimeAgent(runtimes: Set<String>) -> String? {
        guard !descendants.contains(where: { scopeIsUnavailable($0) }) else { return nil }
        var children: [String: [String]] = [:]
        for pid in descendants where sharesScope(pid) {
            if let parent = facts[pid]?.parent { children[parent, default: []].append(pid) }
        }
        guard let found = nearestAgent(isAgent: { $0?.name.map(runtimes.contains) ?? false }),
            (children[found] ?? []).isEmpty
        else { return nil }
        return found
    }
}
