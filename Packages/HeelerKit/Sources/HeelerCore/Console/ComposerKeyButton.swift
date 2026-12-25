import Foundation

package struct ComposerKeyButton: Codable, Hashable, Identifiable, Sendable {
    package enum Action: Hashable, Sendable, Codable {
        case keys([String])

        private enum CodingKeys: String, CodingKey {
            case keys
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self = .keys(try container.decode([String].self, forKey: .keys))
        }

        package func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .keys(let names): try container.encode(names, forKey: .keys)
            }
        }
    }

    package static let maxCount = 24
    package static let maxChords = 8
    package static let maxLabelLength = 24

    package var id: UUID
    package var label: String?
    package var action: Action

    package init(id: UUID = UUID(), label: String? = nil, action: Action) {
        self.id = id
        self.label = label
        self.action = action
    }

    package init(id: UUID = UUID(), label: String? = nil, keys: [String]) {
        self.init(id: id, label: label, action: .keys(keys))
    }

    package var names: [String] {
        switch action {
        case .keys(let names): names
        }
    }

    package var isValid: Bool {
        let names = names
        return (1...Self.maxChords).contains(names.count)
            && names.allSatisfy(TerminalKeyEncoder.isValidChord)
            && (label?.count ?? 0) <= Self.maxLabelLength
    }

    package var sanitized: ComposerKeyButton? {
        var next = self
        let trimmed = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        next.label = trimmed.isEmpty ? nil : String(trimmed.prefix(Self.maxLabelLength))
        return next.isValid ? next : nil
    }

    package var displayLabel: String {
        let custom = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? autoLabel : custom
    }

    package var autoLabel: String {
        names.map(Self.glyphs(for:)).joined(separator: " ")
    }

    package var chordsDescription: String {
        names.map(Self.words(for:)).joined(separator: ", ")
    }

    package var accessibilityDescription: String {
        let custom = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? chordsDescription : "\(custom), \(chordsDescription)"
    }

    private struct Chord {
        var modifiers: [Modifier]
        var key: String
    }

    private enum Modifier: Int, CaseIterable {
        case ctrl, alt, shift, command

        init?(name: String) {
            switch name {
            case "ctrl", "control": self = .ctrl
            case "alt", "meta", "opt": self = .alt
            case "shift": self = .shift
            case "super", "cmd": self = .command
            default: return nil
            }
        }

        var glyph: String {
            switch self {
            case .ctrl: "⌃"
            case .alt: "⌥"
            case .shift: "⇧"
            case .command: "⌘"
            }
        }

        var word: String {
            switch self {
            case .ctrl: "Ctrl"
            case .alt: "Alt"
            case .shift: "Shift"
            case .command: "Cmd"
            }
        }
    }

    private static func parseChord(_ spec: String) -> Chord {
        var parts = spec.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        let key = parts.popLast() ?? ""
        let modifiers = Set(parts.compactMap(Modifier.init(name:)))
        return Chord(modifiers: Modifier.allCases.filter(modifiers.contains), key: key)
    }

    private static func glyphs(for spec: String) -> String {
        let chord = parseChord(spec)
        return chord.modifiers.map(\.glyph).joined() + keyGlyph(chord.key)
    }

    private static func words(for spec: String) -> String {
        let chord = parseChord(spec)
        return (chord.modifiers.map(\.word) + [keyWord(chord.key)]).joined(separator: "+")
    }

    private static func keyGlyph(_ key: String) -> String {
        switch key {
        case "enter", "return": "⏎"
        case "tab": "⇥"
        case "esc", "escape": "⎋"
        case "backspace": "⌫"
        case "delete", "del": "⌦"
        case "space": "␣"
        case "up": "↑"
        case "down": "↓"
        case "left": "←"
        case "right": "→"
        case "pageup", "pgup": "PgUp"
        case "pagedown", "pgdn": "PgDn"
        case "home": "Home"
        case "end": "End"
        case "insert": "Ins"
        default: key.uppercased()
        }
    }

    private static func keyWord(_ key: String) -> String {
        switch key {
        case "enter", "return": "Enter"
        case "esc", "escape": "Esc"
        case "delete", "del": "Delete"
        case "pageup", "pgup": "Page Up"
        case "pagedown", "pgdn": "Page Down"
        case "insert": "Insert"
        case "backslash": "\\"
        case "tab", "space", "backspace", "up", "down", "left", "right", "home", "end":
            String(key.prefix(1)).uppercased() + String(key.dropFirst())
        default: key.uppercased()
        }
    }

    package static func chords(from text: String) -> [String]? {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard (1...maxChords).contains(words.count) else { return nil }
        let names = words.map(normalized)
        return names.allSatisfy(TerminalKeyEncoder.isValidChord) ? names : nil
    }

    package static func firstInvalidChord(in text: String) -> String? {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
            .first { !TerminalKeyEncoder.isValidChord(normalized($0)) }
    }

    private static func normalized(_ word: String) -> String {
        if word.unicodeScalars.count == 1, let scalar = word.unicodeScalars.first,
            scalar.value >= 0x41, scalar.value <= 0x5A
        {
            return "shift+" + word.lowercased()
        }
        return word.lowercased()
    }

    package enum PressIssue: Equatable, Sendable {
        case invalidKeys
        case hostHasNoSuchKey
    }

    package func pressIssue(usesHerdrNames: Bool) -> PressIssue? {
        guard isValid else { return .invalidKeys }
        if usesHerdrNames, !names.allSatisfy(HerdrKeyGrammar.accepts) { return .hostHasNoSuchKey }
        return nil
    }
}

package struct ComposerKeyPreset: Hashable, Identifiable, Sendable {
    package enum Group: CaseIterable, Sendable {
        case enter, navigation, control, function, other
    }

    package let id: String
    package let group: Group
    package let title: String
    package let keys: [String]

    private init(_ group: Group, _ title: String, _ keys: String...) {
        id = keys.joined(separator: " ")
        self.group = group
        self.title = title
        self.keys = keys
    }

    package func button(id: UUID = UUID()) -> ComposerKeyButton {
        ComposerKeyButton(id: id, keys: keys)
    }

    package static let all: [ComposerKeyPreset] = {
        var presets: [ComposerKeyPreset] = [
            Self(.enter, "Enter", "enter"),
            Self(.enter, "Ctrl+Enter", "ctrl+enter"),
            Self(.enter, "Shift+Enter", "shift+enter"),
            Self(.enter, "Alt+Enter", "alt+enter"),
            Self(.navigation, "Tab", "tab"),
            Self(.navigation, "Shift+Tab", "shift+tab"),
            Self(.navigation, "Esc", "esc"),
            Self(.navigation, "Up", "up"),
            Self(.navigation, "Down", "down"),
            Self(.navigation, "Left", "left"),
            Self(.navigation, "Right", "right"),
            Self(.control, "Ctrl+C", "ctrl+c"),
            Self(.control, "Ctrl+D", "ctrl+d"),
            Self(.control, "Ctrl+L", "ctrl+l"),
            Self(.control, "Ctrl+R", "ctrl+r"),
            Self(.control, "Ctrl+O", "ctrl+o"),
        ]
        for number in 1...12 {
            presets.append(Self(.function, "F\(number)", "f\(number)"))
        }
        presets.append(Self(.other, "Space", "space"))
        presets.append(Self(.other, "Backspace", "backspace"))
        return presets
    }()

    package static let common: [ComposerKeyPreset] =
        ["enter", "esc", "tab", "shift+tab", "ctrl+c", "up", "down"].compactMap { id in
            all.first { $0.id == id }
        }

    package static func presets(in group: Group) -> [ComposerKeyPreset] {
        all.filter { $0.group == group }
    }
}
