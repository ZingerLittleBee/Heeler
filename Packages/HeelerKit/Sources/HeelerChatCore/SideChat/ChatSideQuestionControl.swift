import Foundation
import os
import HeelerCore

package enum ChatSideQuestionControl {
    package enum Outcome: Equatable, Sendable {
        case sent
        case notShowing
        case failed(String)
    }

    package static let busyReason = String(localized: "Available once the current side question finishes.")
    package static let stopRefusal = String(
        localized: "A side question is showing in the Agent's terminal, so Stop pressed nothing. Stop it in Side Chat, or close it in the terminal first."
    )

    package static func preflight(program: ChatProgram, io: BlockedScreenIO) async -> ComposerRefusal? {
        guard let screen = try? await io.readScreen() else { return nil }
        guard ChatSideQuestionCard.read(screen, program: program)?.phase == .answering else { return nil }
        return .inputNotReady(busyReason)
    }

    package static func stop(question: String, program: ChatProgram, io: BlockedScreenIO) async -> Outcome {
        await press(program: program, io: io) { card in
            card.phase == .answering && card.shows(question)
        }
    }

    package static func dismiss(question: String, program: ChatProgram, io: BlockedScreenIO) async -> Outcome {
        await press(program: program, io: io) { card in
            card.phase == .answered && card.shows(question)
        }
    }

    private static func press(
        program: ChatProgram, io: BlockedScreenIO, when matches: @escaping @Sendable (ChatSideQuestionCard) -> Bool
    ) async -> Outcome {
        let lastCheck = OSAllocatedUnfairLock(initialState: true)
        let check: @Sendable (ANSIScreen) async -> Bool = { screen in
            let shows = ChatSideQuestionCard.read(screen, program: program).map(matches) ?? false
            lastCheck.withLock { $0 = shows }
            return shows
        }
        do {
            let screen = try await io.readScreen()
            guard await check(screen) else { return .notShowing }
            try await io.type(.keys(["esc"]), whileShowing: check)
            return .sent
        } catch {
            if let error = error as? TransportError {
                return .failed(error.presentation.explanation)
            }
            if !lastCheck.withLock({ $0 }) { return .notShowing }
            return .failed(String(localized: "Heeler couldn't reach the Agent's terminal."))
        }
    }
}
