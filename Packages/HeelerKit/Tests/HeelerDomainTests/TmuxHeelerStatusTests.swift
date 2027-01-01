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

/// How a tmux Pane's `@heeler-status` reads, and the Agent Status and Done it
/// gives on one device (ADR 0046), from the shared vector the hook script's
/// and the Helper's tests read too.
@Suite struct TmuxHeelerStatusTests {
    struct VectorFile: Decodable {
        let doneReporters: [String]
        let values: [Value]
        let writes: [Write]
        let times: [Time]
        let reads: [Read]
    }

    struct Value: Decodable {
        let name: String
        let value: String
        let state: String?
        let app: String?
        let kind: String?
        let msg: String?
        let turn: Int
        let blocked: Int
        let at: Int?
    }

    struct Report: Decodable {
        let state: String
        let app: String?
        let kind: String?
        let msg: String?
    }

    struct Write: Decodable {
        struct Step: Decodable {
            let report: Report
            let value: String
        }

        let name: String
        let start: String?
        let steps: [Step]
    }

    struct Time: Decodable {
        struct Step: Decodable {
            let report: Report
            let appValue: String
        }

        let name: String
        let start: String?
        let steps: [Step]
    }

    struct Read: Decodable {
        let name: String
        let kind: String
        let steps: [Step]
    }

    struct Mark: Decodable, Equatable {
        let turn: Int
        let word: String?
    }

    struct Step: Decodable {
        let event: String
        let value: String?
        let kind: String?
        let status: String?
        let done: Bool?
        let mark: Mark?
    }

    private final class BundleToken {}

    private static func vectors() throws -> VectorFile {
        let url = try #require(
            HeelerCoreTestResources.testVectorURL(named: "tmux-heeler-status-v1"))
        return try JSONDecoder().decode(VectorFile.self, from: Data(contentsOf: url))
    }

    @Test func everyValueReadsAsTheVectorSays() throws {
        let file = try Self.vectors()
        #expect(!file.values.isEmpty)
        for vector in file.values {
            let status = TmuxProgramStatus(option: vector.value)
            #expect(status.state == vector.state, "\(vector.name)")
            #expect(status.app == vector.app, "\(vector.name)")
            #expect(status.kind == vector.kind, "\(vector.name)")
            #expect(status.message == vector.msg, "\(vector.name)")
            #expect(status.turn == vector.turn, "\(vector.name)")
            #expect(status.blocked == vector.blocked, "\(vector.name)")
            #expect(status.changedAtMilliseconds == vector.at, "\(vector.name)")
        }
    }

    /// Each report continues the value the step before it left, as the vector's
    /// writers do (the app's own Stop and declines among them).
    @Test func everyWriteContinuesTheCountsTheVectorSays() throws {
        let file = try Self.vectors()
        #expect(!file.writes.isEmpty)
        for vector in file.writes {
            var previous = vector.start
            for step in vector.steps {
                let next = TmuxProgramStatus.continued(
                    previous,
                    by: TmuxStatusReport(
                        state: step.report.state, app: step.report.app,
                        kind: step.report.kind, message: step.report.msg))
                #expect(next == step.value, "\(vector.name): \(step.value)")
                previous = next
            }
        }
    }

    @Test func theAppsWritesNeverPutItsOwnClockInTheTime() throws {
        let file = try Self.vectors()
        #expect(!file.times.isEmpty)
        for vector in file.times {
            var previous = vector.start
            for step in vector.steps {
                let next = TmuxProgramStatus.continued(
                    previous,
                    by: TmuxStatusReport(
                        state: step.report.state, app: step.report.app,
                        kind: step.report.kind, message: step.report.msg))
                #expect(next == step.appValue, "\(vector.name): \(step.appValue)")
                previous = next
            }
        }
    }

    @Test func theDoneReportersAreTheAgentRulesKnownReporters() throws {
        let file = try Self.vectors()
        #expect(file.doneReporters.allSatisfy { HerdrCoreAgentRule.reportedApps[$0] != nil })
        let kinds = Set(file.doneReporters.compactMap { HerdrCoreAgentRule.reportedApps[$0] })
        #expect(kinds == HerdrCoreTurnState.doneReporterKinds)
    }

    /// Runs each step the way the Console's projection does.
    @Test func everyLookReadsTheAgentStatusAndDoneTheVectorSays() throws {
        let file = try Self.vectors()
        #expect(!file.reads.isEmpty)
        for vector in file.reads {
            var state = TmuxTurnState()
            var kind: String? = vector.kind
            var isShown = false
            for (index, step) in vector.steps.enumerated() {
                let label = "\(vector.name), step \(index + 1)"
                switch step.event {
                case "sample":
                    let status = TmuxProgramStatus(option: step.value ?? "")
                    if let kind {
                        state.noteSample(status, kind: kind, isShown: isShown)
                    } else {
                        state.noteNoAgent(status)
                    }
                case "open":
                    isShown = true
                    state.markSeen()
                case "close":
                    isShown = false
                case "agent":
                    kind = step.kind
                    continue
                default:
                    Issue.record("Unknown event \(step.event) in \(label)")
                    continue
                }
                #expect((kind == nil ? nil : state.agentStatus.rawValue) == step.status, "\(label)")
                #expect(state.isDone == step.done, "\(label)")
                if let mark = step.mark {
                    #expect(state.seen.map { Mark(turn: $0.turn, word: $0.word) } == mark, "\(label)")
                }
            }
        }
    }
}
