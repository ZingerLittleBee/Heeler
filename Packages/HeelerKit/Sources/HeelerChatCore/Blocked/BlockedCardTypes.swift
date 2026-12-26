import Foundation
import HeelerCore

package enum BlockedAnswerKind: Equatable, Sendable {
    case decline
    case answer
    case unknown
}

package struct BlockedScreenIO: Sendable {
    package enum Typing: Sendable {
        case keys([String])
        case paste(String)
    }

    package var droidTarget: (@Sendable () async throws -> DroidDialogTarget?)? = nil
    package var hostName: String? = nil
    package var holdsDialogsWhileUnknown = false
    package var checksTrustWithStaleWorkingReport = false
    package var readScreen: @Sendable () async throws -> ANSIScreen
    package var readHistory: (@Sendable () async throws -> ANSIScreen)? = nil
    package var readOpensAttach = false
    package var sendKeys: @Sendable ([String]) async throws -> Void
    package var paste: @Sendable (String) async throws -> Void
    package var typeWhileShowing: (@Sendable (Typing, @escaping @Sendable (ANSIScreen) async -> Bool) async throws -> Void)? = nil
    package var recordAnswer: (@Sendable (BlockedAnswerKind) async -> Void)? = nil
    package var answerPiQuestion: (@Sendable (_ callID: String, _ payload: Data) async throws -> PiQuestionAnswer.Outcome)? = nil
    package var answerAgy: (@Sendable (AgyAnswer.Request, _ conversation: String?) async throws -> AgyAnswer.Outcome)? = nil
    package var prepareClaudeAnswer: (@Sendable (ClaudeAnswer.Choice, ChatPendingRequest) async throws -> ClaudeAnswer.Delivery?)? = nil
    package var answerCodex: (@Sendable (CodexAnswer.Choice) async throws -> CodexAnswer.Outcome)? = nil

    package var piQuestionWaiting: (@Sendable (_ callID: String) async -> Bool)? = nil

    package init(
        droidTarget: (@Sendable () async throws -> DroidDialogTarget?)? = nil,
        hostName: String? = nil,
        holdsDialogsWhileUnknown: Bool = false,
        checksTrustWithStaleWorkingReport: Bool = false,
        readScreen: @escaping @Sendable () async throws -> ANSIScreen,
        readOpensAttach: Bool = false,
        sendKeys: @escaping @Sendable ([String]) async throws -> Void,
        paste: @escaping @Sendable (String) async throws -> Void,
        typeWhileShowing: (@Sendable (Typing, @escaping @Sendable (ANSIScreen) async -> Bool) async throws -> Void)? = nil,
        recordAnswer: (@Sendable (BlockedAnswerKind) async -> Void)? = nil,
        answerPiQuestion: (@Sendable (String, Data) async throws -> PiQuestionAnswer.Outcome)? = nil
    ) {
        self.droidTarget = droidTarget
        self.hostName = hostName
        self.holdsDialogsWhileUnknown = holdsDialogsWhileUnknown
        self.checksTrustWithStaleWorkingReport = checksTrustWithStaleWorkingReport
        self.readScreen = readScreen
        self.readOpensAttach = readOpensAttach
        self.sendKeys = sendKeys
        self.paste = paste
        self.typeWhileShowing = typeWhileShowing
        self.recordAnswer = recordAnswer
        self.answerPiQuestion = answerPiQuestion
    }

    package func type(_ typing: Typing, whileShowing check: @escaping @Sendable (ANSIScreen) async -> Bool) async throws {
        if let typeWhileShowing {
            try await typeWhileShowing(typing, check)
            return
        }
        switch typing {
        case .keys(let keys): try await sendKeys(keys)
        case .paste(let text): try await paste(text)
        }
    }

    package static let unavailable = BlockedScreenIO(
        readScreen: { throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat")) },
        sendKeys: { _ in throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat")) },
        paste: { _ in throw TransportError.hostFeatureUnavailable(feature: String(localized: "Chat")) })
}

package struct BlockedCardClock: Sendable {
    package var now: @Sendable () -> ContinuousClock.Instant
    package var sleep: @Sendable (Duration) async throws -> Void

    package init(
        now: @escaping @Sendable () -> ContinuousClock.Instant,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.now = now
        self.sleep = sleep
    }

    package static let live = BlockedCardClock(now: { ContinuousClock.now }, sleep: { try await Task.sleep(for: $0) })
}

package struct BlockedCard: Equatable, Sendable {
    package var conversationGeneration: Int? = nil
    package var target: DroidDialogTarget? = nil
    package var patch: String? = nil
    package let dialog: BlockedDialog
    package let request: ChatPendingRequest?
    package var rexRecordEnd: UInt64? = nil
    package var takesData = false

    package init(
        conversationGeneration: Int? = nil,
        target: DroidDialogTarget? = nil,
        patch: String? = nil,
        dialog: BlockedDialog,
        request: ChatPendingRequest?,
        rexRecordEnd: UInt64? = nil
    ) {
        self.conversationGeneration = conversationGeneration
        self.target = target
        self.patch = patch
        self.dialog = dialog
        self.request = request
        self.rexRecordEnd = rexRecordEnd
    }

    package var questionText: String {
        let shown = dialog.subject.question ?? dialog.title
        let key = DialogRowScanner.comparable(shown)
        guard !key.isEmpty,
            let asked = request?.questions.first(where: { DialogRowScanner.comparable($0.text) == key })
        else { return shown }
        return asked.text
    }
}
