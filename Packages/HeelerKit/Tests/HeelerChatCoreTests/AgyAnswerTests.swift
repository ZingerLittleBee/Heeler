import Foundation
import Testing

@testable import HeelerChatCore

struct AgyAnswerTests {
    @Test func picksAreSentAndTypedAnswersAreLeftToTheKeys() {
        let request = AgyAnswer.request(questions: ["Colors?", "Size?"], answers: [.options([1, 0]), .option(1)])
        #expect(request == .questions([.init(text: "Colors?", selected: [0, 1]), .init(text: "Size?", selected: [1])]))
        #expect(AgyAnswer.request(questions: ["Size?"], answers: [.text("Medium")]) == nil)
        #expect(AgyAnswer.request(questions: ["Colors?"], answers: [.options([0], text: "Teal")]) == nil)
        #expect(AgyAnswer.request(questions: ["Size?"], answers: [.skipped]) == nil)
    }

    @Test func onlyAConfirmedSendCountsAsDelivered() {
        #expect(AgyAnswer.outcome(stdout: "HEELER_AGY_DELIVERED\n") == .delivered)
        #expect(AgyAnswer.outcome(stdout: "HEELER_AGY_ABSENT\n") == .absent)
        #expect(AgyAnswer.outcome(stdout: "HEELER_AGY_UNKNOWN\n") == .unknown)
        #expect(AgyAnswer.outcome(stdout: "") == .unknown)
    }
}
