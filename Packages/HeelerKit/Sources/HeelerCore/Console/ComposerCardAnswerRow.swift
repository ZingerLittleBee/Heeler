import Foundation

package struct ComposerCardAnswerRow: Equatable, Sendable {
    package enum Slot: Equatable, Sendable {
        case voice
        case unavailable(Reason)
    }

    package enum Reason: Equatable, Sendable {
        case attachments
        case commandMode
        case links
        case sendTo
        case notForAnswers
    }

    package struct Item: Equatable, Sendable {
        package let button: ComposerButton
        package let slot: Slot
    }

    package let left: [Item]
    package let right: [Item]

    package init(layout: ComposerButtonLayout, offersVoice: Bool) {
        func items(_ buttons: [ComposerButton]) -> [Item] {
            buttons.compactMap { button in
                Self.slot(for: button, offersVoice: offersVoice).map { Item(button: button, slot: $0) }
            }
        }
        let left = items(layout.left)
        let right = items(layout.right)
        let hasVoice = (left + right).contains { $0.slot == .voice }
        self.left = hasVoice ? left : []
        self.right = hasVoice ? right : []
    }

    package var items: [Item] { left + right }
    package var isEmpty: Bool { items.isEmpty }

    package static func slot(for button: ComposerButton, offersVoice: Bool) -> Slot? {
        switch button {
        case .voice: offersVoice ? .voice : nil
        case .add: .unavailable(.attachments)
        case .commandMode: .unavailable(.commandMode)
        case .links: .unavailable(.links)
        case .sendTo: .unavailable(.sendTo)
        default: .unavailable(.notForAnswers)
        }
    }
}
