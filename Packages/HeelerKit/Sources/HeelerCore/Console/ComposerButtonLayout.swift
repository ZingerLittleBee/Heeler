import Foundation

package enum ComposerButton: String, CaseIterable, Codable, Hashable, Sendable {
    case add
    case commandMode = "command_mode"
    case links
    case sendTo = "send_to"
    case model
    case effort
    case voice

    package var showsWhenFolded: Bool {
        switch self {
        case .add, .voice: true
        case .commandMode, .links, .sendTo, .model, .effort: false
        }
    }

    package var canMoveAcross: Bool {
        self != .voice
    }
}

package enum ComposerButtonSide: Sendable {
    case left, right
}

package struct ComposerButtonLayout: Codable, Equatable, Sendable {
    package var left: [ComposerButton]
    package var right: [ComposerButton]

    package static let standard = Self(left: [.add, .commandMode, .links, .sendTo], right: [.voice])

    package init(left: [ComposerButton], right: [ComposerButton]) {
        self.left = left
        self.right = right
    }

    package var shown: [ComposerButton] { left + right }

    package var hidden: [ComposerButton] {
        let shown = Set(shown)
        return ComposerButton.allCases.filter { !shown.contains($0) }
    }

    package func buttons(on side: ComposerButtonSide) -> [ComposerButton] {
        side == .left ? left : right
    }

    package func side(of button: ComposerButton) -> ComposerButtonSide? {
        if left.contains(button) { return .left }
        if right.contains(button) { return .right }
        return nil
    }

    package var isValid: Bool {
        let shown = shown
        return Set(shown).count == shown.count && !left.contains(.voice)
    }

    package func shifted(_ button: ComposerButton, by delta: Int) -> Self {
        var next = self
        guard let side = side(of: button) else { return self }
        var buttons = buttons(on: side)
        guard let index = buttons.firstIndex(of: button) else { return self }
        let target = index + delta
        guard buttons.indices.contains(target) else { return self }
        buttons.swapAt(index, target)
        next.set(buttons, on: side)
        return next
    }

    package func movedAcross(_ button: ComposerButton) -> Self {
        guard button.canMoveAcross, let side = side(of: button) else { return self }
        return hiding(button).showing(button, on: side == .left ? .right : .left)
    }

    package func hiding(_ button: ComposerButton) -> Self {
        Self(left: left.filter { $0 != button }, right: right.filter { $0 != button })
    }

    package func showing(_ button: ComposerButton, on side: ComposerButtonSide) -> Self {
        guard !shown.contains(button) else { return self }
        var next = self
        if side == .left, button.canMoveAcross {
            next.left.append(button)
        } else {
            next.right.append(button)
        }
        return next
    }

    private mutating func set(_ buttons: [ComposerButton], on side: ComposerButtonSide) {
        if side == .left { left = buttons } else { right = buttons }
    }
}

package extension ComposerButtonLayout {
    struct Lenient: Decodable {
        package let layout: ComposerButtonLayout

        private enum CodingKeys: String, CodingKey {
            case left, right
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            var seen = Set<ComposerButton>()
            func known(_ names: [String], allowsAnyButton: Bool) -> [ComposerButton] {
                names.compactMap(ComposerButton.init(rawValue:)).filter {
                    ($0.canMoveAcross || allowsAnyButton) && seen.insert($0).inserted
                }
            }
            let left = try container.decode([String].self, forKey: .left)
            let right = try container.decode([String].self, forKey: .right)
            layout = ComposerButtonLayout(
                left: known(left, allowsAnyButton: false),
                right: known(right, allowsAnyButton: true))
        }
    }
}
