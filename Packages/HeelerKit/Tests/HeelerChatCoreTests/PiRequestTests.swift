import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@Suite("Pi requests read from the extension's markers")
struct PiRequestTests {
    private static let live = Int(ProcessInfo.processInfo.processIdentifier)
    private static let dead = 2_000_000_000

    private static func marker(
        pid: Int, call: String = "call-1", questions: String? = nil, extra: String = ""
    ) -> String {
        let questions = questions ?? #"[{"header":"Pick","question":"Which?","multiSelect":false,"options":[{"label":"A","description":"first","hasPreview":false},{"label":"B","description":"","hasPreview":false}]}]"#
        return #"{"v":1,"pid":\#(pid),"toolCallId":"\#(call)","kind":"question",\#(extra)"questions":\#(questions)}"#
    }

    private static func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pi-requests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func write(_ text: String, _ name: String, in folder: URL) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    private static func age(_ name: String, seconds: TimeInterval, in folder: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -seconds)],
            ofItemAtPath: folder.appendingPathComponent(name).path)
    }

    private static func run(_ script: Data, folder: URL) throws -> String {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.environment = ["PATH": "/usr/bin:/bin", "HEELER_PI_ANSWERS_DIR": folder.path]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: script)
        try input.fileHandleForWriting.close()
        let text = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: text, as: UTF8.self)
    }

    private static func open(_ marker: String, name: String = "call-1") -> AgentRequest.Open {
        AgentRequest.Open(name: name, input: Data(marker.utf8))
    }

    @Test func theListNamesOnlyMarkersWhoseProcessIsAlive() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.write(Self.marker(pid: Self.live), "live.open", in: folder)
        try Self.write(Self.marker(pid: Self.dead), "dead.open", in: folder)
        try Self.write(#"{"v":1,"toolCallId":"x","kind":"question"}"#, "nopid.open", in: folder)
        try Self.write(Self.marker(pid: Self.live), "half.open.tmp", in: folder)
        try Self.write(
            Self.marker(pid: Self.dead, questions: #"[{"question":"\"pid\":\#(Self.live),","options":[]}]"#),
            "quoted.open", in: folder)
        try Self.write(#"{"toolCallId":"old","pid":\#(Self.live)}"#, "old.open", in: folder)

        let output = try Self.run(PiRequest.listOpenScript, folder: folder)

        #expect(Set(output.split(separator: "\n").map(String.init)) == ["HEELER_PI_OPEN live \(Self.live)", "HEELER_PI_OPEN old \(Self.live)"])
        #expect(PiRequest.openProcessIDs(stdout: output) == [Self.live])
        #expect(!PiRequest.isOff(stdout: output))
    }

    @Test func aMissingFolderMeansNoExtensionAndAnEmptyOneMeansNoRequest() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let missing = folder.appendingPathComponent("absent")

        let off = try Self.run(PiRequest.listOpenScript, folder: missing)
        #expect(PiRequest.isOff(stdout: off))
        #expect(PiRequest.openProcessIDs(stdout: off).isEmpty)
        #expect(try Self.run(PiRequest.listOpenScript, folder: folder).isEmpty)
        #expect(try Self.run(PiRequest.listScript(processIDs: [Self.live]), folder: folder).isEmpty)
        #expect(PiRequest.isOff(stdout: try Self.run(PiRequest.listScript(processIDs: [Self.live]), folder: missing)))
    }

    @Test func thePaneListKeepsTheGivenProcessesAndPrintsTheMarker() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let text = Self.marker(pid: Self.live)
        try Self.write(text, "call-1.open", in: folder)
        try Self.write(Self.marker(pid: Self.live, call: "call-2"), "call-2.open", in: folder)

        let mine = try Self.run(PiRequest.listScript(processIDs: [Self.live + 1, Self.live]), folder: folder)
        let others = try Self.run(PiRequest.listScript(processIDs: [Self.live + 1]), folder: folder)

        #expect(PiRequest.waiting(stdout: mine).map(\.name).sorted() == ["call-1", "call-2"])
        #expect(PiRequest.waiting(stdout: mine).first { $0.name == "call-1" }?.input == Data(text.utf8))
        #expect(others.isEmpty)
    }

    @Test func garbageInTheListingIsIgnored() {
        let stdout = """
            noise
            HEELER_PI_OPEN
            HEELER_PI_OPEN a b
            HEELER_PI_OPEN bad/stem 12
            HEELER_PI_OPEN good 12
            {"v":1}
            HEELER_PI_OPEN last 13
            """
        #expect(PiRequest.openProcessIDs(stdout: stdout) == [12, 13])
        #expect(PiRequest.waiting(stdout: stdout).map(\.name) == ["good"])
    }

    @Test func aQuestionMarkerBuildsTheSameCardTheTranscriptBuilds() throws {
        let built = try #require(PiRequest.card(from: Self.open(Self.marker(pid: Self.live))))
        let request = ChatPendingRequest(
            entryID: ChatEntryID("tool:call-1"), callID: "call-1", kind: .question, toolName: PiQuestionAnswer.toolName,
            summary: "Which?",
            questions: [
                ChatQuestion(
                    header: "Pick", text: "Which?",
                    options: [ChatQuestion.Option(label: "A", detail: "first"), ChatQuestion.Option(label: "B")])
            ])
        let fromTranscript = try #require(PiQuestionAnswer.dialog(for: request))

        #expect(built.name == "call-1")
        #expect(built.dialog.kind == .piQuestion)
        #expect(built.dialog.fingerprint.value == fromTranscript.fingerprint.value)
        #expect(built.request.callID == "call-1")
        #expect(built.request.toolName == PiQuestionAnswer.toolName)
        #expect(built.request.entryID == ChatEntryID("request:call-1"))
        #expect(built.dialog.options.map(\.label) == ["A", "B"])
    }

    @Test func manyQuestionsAndMultiSelectKeepTheirShape() throws {
        let questions = #"[{"header":"One","question":"Pick one","multiSelect":false,"options":[{"label":"A","description":"","hasPreview":false}]},{"header":"Many","question":"Pick some","multiSelect":true,"options":[{"label":"X","description":"x","hasPreview":false},{"label":"Y","description":"","hasPreview":false}]}]"#
        let built = try #require(PiRequest.card(from: Self.open(Self.marker(pid: Self.live, questions: questions))))

        #expect(built.request.questions.map(\.text) == ["Pick one", "Pick some"])
        #expect(built.request.questions.map(\.isMultiSelect) == [false, true])
        #expect(built.request.questions[1].options.map(\.label) == ["X", "Y"])
        #expect(built.dialog.subject.questionHeaders == ["One", "Many"])
    }

    @Test func aMarkerThatCannotBeAnsweredFromHereBuildsNoCard() {
        let preview = #"[{"header":"","question":"Q","multiSelect":false,"options":[{"label":"A","description":"","hasPreview":true}]}]"#
        let noOptions = #"[{"header":"","question":"Q","multiSelect":false,"options":[]}]"#
        let cases: [String] = [
            Self.marker(pid: Self.live, questions: preview),
            Self.marker(pid: Self.live, questions: noOptions),
            Self.marker(pid: Self.live, questions: "[]"),
            #"{"v":1,"pid":1,"toolCallId":"c","kind":"question","tooLarge":true}"#,
            #"{"v":1,"pid":1,"toolCallId":"c","kind":"question"}"#,
            #"{"v":1,"pid":1,"toolCallId":"c","kind":"form","html":"<form></form>"}"#,
            #"{"toolCallId":"c","pid":1}"#,
            #"{"v":2,"pid":1,"toolCallId":"c","kind":"question","questions":[{"question":"Q","options":[{"label":"A"}]}]}"#,
            "not json",
        ]
        for text in cases { #expect(PiRequest.card(from: Self.open(text)) == nil, "\(text)") }
    }

    @Test func aMarkerWhoseProcessIsGoneAnswersAbsentToTheTapScripts() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.write(Self.marker(pid: Self.dead, call: "gone"), "gone.open", in: folder)
        try Self.write(Self.marker(pid: Self.live, call: "here"), "here.open", in: folder)
        try Self.write(#"{"v":1,"toolCallId":"nopid"}"#, "nopid.open", in: folder)
        try Self.write(#"{"toolCallId":"old","pid":\#(Self.dead)}"#, "old.open", in: folder)

        func waiting(_ call: String) throws -> Bool {
            PiQuestionAnswer.isWaiting(stdout: try Self.run(PiQuestionAnswer.waitingScript(callID: call), folder: folder))
        }

        #expect(try waiting("here"))
        #expect(try waiting("nopid"))
        #expect(try !waiting("gone"))
        #expect(try !waiting("old"))
        #expect(try !waiting("missing"))

        let payload = Data(#"{"answers":[]}"#.utf8)
        let delivered = try Self.run(PiQuestionAnswer.deliveryScript(callID: "gone", payload: payload), folder: folder)
        #expect(PiQuestionAnswer.outcome(stdout: delivered) == .absent)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("gone.json").path))
        let old = try Self.run(PiQuestionAnswer.deliveryScript(callID: "old", payload: payload), folder: folder)
        #expect(PiQuestionAnswer.outcome(stdout: old) == .absent)
    }

    @Test func aLiveMarkerTakesTheAnswerAndReportsTheAddOnsVerdict() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.write(Self.marker(pid: Self.live, call: "here"), "here.open", in: folder)
        let result = folder.appendingPathComponent("here.result.json")
        let answer = folder.appendingPathComponent("here.json")
        let add = Task {
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: answer.path) {
                try await Task.sleep(for: .milliseconds(20))
            }
            try Data(#"{"ok":true}"#.utf8).write(to: result)
        }
        defer { add.cancel() }

        let payload = Data(#"{"answers":[{"questionIndex":0,"optionIndexes":[0]}]}"#.utf8)
        let output = try await Task.detached {
            try Self.run(PiQuestionAnswer.deliveryScript(callID: "here", payload: payload), folder: folder)
        }.value

        #expect(PiQuestionAnswer.outcome(stdout: output) == .delivered)
    }

    @Test func aMarkerNobodyRefreshesIsNotListedEvenWhenItsProcessIdIsLive() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.write(Self.marker(pid: Self.live, call: "fresh"), "fresh.open", in: folder)
        try Self.write(Self.marker(pid: Self.live, call: "recent"), "recent.open", in: folder)
        try Self.write(Self.marker(pid: Self.live, call: "stale"), "stale.open", in: folder)
        try Self.write(Self.marker(pid: Self.live, call: "edge"), "edge.open", in: folder)
        try Self.write(Self.marker(pid: Self.live, call: "over"), "over.open", in: folder)
        try Self.age("recent.open", seconds: 30, in: folder)
        try Self.age("stale.open", seconds: 120, in: folder)
        try Self.age("edge.open", seconds: 57, in: folder)
        try Self.age("over.open", seconds: 63, in: folder)

        let open = try Self.run(PiRequest.listOpenScript, folder: folder)
        let pane = try Self.run(PiRequest.listScript(processIDs: [Self.live]), folder: folder)

        #expect(Set(open.split(separator: "\n").map(String.init)) == ["HEELER_PI_OPEN edge \(Self.live)", "HEELER_PI_OPEN fresh \(Self.live)", "HEELER_PI_OPEN recent \(Self.live)"])
        #expect(PiRequest.waiting(stdout: pane).map(\.name).sorted() == ["edge", "fresh", "recent"])
    }

    @Test func aMarkerNobodyRefreshesAnswersAbsentToTheTapScripts() throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.write(Self.marker(pid: Self.live, call: "stale"), "stale.open", in: folder)
        try Self.write(#"{"v":1,"toolCallId":"nopid","kind":"question"}"#, "nopid.open", in: folder)
        try Self.write(Self.marker(pid: Self.live, call: "fresh"), "fresh.open", in: folder)
        try Self.age("stale.open", seconds: 120, in: folder)
        try Self.age("nopid.open", seconds: 120, in: folder)

        func waiting(_ call: String) throws -> Bool {
            PiQuestionAnswer.isWaiting(stdout: try Self.run(PiQuestionAnswer.waitingScript(callID: call), folder: folder))
        }

        #expect(try waiting("fresh"))
        #expect(try !waiting("stale"))
        #expect(try !waiting("nopid"))

        let payload = Data(#"{"answers":[]}"#.utf8)
        for call in ["stale", "nopid"] {
            let output = try Self.run(PiQuestionAnswer.deliveryScript(callID: call, payload: payload), folder: folder)
            #expect(PiQuestionAnswer.outcome(stdout: output) == .absent)
            #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(call).json").path))
        }
    }

    @Test func aLiveQuestionFromTheReleasedExtensionStillTakesAnAnswerAfterAMinute() async throws {
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.write(#"{"toolCallId":"old-live","pid":\#(Self.live)}"#, "old-live.open", in: folder)
        try Self.write(#"{"toolCallId":"old-dead","pid":\#(Self.dead)}"#, "old-dead.open", in: folder)
        try Self.age("old-live.open", seconds: 120, in: folder)
        try Self.age("old-dead.open", seconds: 120, in: folder)

        let liveWaiting = try Self.run(PiQuestionAnswer.waitingScript(callID: "old-live"), folder: folder)
        let deadWaiting = try Self.run(PiQuestionAnswer.waitingScript(callID: "old-dead"), folder: folder)
        #expect(PiQuestionAnswer.isWaiting(stdout: liveWaiting))
        #expect(!PiQuestionAnswer.isWaiting(stdout: deadWaiting))

        let result = folder.appendingPathComponent("old-live.result.json")
        let answer = folder.appendingPathComponent("old-live.json")
        let responder = Task {
            for _ in 0..<100 where !FileManager.default.fileExists(atPath: answer.path) {
                try await Task.sleep(for: .milliseconds(20))
            }
            try Data(#"{"ok":true}"#.utf8).write(to: result)
        }
        defer { responder.cancel() }

        let payload = Data(#"{"answers":[{"questionIndex":0,"optionIndexes":[0]}]}"#.utf8)
        let delivered = try await Task.detached {
            try Self.run(PiQuestionAnswer.deliveryScript(callID: "old-live", payload: payload), folder: folder)
        }.value
        #expect(PiQuestionAnswer.outcome(stdout: delivered) == .delivered)

        let deadDelivered = try Self.run(
            PiQuestionAnswer.deliveryScript(callID: "old-dead", payload: payload), folder: folder)
        #expect(PiQuestionAnswer.outcome(stdout: deadDelivered) == .absent)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("old-dead.json").path))
    }
}
