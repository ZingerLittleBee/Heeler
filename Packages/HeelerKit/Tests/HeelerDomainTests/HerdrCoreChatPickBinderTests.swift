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
import HeelerExtensionCore

/// A `heeler.chat` label against what a check of the Agent's process finds
/// (ADR 0034), for each program whose exact evidence can be missing.
@Suite("herdr-core Chat pick, binder")
struct HerdrCoreChatPickBinderTests {
    private static let uuid = "e951205e-24af-4a5e-baa7-3ccbebd2de2c"
    private static let other = "0a4a7c8e-7a53-4f0e-8a7e-0d7a4b1f9c11"
    private static let openCodeID = "ses_e6a000000001Abcdefghijklmn"
    private static let home = "/home/dev"
    private static let pid = 40
    private static let start = "145585"

    private static func label(session: String = uuid, file: String? = nil, pid: Int = pid, start: String = start) -> String {
        HerdrCoreSessionHint.pickLabelValue(session: session, file: file, pid: pid, start: start) ?? ""
    }

    private static func record(_ program: ChatProgram, labels: [String: String]) throws -> HerdrCoreTerminalRecord {
        let name = JSONValue.string(program.rawValue)
        let value = JSONValue.object([
            "address": .string("t1"), "cwd": .string("/work/app"), "state": .string("live"),
            "argv": .array([name]), "keep": .bool(false), "title": .string(""),
            "cols": .number(80), "rows": .number(24), "name": .null, "reason": .null,
            "pid": .number(Double(pid)),
            "labels": .object(labels.mapValues(JSONValue.string)),
            "foreground": .object([
                "pid": .number(Double(pid)), "name": name, "argv": .array([name]), "cwd": .string("/work/app"),
            ]),
        ])
        return try JSONDecoder().decode(HerdrCoreTerminalRecord.self, from: JSONEncoder().encode(value))
    }

    private actor LabelLog {
        var cleared: [String] = []
        func clear(_ names: [String]) { cleared += names }
    }

    private struct Rig {
        let program: ChatProgram
        let table = ScriptedProcessTable()
        let files = VirtualHostFiles(home: home)
        let log = LabelLog()
        var droppedPicks: Set<String> = []

        init(_ program: ChatProgram) async {
            self.program = program
            await table.add(
                ScriptedProcessTable.Process(
                    pid: HerdrCoreChatPickBinderTests.pid, name: program.rawValue, start: HerdrCoreChatPickBinderTests.start,
                    environment: ["HC_SCOPE": "scope", "HOME": home]))
        }

        var binder: HerdrCoreSessionBinder {
            let table = table
            let log = log
            let droppedPicks = droppedPicks
            return HerdrCoreSessionBinder(
                program: program,
                processes: { try await table.read($0) },
                files: files.hostFiles(),
                clearLabels: { await log.clear($0.keys.sorted()) },
                isDroppedPick: { droppedPicks.contains($0) })
        }
    }

    private static func root(_ program: ChatProgram) -> String? {
        switch program {
        case .claude: "\(home)/.claude"
        case .codex: "\(home)/.codex"
        case .grok: "\(home)/.grok"
        case .pi: "\(home)/.pi/agent/sessions"
        case .omp: "\(home)/.omp/agent/sessions"
        case .agy: "\(home)/.gemini/antigravity-cli"
        case .opencode, .droid, .devin, .amp: nil
        }
    }

    private nonisolated static let programs: [ChatProgram] = [.claude, .codex, .grok, .opencode, .pi, .omp, .agy]

    private static func conversation(_ program: ChatProgram) -> String {
        program == .opencode ? openCodeID : uuid
    }

    // MARK: Adopting

    @Test(arguments: programs)
    func aLabelForThisProcessBindsAsAPick(_ program: ChatProgram) async throws {
        let rig = await Rig(program)
        let labels = ["heeler.chat": Self.label(session: Self.conversation(program))]

        let evidence = try await rig.binder.check(try Self.record(program, labels: labels))

        #expect(evidence == .picked(sessionID: Self.conversation(program), transcriptRoot: Self.root(program)))
        #expect(await rig.log.cleared.isEmpty)
    }

    /// `pi --no-extensions` on the owner's Mac (2026-11-02): with the extension in
    /// place and no label, a pick still stands, as K8 and K9 used it.
    @Test(arguments: [ChatProgram.pi, .omp])
    func aPickStandsOverAnAgentThatHasNotLoadedTheExtension(_ program: ChatProgram) async throws {
        let rig = await Rig(program)
        let folder = program == .pi ? ".pi/agent/extensions" : ".omp/agent/extensions"
        await rig.files.write("export default function () {}\n", at: "\(Self.home)/\(folder)/heeler-session.js")

        #expect(
            try await rig.binder.check(try Self.record(program, labels: [:]))
                == .unavailable(.extensionNotLoaded(program, turnedOff: false)))
        let evidence = try await rig.binder.check(try Self.record(program, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .picked(sessionID: Self.uuid, transcriptRoot: Self.root(program)))
        #expect(await rig.log.cleared.isEmpty)
    }

    @Test func aPiLabelWithAFileBindsThatFile() async throws {
        let rig = await Rig(.pi)
        let file = "\(Self.home)/.pi/agent/sessions/--work-app--/2026-11-01T07-19-26-219Z_\(Self.uuid).jsonl"

        let evidence = try await rig.binder.check(
            try Self.record(.pi, labels: ["heeler.chat": Self.label(file: file)]))

        #expect(evidence == .picked(sessionID: file, transcriptRoot: Self.root(.pi)))
    }

    // MARK: Dropping

    @Test(arguments: programs)
    func aLabelLeftByAnEarlierProcessIsIgnoredAndCleared(_ program: ChatProgram) async throws {
        for label in [
            Self.label(session: Self.conversation(program), pid: 9),
            Self.label(session: Self.conversation(program), start: "111"),
        ] {
            let rig = await Rig(program)

            let evidence = try await rig.binder.check(try Self.record(program, labels: ["heeler.chat": label]))

            // A bare agy holding nothing has no conversation yet.
            #expect(
                evidence
                    == .unavailable(program == .agy ? .noConversationYet(.agy) : .cannotTellSession(program)))
            #expect(await rig.log.cleared == ["heeler.chat"])
        }
    }

    /// Pi and Oh My Pi find no agent under a shell, so the label's own process is
    /// what says it left.
    @Test func aPiLabelIsClearedOnceAShellHasTheForeground() async throws {
        let table = ScriptedProcessTable()
        await table.add(
            ScriptedProcessTable.Process(
                pid: Self.pid, name: "bash", start: "999", environment: ["HC_SCOPE": "scope", "HOME": Self.home]))
        let log = LabelLog()
        let binder = HerdrCoreSessionBinder(
            program: .pi, processes: { try await table.read($0) }, files: VirtualHostFiles(home: Self.home).hostFiles(),
            clearLabels: { await log.clear($0.keys.sorted()) })

        let evidence = try await binder.check(try Self.record(.pi, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .unavailable(.cannotTellSession(.pi)))
        #expect(await log.cleared == ["heeler.chat"])
    }

    /// The projection says which values these are, for as long as the core may hold them.
    @Test func aPickStillMarkedDroppedIsClearedAgainAndNotAdopted() async throws {
        var rig = await Rig(.grok)
        rig.droppedPicks = [Self.label()]

        let evidence = try await rig.binder.check(try Self.record(.grok, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .unavailable(.cannotTellSession(.grok)))
        #expect(await rig.log.cleared == ["heeler.chat"])
    }

    @Test func aSessionLabelFromThisProcessDropsThePickAndBinds() async throws {
        let rig = await Rig(.opencode)
        let session = #"{"session":"ses_e6a000000002Abcdefghijklmn","pid":40,"start":"145585"}"#

        let evidence = try await rig.binder.check(
            try Self.record(
                .opencode, labels: ["heeler.chat": Self.label(session: Self.openCodeID), "heeler.session": session]))

        #expect(evidence == .bound(sessionID: "ses_e6a000000002Abcdefghijklmn", transcriptRoot: nil, directory: nil))
        #expect(await rig.log.cleared == ["heeler.chat"])
    }

    /// Grok Build reads no session label as evidence, and the signal still counts.
    @Test func aSessionLabelDropsThePickOfAProgramThatDoesNotBindFromIt() async throws {
        let rig = await Rig(.grok)
        let session = #"{"session":"\#(Self.other)","pid":40,"start":"145585"}"#

        let evidence = try await rig.binder.check(
            try Self.record(.grok, labels: ["heeler.chat": Self.label(), "heeler.session": session]))

        #expect(evidence == .unavailable(.cannotTellSession(.grok)))
        #expect(await rig.log.cleared == ["heeler.chat"])
    }

    /// A label for an earlier process says nothing about this one.
    @Test func aSessionLabelFromAnotherProcessKeepsThePick() async throws {
        let rig = await Rig(.opencode)
        let session = #"{"session":"ses_e6a000000002Abcdefghijklmn","pid":9,"start":"1"}"#

        let evidence = try await rig.binder.check(
            try Self.record(
                .opencode, labels: ["heeler.chat": Self.label(session: Self.openCodeID), "heeler.session": session]))

        #expect(evidence == .picked(sessionID: Self.openCodeID, transcriptRoot: nil))
        #expect(await rig.log.cleared == ["heeler.session"])
    }

    @Test func exactEvidenceTakesOverFromAPick() async throws {
        let rig = await Rig(.grok)
        await rig.files.write(
            #"[{"session_id":"\#(Self.other)","pid":40,"pid_start":145585,"cwd":"/work/app"}]"#,
            at: "\(Self.home)/.grok/active_sessions.json")

        let evidence = try await rig.binder.check(try Self.record(.grok, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .bound(sessionID: Self.other, transcriptRoot: "\(Self.home)/.grok", directory: "/work/app"))
        #expect(await rig.log.cleared == ["heeler.chat"])
    }

    /// Codex on its shared daemon gets no binding of its own, pick included.
    @Test func aPickDoesNotBindACodexOnTheSharedDaemon() async throws {
        let rig = await Rig(.codex)
        await rig.table.add(
            ScriptedProcessTable.Process(
                pid: 41, parent: Self.pid, name: "codex", start: "2",
                environment: ["HC_SCOPE": "scope", "HOME": Self.home], argv: ["app-server", "--managed-daemon"]))

        let evidence = try await rig.binder.check(try Self.record(.codex, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .unavailable(.codexSharedDaemon))
        #expect(await rig.log.cleared == ["heeler.chat"])
    }

    @Test(arguments: ["not json", #"{"session":"\#(uuid)","pid":40}"#])
    func aLabelThatIsNoPickIsCleared(_ value: String) async throws {
        let rig = await Rig(.grok)

        let evidence = try await rig.binder.check(try Self.record(.grok, labels: ["heeler.chat": value]))

        #expect(evidence == .unavailable(.cannotTellSession(.grok)))
        #expect(await rig.log.cleared == ["heeler.chat"])
    }

    @Test(arguments: [ChatProgram.grok, .opencode, .claude, .pi])
    func aLabelWhoseSessionIsNoIdForThisProgramIsCleared(_ program: ChatProgram) async throws {
        let rig = await Rig(program)

        let evidence = try await rig.binder.check(
            try Self.record(program, labels: ["heeler.chat": Self.label(session: "../../etc/passwd")]))

        #expect(evidence == .unavailable(.cannotTellSession(program)))
        #expect(await rig.log.cleared == ["heeler.chat"])
    }

    // MARK: A check that cannot say

    /// Nothing here says the pick is wrong, so its label stays and a Chat following it
    /// keeps the conversation.
    @Test func aPickWithNoScopeToFollowIsUnconfirmedAndKept() async throws {
        let rig = await Rig(.grok)
        await rig.table.remove(Self.pid)

        let evidence = try await rig.binder.check(try Self.record(.grok, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .pickUnconfirmed(.cannotTellSession(.grok)))
        #expect(await rig.log.cleared.isEmpty)
    }

    @Test func noPickWithNoScopeToFollowIsPlainCannotTell() async throws {
        let rig = await Rig(.grok)
        await rig.table.remove(Self.pid)

        let evidence = try await rig.binder.check(try Self.record(.grok, labels: [:]))

        #expect(evidence == .unavailable(.cannotTellSession(.grok)))
    }

    /// A value a guard dropped does not stand, whatever the check can see.
    @Test func aDroppedPickWithNoScopeToFollowIsPlainCannotTell() async throws {
        var rig = await Rig(.grok)
        rig.droppedPicks = [Self.label()]
        await rig.table.remove(Self.pid)

        let evidence = try await rig.binder.check(try Self.record(.grok, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .unavailable(.cannotTellSession(.grok)))
    }

    @Test func aPickWhoseAgentCannotBeToldIsUnconfirmedAndKept() async throws {
        let table = ScriptedProcessTable()
        let scope = ["HC_SCOPE": "scope", "HOME": Self.home]
        await table.add(ScriptedProcessTable.Process(pid: Self.pid, name: "bash", start: Self.start, environment: scope))
        for pid in [41, 42] {
            await table.add(
                ScriptedProcessTable.Process(pid: pid, parent: Self.pid, name: "grok", start: "2", environment: scope))
        }
        let log = LabelLog()
        let binder = HerdrCoreSessionBinder(
            program: .grok, processes: { try await table.read($0) },
            files: VirtualHostFiles(home: Self.home).hostFiles(), clearLabels: { await log.clear($0.keys.sorted()) })

        let evidence = try await binder.check(try Self.record(.grok, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .pickUnconfirmed(.cannotTellSession(.grok)))
        #expect(await log.cleared.isEmpty)
    }

    @Test func aPickWhoseProcessCannotSayWhereItsTranscriptsAreIsUnconfirmedAndKept() async throws {
        let table = ScriptedProcessTable()
        await table.add(
            ScriptedProcessTable.Process(pid: Self.pid, name: "grok", start: Self.start, environment: ["HC_SCOPE": "scope"]))
        let log = LabelLog()
        let binder = HerdrCoreSessionBinder(
            program: .grok, processes: { try await table.read($0) },
            files: VirtualHostFiles(home: Self.home).hostFiles(), clearLabels: { await log.clear($0.keys.sorted()) })

        let evidence = try await binder.check(try Self.record(.grok, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .pickUnconfirmed(.cannotTellSession(.grok)))
        #expect(await log.cleared.isEmpty)
    }

    /// The exec's answer when the foreground has more descendants than the walk
    /// lists: `W <root> -` and no `T` lines, so the requested processes alone and
    /// none of their names.
    private static func readPastTheWalkCap(
        _ request: HostProcessReader.Request, start: String = start
    ) throws -> [String: HostProcessReader.Facts] {
        func hex(_ text: String) -> String { text.utf8.map { String(format: "%02x", $0) }.joined() }
        let nonce = "0123456789abcdef01234567"
        let values = ["HC_SCOPE": "scope", "HOME": home]
        var lines = ["__HEELER_PROC_BEGIN_\(nonce)"]
        for pid in request.pids {
            lines += ["S \(pid) \(start)", "E \(pid) ok", "O \(pid) ok", "B \(pid) ok"]
            lines += request.valuesOf.compactMap { name in values[name].map { "V \(pid) \(name) \(hex($0))" } }
        }
        lines += ["W \(request.descendantsOf ?? "") -", "__HEELER_PROC_END_\(nonce)", ""]
        return try HostProcessReader.parse(
            stdout: Data(lines.joined(separator: "\n").utf8), nonce: nonce, request: request)
    }

    /// An Agent behind a launcher is out of a walk past its cap's sight, not gone.
    @Test(arguments: programs)
    func aPickBehindALauncherStandsWhenTheWalkIsPastItsCap(_ program: ChatProgram) async throws {
        let rig = await Rig(program)
        var binder = rig.binder
        binder.processes = { try Self.readPastTheWalkCap($0) }
        let label = Self.label(session: Self.conversation(program), pid: 41, start: "2")

        let evidence = try await binder.check(try Self.record(program, labels: ["heeler.chat": label]))

        #expect(evidence == .pickUnconfirmed(.cannotTellSession(program)))
        #expect(await rig.log.cleared.isEmpty)
    }

    /// The walk says nothing about the processes the exec names itself.
    @Test func aForegroundOfAnotherStartDropsThePickWhenTheWalkIsPastItsCap() async throws {
        let rig = await Rig(.grok)
        var binder = rig.binder
        binder.processes = { try Self.readPastTheWalkCap($0, start: "999") }

        let evidence = try await binder.check(try Self.record(.grok, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .unavailable(.cannotTellSession(.grok)))
        #expect(await rig.log.cleared == ["heeler.chat"])
    }

    @Test func aPickOnTheForegroundBindsWhenTheWalkIsPastItsCap() async throws {
        let rig = await Rig(.grok)
        var binder = rig.binder
        binder.processes = { try Self.readPastTheWalkCap($0) }

        let evidence = try await binder.check(try Self.record(.grok, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .picked(sessionID: Self.uuid, transcriptRoot: "\(Self.home)/.grok"))
        #expect(await rig.log.cleared.isEmpty)
    }

    /// A process whose start cannot be read may have changed or may not.
    @Test func aPickWhoseStartCannotBeReadIsUnconfirmedAndKept() async throws {
        let rig = await Rig(.grok)
        var binder = rig.binder
        let table = rig.table
        binder.processes = { request in
            var facts = try await table.read(request)
            facts[String(Self.pid)]?.start = .unavailable
            return facts
        }

        let evidence = try await binder.check(try Self.record(.grok, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .pickUnconfirmed(.cannotTellSession(.grok)))
        #expect(await rig.log.cleared.isEmpty)
    }

    /// The label is read after the exec, as session labels are.
    @Test func aPickWrittenDuringTheExecBinds() async throws {
        let rig = await Rig(.grok)
        var binder = rig.binder
        let label = Self.label()
        binder.currentLabels = { ["heeler.chat": label] }

        let evidence = try await binder.check(try Self.record(.grok, labels: [:]))

        #expect(evidence == .picked(sessionID: Self.uuid, transcriptRoot: "\(Self.home)/.grok"))
    }

    @Test func aCheckWithAPickCostsOneExec() async throws {
        let rig = await Rig(.opencode)

        _ = try await rig.binder.check(
            try Self.record(.opencode, labels: ["heeler.chat": Self.label(session: Self.openCodeID)]))

        #expect(await rig.table.requests.count == 1)
    }

    // MARK: Candidates of each program

    private static func list(_ rig: Rig, record: HerdrCoreTerminalRecord? = nil) async throws -> ChatSessionCandidates {
        var binder = rig.binder
        binder.now = { Date(timeIntervalSince1970: 1_791_288_000) }
        let answer = try await binder.candidates(of: try record ?? Self.record(rig.program, labels: [:]))
        guard case .listed(let list) = answer else {
            Issue.record("expected a list, read \(answer)")
            throw CancellationError()
        }
        return list
    }

    private static func holding(_ rig: Rig, _ files: [String]) async {
        await rig.table.add(
            ScriptedProcessTable.Process(
                pid: pid, name: rig.program.rawValue, start: start,
                environment: ["HC_SCOPE": "scope", "HOME": home], openFiles: files))
    }

    @Test func claudeCodeListsItsHeldAndRecentTranscripts() async throws {
        let rig = await Rig(.claude)
        let folder = "\(Self.home)/.claude/projects/-work-app"
        await rig.files.write("{}\n", at: "\(folder)/\(Self.other).jsonl")
        await rig.files.write("{}\n", at: "\(folder)/\(Self.uuid).jsonl")
        await rig.files.write("", at: "\(folder)/11111111-1111-4111-8111-111111111111.jsonl")
        await Self.holding(rig, ["\(folder)/\(Self.other).jsonl", "\(folder)/\(Self.other)/subagents/agent-1.jsonl"])

        let list = try await Self.list(rig)

        #expect(list.transcriptRoot == "\(Self.home)/.claude")
        #expect(list.candidates.map(\.sessionID) == [Self.other, Self.uuid])
        #expect(list.candidates.map(\.origins) == [[.heldOpen, .recentTranscript], [.recentTranscript]])
        #expect(list.candidates.allSatisfy { $0.file == nil })
    }

    /// A long directory's folder ends in a hash that differs by how Claude Code was
    /// built, so its folder goes by the key's prefix, as when a Transcript is read.
    @Test func claudeCodeListsTheRecentTranscriptsOfALongDirectoryWhateverItsHash() async throws {
        let rig = await Rig(.claude)
        let directory = "/work/" + String(repeating: "a", count: 250)
        let prefix = try #require(ClaudeProjectKey.longKeyPrefix(forDirectory: directory))
        await rig.files.write("{}\n", at: "\(Self.home)/.claude/projects/\(prefix)bunhash1/\(Self.uuid).jsonl")
        let name = JSONValue.string("claude")
        let record = try JSONDecoder().decode(
            HerdrCoreTerminalRecord.self,
            from: try JSONEncoder().encode(
                JSONValue.object([
                    "address": .string("t1"), "cwd": .string(directory), "state": .string("live"),
                    "argv": .array([name]), "keep": .bool(false), "title": .string(""),
                    "cols": .number(80), "rows": .number(24), "name": .null, "reason": .null,
                    "pid": .number(Double(Self.pid)),
                    "foreground": .object([
                        "pid": .number(Double(Self.pid)), "name": name, "argv": .array([name]), "cwd": .string(directory),
                    ]),
                ])))

        let list = try await Self.list(rig, record: record)

        #expect(list.candidates.map(\.sessionID) == [Self.uuid])
        #expect(list.candidates.first?.origins == [.recentTranscript])
    }

    @Test(arguments: [ChatProgram.pi, .omp])
    func thePiFamilyListsSessionFilesByTheirFile(_ program: ChatProgram) async throws {
        let rig = await Rig(program)
        let root = try #require(Self.root(program))
        let file = "\(root)/--work-app--/2026-11-01T07-19-26-219Z_\(Self.uuid).jsonl"
        await rig.files.write("{}\n", at: file)

        let list = try await Self.list(rig)

        let candidate = try #require(list.candidates.first)
        #expect(list.candidates.count == 1)
        #expect(candidate.sessionID == Self.uuid)
        #expect(candidate.file == file)
        #expect(candidate.conversationID == file)
    }

    /// A confirmed file is what the next check reads, so the label names it.
    @Test func aPiCandidatesLabelBindsItsFile() async throws {
        let rig = await Rig(.pi)
        let file = "\(Self.home)/.pi/agent/sessions/--work-app--/2026-11-01T07-19-26-219Z_\(Self.uuid).jsonl"
        await rig.files.write("{}\n", at: file)
        let list = try await Self.list(rig)
        let candidate = try #require(list.candidates.first)

        let label = HerdrCoreSessionHint.pickLabelValue(
            session: candidate.sessionID, file: candidate.file, pid: list.pid, start: list.start)
        let evidence = try await rig.binder.check(
            try Self.record(.pi, labels: ["heeler.chat": try #require(label)]))

        #expect(evidence == .picked(sessionID: file, transcriptRoot: Self.root(.pi)))
    }

    /// Codex files rollouts by day, and only its head says where one started.
    @Test func codexListsRolloutsThatStartedInTheDirectory() async throws {
        let fixture = try ChatFixture.text("codex/probe1-rollout.jsonl")
        let thread = "01a10f87-e025-7fb1-8974-8dd09937767a"
        #expect(fixture.contains(thread))
        let rig = await Rig(.codex)
        let folder = "\(Self.home)/.codex/sessions/2026/10/06"
        let name = "rollout-2026-10-06T12-45-25-\(thread).jsonl"
        await rig.files.write(fixture, at: "\(folder)/\(name)")
        let directory = try #require(
            fixture.split(separator: "\n").first.flatMap {
                try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8))["payload"]?["cwd"]?.stringValue
            })
        let record = try JSONDecoder().decode(
            HerdrCoreTerminalRecord.self,
            from: try JSONEncoder().encode(
                JSONValue.object([
                    "address": .string("t1"), "cwd": .string(directory), "state": .string("live"),
                    "argv": .array([.string("codex")]), "keep": .bool(false), "title": .string(""),
                    "cols": .number(80), "rows": .number(24), "name": .null, "reason": .null,
                    "pid": .number(Double(Self.pid)),
                    "foreground": .object([
                        "pid": .number(Double(Self.pid)), "name": .string("codex"),
                        "argv": .array([.string("codex"), .string("--no-daemon")]), "cwd": .string(directory),
                    ]),
                ])))

        let elsewhere = try await Self.list(rig)
        let here = try await Self.list(rig, record: record)

        #expect(elsewhere.candidates.isEmpty)
        #expect(here.candidates.map(\.sessionID) == [thread])
        #expect(here.candidates.first?.origins == [.recentTranscript])
    }

    /// agy names its conversations by id and files none by directory, so the list is
    /// what the process holds: a lock, a brain folder, a database. A project file of
    /// agy's own config is no conversation, and nothing is listed from a folder.
    @Test func antigravityListsTheConversationsItHoldsOpen() async throws {
        let rig = await Rig(.agy)
        let root = try #require(Self.root(.agy))
        await Self.holding(rig, [
            "\(root)/brain/\(Self.uuid)", "\(root)/brain/\(Self.uuid)/scratch",
            "\(root)/conversations/\(Self.other).db", "\(root)/conversations/\(Self.other).db-wal",
            "\(Self.home)/.gemini/config/projects/11111111-1111-4111-8111-111111111111.json",
        ])

        let list = try await Self.list(rig)

        #expect(list.transcriptRoot == root)
        #expect(list.candidates.map(\.sessionID) == [Self.other, Self.uuid])
        #expect(list.candidates.allSatisfy { $0.origins == [.heldOpen] && $0.file == nil })
        #expect(await rig.files.listings.isEmpty)
        #expect(await rig.files.reads.isEmpty)
    }

    /// Exact evidence takes over from a pick the moment agy holds a lock.
    @Test func anAntigravityLockTakesOverFromAPick() async throws {
        let rig = await Rig(.agy)
        let root = try #require(Self.root(.agy))
        await Self.holding(rig, ["\(root)/presence/\(Self.other).lock"])

        let evidence = try await rig.binder.check(try Self.record(.agy, labels: ["heeler.chat": Self.label()]))

        #expect(evidence == .bound(sessionID: Self.other, transcriptRoot: root, directory: nil))
        #expect(await rig.log.cleared == ["heeler.chat"])
    }

    /// An agy typed in a Terminal: the Terminal's shell, with the agy the core reports
    /// as its foreground under it. `foreground` moves the foreground to another pid.
    private static func agyTypedRecord(argv: [String], foreground: Int = pid) throws -> HerdrCoreTerminalRecord {
        var record = try Self.record(.agy, labels: [:])
        record.pid = 39
        record.foreground = HerdrCoreForeground(pid: foreground, name: "agy", argv: argv, cwd: "/work/app")
        return record
    }

    private static func agyTyped(_ rig: Rig, holding files: [String] = []) async {
        await rig.table.add(
            ScriptedProcessTable.Process(
                pid: 39, name: "bash", start: "145500", environment: ["HC_SCOPE": "scope", "HOME": home]))
        await rig.table.add(
            ScriptedProcessTable.Process(
                pid: pid, parent: 39, name: "agy", start: start, environment: ["HC_SCOPE": "scope", "HOME": home],
                openFiles: files))
    }

    /// Linux, 2026-11-09 (agy 1.5.3, herdr-core 0.1.18) and 2026-12-03 (agy 1.5.23): a
    /// second agy on a conversation another agy had open held none of its files once
    /// about 30 s after its start had passed, and the core's
    /// record of the Terminal's foreground carried its argv. agy prints the `=` form
    /// on exit, and takes `--resume` and `-r` for `--conversation`, each with one dash
    /// or two. Choosing it binds as any pick does.
    @Test(arguments: [
        ["agy", "--conversation", uuid],
        ["agy", "--conversation=\(uuid)"],
        ["agy", "--conversation", uuid.uppercased()],
        ["agy", "--conversation", other, "--conversation=\(uuid)"],
        ["agy", "-r", uuid],
        ["agy", "--resume=\(uuid)"],
        ["agy", "-conversation=\(uuid)"],
        ["agy", "--model", "x", "-r=\(uuid)"],
    ])
    func antigravityListsTheConversationItsCommandLineNames(_ argv: [String]) async throws {
        let rig = await Rig(.agy)
        let root = try #require(Self.root(.agy))
        await Self.agyTyped(rig, holding: ["\(Self.home)/.gemini/antigravity-cli/log/cli-20261108_202934.log"])
        let written = try await Self.writeAgyTranscript(rig, Self.uuid)
        let record = try Self.agyTypedRecord(argv: argv)

        #expect(try await rig.binder.check(record) == .unavailable(.cannotTellSession(.agy)))
        let list = try await Self.list(rig, record: record)

        #expect(list.transcriptRoot == root)
        #expect(list.pid == Self.pid)
        #expect(list.candidates.map(\.sessionID) == [Self.uuid])
        #expect(list.candidates.map(\.origins) == [[.commandLine]])
        #expect(list.candidates.map(\.modified) == [written])
        #expect(list.candidates.allSatisfy { $0.file == nil })
        #expect(await rig.files.listings.isEmpty)
        #expect(await rig.files.reads.isEmpty)
        #expect(await rig.log.cleared.isEmpty)

        let label = try #require(
            HerdrCoreSessionHint.pickLabelValue(session: Self.uuid, file: nil, pid: list.pid, start: list.start))
        var picked = record
        picked.labels = ["heeler.chat": label]
        #expect(try await rig.binder.check(picked) == .picked(sessionID: Self.uuid, transcriptRoot: root))
    }

    /// `agy -c` continues the newest conversation without naming it, and a flag with
    /// no conversation id names none.
    @Test(arguments: [
        ["agy", "-c"],
        ["agy"],
        ["agy", "--conversation"],
        ["agy", "--conversation="],
        ["agy", "--conversation", ""],
        ["agy", "--conversation", "df829e0c"],
        ["agy", "--conversation", "\(uuid)x"],
        ["agy", "--conversation", "not-a-conversation"],
        ["agy", "--conversation", "-c"],
        ["agy", "--conversations", uuid],
        ["agy", "--conversation-id=\(uuid)"],
        ["agy", uuid],
        [uuid],
        ["--conversation", uuid],
    ])
    func antigravityListsNothingFromACommandLineThatNamesNoConversation(_ argv: [String]) async throws {
        let rig = await Rig(.agy)
        await Self.agyTyped(rig)

        let list = try await Self.list(rig, record: try Self.agyTypedRecord(argv: argv))
        let named = try await Self.list(rig, record: try Self.agyTypedRecord(argv: ["agy", "--conversation", Self.uuid]))

        #expect(list.candidates.isEmpty)
        #expect(named.candidates.map(\.sessionID) == [Self.uuid])
    }

    /// A launcher, wrapper or shell in the foreground with the agy under it: the argv
    /// the core reports is that process's, so it names nothing for the Agent.
    @Test func antigravityListsNothingFromAnotherProcesssCommandLine() async throws {
        let rig = await Rig(.agy)
        await rig.table.add(
            ScriptedProcessTable.Process(
                pid: 39, name: "agy-launcher", start: "145500", environment: ["HC_SCOPE": "scope", "HOME": Self.home]))
        await rig.table.add(
            ScriptedProcessTable.Process(
                pid: Self.pid, parent: 39, name: "agy", start: Self.start,
                environment: ["HC_SCOPE": "scope", "HOME": Self.home]))
        let argv = ["agy", "--conversation", Self.uuid]

        let wrapped = try await Self.list(rig, record: try Self.agyTypedRecord(argv: argv, foreground: 39))
        let direct = try await Self.list(rig, record: try Self.agyTypedRecord(argv: argv))

        #expect(wrapped.pid == Self.pid)
        #expect(wrapped.candidates.isEmpty)
        #expect(direct.candidates.map(\.sessionID) == [Self.uuid])
    }

    /// What the process holds open comes first, then what its command line names,
    /// then what a Program Status record names: a status can be another Terminal's.
    @Test func antigravityRanksItsCommandLineBetweenHeldOpenAndProgramStatus() async throws {
        let rig = await Rig(.agy)
        let root = try #require(Self.root(.agy))
        let named = "11111111-1111-4111-8111-111111111111"
        await Self.agyTyped(rig, holding: ["\(root)/brain/\(Self.uuid)"])
        var record = try Self.agyTypedRecord(argv: ["agy", "--conversation", named])
        record.records[Self.other] = HerdrCoreTerminalStatus(
            state: "idle", kind: nil, progress: nil, app: "antigravity", title: "", message: "")

        let list = try await Self.list(rig, record: record)

        #expect(list.candidates.map(\.sessionID) == [Self.uuid, named, Self.other])
        #expect(list.candidates.map(\.origins) == [[.heldOpen], [.commandLine], [.programStatus]])
    }

    /// `<root>/brain/<id>/.system_generated/logs/transcript_full.jsonl`, written now,
    /// and the modification time the Host reports for it.
    private static func writeAgyTranscript(_ rig: Rig, _ session: String) async throws -> Date {
        let root = try #require(Self.root(.agy))
        let path = AgyTranscriptLocator.transcriptPath(inFolder: AgyTranscriptLocator.folder(in: root, id: session))
        await rig.files.write("{}\n", at: path)
        let time = try #require(try await rig.files.fileStatus(atPath: path)?.modificationTime)
        await rig.files.clearRecords()
        return Date(timeIntervalSince1970: TimeInterval(time))
    }

    /// agy files conversations by id, so no listing dates a row. Each takes its
    /// transcript's time from one stat and no read, which orders the conversations
    /// held open newest first. A conversation with no transcript yet, or whose stat
    /// fails, is still listed, with no date.
    @Test func antigravityDatesEachConversationByItsTranscript() async throws {
        let rig = await Rig(.agy)
        let root = try #require(Self.root(.agy))
        let named = "11111111-1111-4111-8111-111111111111"
        await Self.agyTyped(rig, holding: ["\(root)/brain/\(Self.other)", "\(root)/brain/\(Self.uuid)"])
        let older = try await Self.writeAgyTranscript(rig, Self.other)
        let newer = try await Self.writeAgyTranscript(rig, Self.uuid)
        let record = try Self.agyTypedRecord(argv: ["agy", "--conversation", named])
        let transcripts = [Self.other, Self.uuid, named].map {
            AgyTranscriptLocator.transcriptPath(inFolder: AgyTranscriptLocator.folder(in: root, id: $0))
        }

        let list = try await Self.list(rig, record: record)

        #expect(list.candidates.map(\.sessionID) == [Self.uuid, Self.other, named])
        #expect(list.candidates.map(\.origins) == [[.heldOpen], [.heldOpen], [.commandLine]])
        #expect(list.candidates.map(\.modified) == [newer, older, nil])
        #expect(await rig.files.statuses.sorted() == transcripts.sorted())
        #expect(await rig.files.reads.isEmpty)
        #expect(await rig.files.listings.isEmpty)

        await rig.files.failNext(.status, path: transcripts[1], with: TransportError.hostFileTimedOut)
        let failed = try await Self.list(rig, record: record)

        #expect(failed.candidates.map(\.sessionID) == [Self.other, Self.uuid, named])
        #expect(failed.candidates.map(\.modified) == [older, nil, nil])
    }

    // MARK: Antigravity CLI before its first prompt

    /// What a new agy holds at its prompt on Linux and macOS: its log, its crash log,
    /// the data root's own folders and databases, and agy's project files, none of
    /// them a conversation's (`host-evidence/agy`, `at-prompt`).
    private static var agyAtItsPrompt: [String] {
        let root = "\(home)/.gemini/antigravity-cli"
        return [
            "\(root)/log/cli-20261108_202934.log",
            "\(root)/crashes/crash_40_cd22135a-fc13-4b8c-ad3a-42f16b60f602.log",
            root, "\(root)/brain", "\(root)/conversations", "\(root)/presence", "\(root)/history.jsonl",
            "\(root)/conversation_summaries.db", "\(root)/conversation_summaries.db-wal",
            "\(home)/.gemini/config/projects/11111111-1111-4111-8111-111111111111.json",
        ]
    }

    /// agy makes a new conversation only with its first prompt, so a bare `agy` that
    /// is the Terminal's foreground and holds no conversation's file has none yet,
    /// typed in a shell or started as the Terminal's own process (ADR 0034). The one
    /// lock its first prompt takes binds it.
    @Test func aBareAntigravityCLIHoldingNoConversationHasNoneYet() async throws {
        let rig = await Rig(.agy)
        let root = try #require(Self.root(.agy))
        await Self.agyTyped(rig, holding: Self.agyAtItsPrompt)

        #expect(try await rig.binder.check(try Self.agyTypedRecord(argv: ["agy"])) == .unavailable(.noConversationYet(.agy)))
        #expect(
            try await rig.binder.check(try Self.agyTypedRecord(argv: ["/home/dev/.local/bin/agy"]))
                == .unavailable(.noConversationYet(.agy)))

        let launched = await Rig(.agy)
        await Self.holding(launched, Self.agyAtItsPrompt)
        #expect(try await launched.binder.check(try Self.record(.agy, labels: [:])) == .unavailable(.noConversationYet(.agy)))

        await Self.agyTyped(rig, holding: Self.agyAtItsPrompt + ["\(root)/presence/\(Self.uuid).lock"])
        #expect(
            try await rig.binder.check(try Self.agyTypedRecord(argv: ["agy"]))
                == .bound(sessionID: Self.uuid, transcriptRoot: root, directory: nil))
        #expect(await rig.log.cleared.isEmpty)
    }

    /// Arguments that open no conversation do not count: holding no conversation's
    /// file, such an agy has none yet (ADR 0034).
    @Test(arguments: [
        ["agy", "--dangerously-skip-permissions"],
        ["agy", "--model", "x", "--mode", "accept-edits"],
        ["agy", "--conversations", uuid],
        ["agy", "-i", "hello"],
    ])
    func anAntigravityCLIStartedWithArgumentsHoldingNoConversationHasNoneYet(_ argv: [String]) async throws {
        let rig = await Rig(.agy)
        await Self.agyTyped(rig, holding: Self.agyAtItsPrompt)

        #expect(try await rig.binder.check(try Self.agyTypedRecord(argv: argv)) == .unavailable(.noConversationYet(.agy)))
    }

    /// A flag that opens a conversation agy already has may open one another agy
    /// holds, which it never locks and on Linux holds no file of after about 30 s
    /// (agy 1.5.23, `-c` included), as may an argv the core did not report.
    @Test(arguments: [
        ["agy", "-c"],
        ["agy", "--continue"],
        ["agy", "-continue"],
        ["agy", "--dangerously-skip-permissions", "-c"],
        ["agy", "--conversation", uuid],
        ["agy", "--conversation=\(uuid)"],
        ["agy", "-conversation=\(uuid)"],
        ["agy", "-r", uuid],
        ["agy", "--r=\(uuid)"],
        ["agy", "--resume", uuid],
        ["agy", "-resume=\(uuid)"],
        [],
    ])
    func anAntigravityCLIStartedOnAConversationItHasCannotTell(_ argv: [String]) async throws {
        let rig = await Rig(.agy)
        await Self.agyTyped(rig, holding: Self.agyAtItsPrompt)

        #expect(try await rig.binder.check(try Self.agyTypedRecord(argv: argv)) == .unavailable(.cannotTellSession(.agy)))
    }

    /// A wrapper the user runs as `agy`, with the real one under it: the argv the
    /// core reports is the wrapper's, which says nothing of what it passed on.
    @Test func anAntigravityCLIBehindALauncherCannotTell() async throws {
        let rig = await Rig(.agy)
        await rig.table.add(
            ScriptedProcessTable.Process(
                pid: 39, name: "agy-wrapper", start: "145500", environment: ["HC_SCOPE": "scope", "HOME": Self.home]))
        await rig.table.add(
            ScriptedProcessTable.Process(
                pid: Self.pid, parent: 39, name: "agy", start: Self.start,
                environment: ["HC_SCOPE": "scope", "HOME": Self.home], openFiles: Self.agyAtItsPrompt))

        #expect(
            try await rig.binder.check(try Self.agyTypedRecord(argv: ["agy"], foreground: 39))
                == .unavailable(.cannotTellSession(.agy)))
        #expect(try await rig.binder.check(try Self.agyTypedRecord(argv: ["agy"])) == .unavailable(.noConversationYet(.agy)))
    }

    /// A launcher that itself goes by `agy` and starts the real one as its child: the
    /// nearest `agy` is the launcher, which holds nothing, while the child may be on
    /// a conversation it holds, or on Linux on one another agy holds and it locks
    /// none of. Nor can a walk that did not answer say nothing is under it.
    @Test(arguments: [true, false])
    func anAntigravityCLIUnderALauncherOfTheSameNameCannotTell(_ childHoldsLock: Bool) async throws {
        let rig = await Rig(.agy)
        let root = try #require(Self.root(.agy))
        let environment = ["HC_SCOPE": "scope", "HOME": Self.home]
        await rig.table.add(ScriptedProcessTable.Process(pid: 39, name: "bash", start: "145500", environment: environment))
        await rig.table.add(
            ScriptedProcessTable.Process(pid: 41, parent: 39, name: "agy", start: "145520", environment: environment))
        let childFiles = Self.agyAtItsPrompt + (childHoldsLock ? ["\(root)/presence/\(Self.uuid).lock"] : [])
        await rig.table.add(
            ScriptedProcessTable.Process(
                pid: Self.pid, parent: 41, name: "agy", start: Self.start, environment: environment,
                openFiles: childFiles))

        #expect(
            try await rig.binder.check(try Self.agyTypedRecord(argv: ["agy"], foreground: 41))
                == .unavailable(.cannotTellSession(.agy)))
    }

    @Test func aBareAntigravityCLIWhoseDescendantsCannotBeWalkedCannotTell() async throws {
        let table = ScriptedProcessTable()
        let environment = ["HC_SCOPE": "scope", "HOME": Self.home]
        await table.add(ScriptedProcessTable.Process(pid: 39, name: "bash", start: "145500", environment: environment))
        await table.add(
            ScriptedProcessTable.Process(
                pid: Self.pid, parent: 39, name: "agy", start: Self.start, environment: environment,
                openFiles: Self.agyAtItsPrompt))
        let binder = HerdrCoreSessionBinder(
            program: .agy,
            processes: { request in
                var facts = try await table.read(request)
                facts[String(Self.pid)]?.descendants = .unavailable
                return facts
            },
            files: VirtualHostFiles(home: Self.home).hostFiles(), clearLabels: { _ in })

        #expect(try await binder.check(try Self.agyTypedRecord(argv: ["agy"])) == .unavailable(.cannotTellSession(.agy)))
    }

    /// After agy exits the core can keep its label on the Terminal, and with nothing
    /// under the shell the Agent's rule takes the shell itself. It holds no lock and
    /// no conversation, and is still no agy.
    @Test func aShellLeftAfterAntigravityCLIExitsCannotTell() async throws {
        let rig = await Rig(.agy)
        await rig.table.remove(Self.pid)
        await rig.table.add(
            ScriptedProcessTable.Process(
                pid: 39, name: "bash", start: "145500", environment: ["HC_SCOPE": "scope", "HOME": Self.home]))
        var record = try Self.record(.agy, labels: [:])
        record.pid = 39
        record.foreground = HerdrCoreForeground(pid: 39, name: "bash", argv: ["/bin/bash"], cwd: "/work/app")

        #expect(try await rig.binder.check(record) == .unavailable(.cannotTellSession(.agy)))
    }

    /// Any file of a conversation: its folder, anything in it, its database, two
    /// locks, or a lock under a root no read can take.
    @Test(arguments: [
        ["/home/dev/.gemini/antigravity-cli/brain/\(uuid)"],
        ["/home/dev/.gemini/antigravity-cli/brain/\(uuid)/.system_generated/logs/transcript_full.jsonl"],
        ["/home/dev/.gemini/antigravity-cli/conversations/\(uuid).db"],
        ["/home/dev/.gemini/antigravity-cli/conversations/\(uuid.uppercased()).db-wal"],
        ["/home/dev/.gemini/antigravity-cli/presence/\(uuid).lock", "/home/dev/.gemini/antigravity-cli/presence/\(other).lock"],
        ["relative/root/presence/\(uuid).lock"],
    ])
    func aBareAntigravityCLIHoldingAConversationsFileCannotTell(_ files: [String]) async throws {
        let rig = await Rig(.agy)
        await Self.agyTyped(rig, holding: Self.agyAtItsPrompt + files)

        #expect(try await rig.binder.check(try Self.agyTypedRecord(argv: ["agy"])) == .unavailable(.cannotTellSession(.agy)))
    }

    @Test func aBareAntigravityCLIWhoseOpenFilesCannotBeReadCannotTell() async throws {
        let table = ScriptedProcessTable()
        let environment = ["HC_SCOPE": "scope", "HOME": Self.home]
        await table.add(ScriptedProcessTable.Process(pid: 39, name: "bash", start: "145500", environment: environment))
        await table.add(
            ScriptedProcessTable.Process(pid: Self.pid, parent: 39, name: "agy", start: Self.start, environment: environment))
        let binder = HerdrCoreSessionBinder(
            program: .agy,
            processes: { request in
                var facts = try await table.read(request)
                facts[String(Self.pid)]?.openFiles = .unavailable
                return facts
            },
            files: VirtualHostFiles(home: Self.home).hostFiles(), clearLabels: { _ in })

        #expect(try await binder.check(try Self.agyTypedRecord(argv: ["agy"])) == .unavailable(.cannotTellSession(.agy)))
    }

    /// A pick for this very process stands over a reading of none yet: the user saw
    /// it in a conversation, which a second agy on Linux stops holding any file of.
    @Test func aPickStandsOverABareAntigravityCLIWithNoConversationYet() async throws {
        let rig = await Rig(.agy)
        let root = try #require(Self.root(.agy))
        await Self.agyTyped(rig, holding: Self.agyAtItsPrompt)
        var record = try Self.agyTypedRecord(argv: ["agy"])
        record.labels = ["heeler.chat": Self.label()]

        #expect(try await rig.binder.check(record) == .picked(sessionID: Self.uuid, transcriptRoot: root))
        #expect(await rig.log.cleared.isEmpty)
    }

    /// A pick that stands but cannot be confirmed says a conversation was seen, so
    /// Chat says it cannot tell rather than that there is none yet.
    @Test func anUnconfirmedPickOnABareAntigravityCLISaysItCannotTell() async throws {
        let rig = await Rig(.agy)
        await rig.table.add(
            ScriptedProcessTable.Process(pid: 39, name: "bash", start: "145500", environment: ["HC_SCOPE": "scope"]))
        await rig.table.add(
            ScriptedProcessTable.Process(
                pid: Self.pid, parent: 39, name: "agy", start: Self.start, environment: ["HC_SCOPE": "scope"]))
        var record = try Self.agyTypedRecord(argv: ["agy"])
        #expect(try await rig.binder.check(record) == .unavailable(.noConversationYet(.agy)))
        record.labels = ["heeler.chat": Self.label()]

        #expect(try await rig.binder.check(record) == .pickUnconfirmed(.cannotTellSession(.agy)))
        #expect(await rig.log.cleared.isEmpty)
    }

    /// The Agent's process is what a confirmation binds to, so no process, no list.
    @Test func noResolvedProcessListsNothing() async throws {
        let rig = await Rig(.grok)
        await rig.table.remove(Self.pid)

        let answer = try await rig.binder.candidates(of: try Self.record(.grok, labels: [:]))

        #expect(answer == .noProcess)
    }

    /// Past the walk's cap a launcher looks like the Agent, so a confirmation would
    /// store the launcher's pid and start, and a Codex daemon under it is out of sight.
    @Test(arguments: programs)
    func aWalkPastItsCapListsNothing(_ program: ChatProgram) async throws {
        let rig = await Rig(program)
        var binder = rig.binder
        binder.processes = { try Self.readPastTheWalkCap($0) }

        let answer = try await binder.candidates(of: try Self.record(program, labels: [:]))

        #expect(answer == .noProcess)
        #expect(await rig.files.listings.isEmpty)
    }
}
