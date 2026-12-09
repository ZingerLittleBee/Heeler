import Foundation
import HeelerCore

package struct SideNote: Sendable, Hashable {
    package struct Choice: Sendable, Hashable {
        package let key: Character
        package let label: String
    }

    package let title: String?
    package let text: String
    package let choices: [Choice]

    package func choice(typed text: String) -> Choice? {
        guard text.count == 1 else { return nil }
        return choices.first { String($0.key) == text }
    }

    package static func isDrawn(by program: ChatProgram) -> Bool {
        program == .claude || program == .agy
    }

    package static func read(_ screen: ANSIScreen, program: ChatProgram) -> SideNote? {
        switch program {
        case .claude: ClaudeSideNote.read(screen)
        case .agy: AgyScreen(screen).feedbackSurvey
        default: nil
        }
    }
}
