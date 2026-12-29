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
    package var keys: [ComposerKeyButton]

    package static let standard = Self(left: [.add, .commandMode, .links, .sendTo], right: [.voice])

    package init(left: [ComposerButton], right: [ComposerButton], keys: [ComposerKeyButton] = []) {
        self.left = left
        self.right = right
        self.keys = keys
    }

    private enum CodingKeys: String, CodingKey {
        case left, right, keys
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        left = try container.decode([ComposerButton].self, forKey: .left)
        right = try container.decode([ComposerButton].self, forKey: .right)
        keys = Self.lenientKeys(in: container, forKey: .keys)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(left, forKey: .left)
        try container.encode(right, forKey: .right)
        if !keys.isEmpty { try container.encode(keys, forKey: .keys) }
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
        return Set(shown).count == shown.count && !left.contains(.voice) && hasValidKeys
    }

    private var hasValidKeys: Bool {
        keys.count <= ComposerKeyButton.maxCount
            && Set(keys.map(\.id)).count == keys.count
            && keys.allSatisfy(\.isValid)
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
        var next = self
        next.left = left.filter { $0 != button }
        next.right = right.filter { $0 != button }
        return next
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

    package var canAddKey: Bool { keys.count < ComposerKeyButton.maxCount }

    package func addingKey(_ key: ComposerKeyButton) -> Self {
        guard canAddKey, !keys.contains(where: { $0.id == key.id }) else { return self }
        var next = self
        next.keys.append(key)
        return next
    }

    package func addingKeys(from presets: [ComposerKeyPreset]) -> Self {
        var next = self
        for preset in presets where next.canAddKey && !next.keys.contains(where: { $0.names == preset.keys }) {
            next.keys.append(preset.button())
        }
        return next
    }

    package func replacingKey(_ key: ComposerKeyButton) -> Self {
        guard let index = keys.firstIndex(where: { $0.id == key.id }) else { return self }
        var next = self
        next.keys[index] = key
        return next
    }

    package func removingKey(id: ComposerKeyButton.ID) -> Self {
        var next = self
        next.keys.removeAll { $0.id == id }
        return next
    }

    package func shiftedKey(id: ComposerKeyButton.ID, by delta: Int) -> Self {
        guard let index = keys.firstIndex(where: { $0.id == id }) else { return self }
        let target = index + delta
        guard keys.indices.contains(target) else { return self }
        var next = self
        next.keys.swapAt(index, target)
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
            case left, right, keys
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
                right: known(right, allowsAnyButton: true),
                keys: ComposerButtonLayout.lenientKeys(in: container, forKey: .keys))
        }
    }

    fileprivate static func lenientKeys<Key: CodingKey>(
        in container: KeyedDecodingContainer<Key>, forKey key: Key
    ) -> [ComposerKeyButton] {
        let entries = (try? container.decodeIfPresent([LenientKeyEntry].self, forKey: key)) ?? []
        var seen = Set<ComposerKeyButton.ID>()
        let keys = entries.compactMap(\.button).filter { seen.insert($0.id).inserted }
        return Array(keys.prefix(ComposerKeyButton.maxCount))
    }
}

private struct LenientKeyEntry: Decodable {
    let button: ComposerKeyButton?
    init(from decoder: any Decoder) {
        button = (try? ComposerKeyButton(from: decoder))?.sanitized
    }
}
