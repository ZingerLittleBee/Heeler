import Foundation
import Testing

@testable import HeelerCore

@Suite("Composer key button")
struct ComposerKeyButtonTests {
    private static let requiredPresetKeys: [String] =
        [
            "enter", "ctrl+enter", "shift+enter", "alt+enter", "shift+tab", "tab", "esc",
            "up", "down", "left", "right",
            "ctrl+c", "ctrl+d", "ctrl+l", "ctrl+r", "ctrl+o", "space", "backspace",
        ] + (1...12).map { "f\($0)" }

    @Test func everyPresetIsInTheGrammarAndTheListIsComplete() {
        let ids = ComposerKeyPreset.all.map(\.id)
        #expect(Set(ids).count == ids.count)
        for key in Self.requiredPresetKeys {
            #expect(ids.contains(key), "\(key)")
        }
        for preset in ComposerKeyPreset.all {
            #expect(preset.keys.allSatisfy(TerminalKeyEncoder.isValidChord), "\(preset.id)")
            #expect(preset.button().isValid, "\(preset.id)")
            #expect(preset.button().names == preset.keys)
            #expect(!preset.title.isEmpty)
        }
    }

    @Test func everyGroupHasPresets() {
        for group in ComposerKeyPreset.Group.allCases {
            #expect(!ComposerKeyPreset.presets(in: group).isEmpty)
        }
        #expect(ComposerKeyPreset.presets(in: .function).map(\.title) == (1...12).map { "F\($0)" })
    }

    @Test func theStarterSetIsTheCommonKeysInOrder() {
        #expect(ComposerKeyPreset.common.map(\.id) == ["enter", "esc", "tab", "shift+tab", "ctrl+c", "up", "down"])
    }

    @Test func chordsAreTheEncodersGrammar() {
        for chord in ["enter", "ctrl+enter", "shift+tab", "F5", "Ctrl+C", "alt+x", "space", "f12", "home"] {
            #expect(TerminalKeyEncoder.isValidChord(chord), "\(chord)")
        }
        for chord in ["", "ctrl+", "ctrl+a+b", "shift", "hyper+a", "foo", "f13", "f0", "+", "enter ", " enter", "é"] {
            #expect(!TerminalKeyEncoder.isValidChord(chord), "\(chord)")
        }
    }

    @Test func typedChordsBecomeLowerCaseNames() {
        #expect(ComposerKeyButton.chords(from: "ctrl+enter") == ["ctrl+enter"])
        #expect(ComposerKeyButton.chords(from: "  Esc   Esc ") == ["esc", "esc"])
        #expect(ComposerKeyButton.chords(from: "F5") == ["f5"])
        #expect(ComposerKeyButton.chords(from: "SHIFT+TAB") == ["shift+tab"])
    }

    @Test func aSingleCapitalLetterMeansShiftPlusIt() {
        #expect(ComposerKeyButton.chords(from: "A") == ["shift+a"])
        #expect(ComposerKeyButton.chords(from: "a") == ["a"])
        #expect(ComposerKeyButton.chords(from: "ctrl+A") == ["ctrl+a"])
    }

    @Test func garbageIsNotAKeySequence() {
        for text in ["", "   ", "ctrl+", "hyper+x", "ctrl+enter, esc", "esc foo", "f13", "type this"] {
            #expect(ComposerKeyButton.chords(from: text) == nil, "\(text)")
        }
    }

    @Test func aSequenceHoldsAtMostEightChords() {
        #expect(ComposerKeyButton.chords(from: Array(repeating: "tab", count: 8).joined(separator: " "))?.count == 8)
        #expect(ComposerKeyButton.chords(from: Array(repeating: "tab", count: 9).joined(separator: " ")) == nil)
    }

    @Test func theFirstBadWordIsNamedForTheFieldsMessage() {
        #expect(ComposerKeyButton.firstInvalidChord(in: "esc foo tab") == "foo")
        #expect(ComposerKeyButton.firstInvalidChord(in: "esc tab") == nil)
        #expect(ComposerKeyButton.firstInvalidChord(in: "") == nil)
    }

    @Test func theAutoLabelIsModifierGlyphsThenTheKey() {
        let expected: [(String, String)] = [
            ("enter", "⏎"), ("ctrl+enter", "⌃⏎"), ("shift+tab", "⇧⇥"), ("alt+enter", "⌥⏎"), ("esc", "⎋"),
            ("up", "↑"), ("left", "←"), ("f5", "F5"), ("ctrl+c", "⌃C"), ("backspace", "⌫"), ("space", "␣"),
            ("ctrl+shift+tab", "⌃⇧⇥"), ("shift+ctrl+tab", "⌃⇧⇥"), ("cmd+k", "⌘K"), ("meta+x", "⌥X"),
            ("pageup", "PgUp"),
        ]
        for (chord, label) in expected {
            #expect(ComposerKeyButton(keys: [chord]).autoLabel == label, "\(chord)")
        }
        #expect(ComposerKeyButton(keys: ["esc", "esc"]).autoLabel == "⎋ ⎋")
    }

    @Test func aCustomLabelWinsAndABlankOneFallsBack() {
        #expect(ComposerKeyButton(label: "Send", keys: ["ctrl+enter"]).displayLabel == "Send")
        #expect(ComposerKeyButton(label: "  ", keys: ["ctrl+enter"]).displayLabel == "⌃⏎")
        #expect(ComposerKeyButton(label: nil, keys: ["ctrl+enter"]).displayLabel == "⌃⏎")
    }

    @Test func descriptionsNameTheKeysInWords() {
        #expect(ComposerKeyButton(keys: ["ctrl+enter"]).chordsDescription == "Ctrl+Enter")
        #expect(ComposerKeyButton(keys: ["shift+tab", "esc"]).chordsDescription == "Shift+Tab, Esc")
        #expect(ComposerKeyButton(keys: ["f12"]).chordsDescription == "F12")
        #expect(ComposerKeyButton(keys: ["pagedown"]).chordsDescription == "Page Down")
        #expect(ComposerKeyButton(label: "Go", keys: ["enter"]).accessibilityDescription == "Go, Enter")
        #expect(ComposerKeyButton(keys: ["enter"]).accessibilityDescription == "Enter")
    }

    @Test func aButtonNeedsOneToEightValidChordsAndAShortLabel() {
        #expect(ComposerKeyButton(keys: ["enter"]).isValid)
        #expect(!ComposerKeyButton(keys: []).isValid)
        #expect(!ComposerKeyButton(keys: ["enter", "nope"]).isValid)
        #expect(!ComposerKeyButton(keys: Array(repeating: "tab", count: 9)).isValid)
        #expect(ComposerKeyButton(label: String(repeating: "x", count: 24), keys: ["tab"]).isValid)
        #expect(!ComposerKeyButton(label: String(repeating: "x", count: 25), keys: ["tab"]).isValid)
    }

    @Test func sanitizingTrimsAndCutsTheLabelAndDropsBadKeys() {
        let long = ComposerKeyButton(label: "  " + String(repeating: "y", count: 30) + " ", keys: ["tab"])
        #expect(long.sanitized?.label == String(repeating: "y", count: 24))
        #expect(ComposerKeyButton(label: "   ", keys: ["tab"]).sanitized?.label == nil)
        #expect(ComposerKeyButton(keys: ["nope"]).sanitized == nil)
    }

    @Test func aPresetKeyCanCarryAnyLabelUpToTheLimit() {
        let renamed = ComposerKeyButton(label: "Change Permission", keys: ["shift+tab"])
        #expect(renamed.isValid)
        #expect(renamed.sanitized?.label == "Change Permission")
        #expect(renamed.displayLabel == "Change Permission")
        #expect(renamed.accessibilityDescription == "Change Permission, Shift+Tab")
        #expect(renamed.names == ["shift+tab"])
    }

    @Test func aHerdrHostRefusesKeysItHasNoNameFor() {
        #expect(ComposerKeyButton(keys: ["home"]).pressIssue(usesHerdrNames: true) == .hostHasNoSuchKey)
        #expect(ComposerKeyButton(keys: ["esc", "pagedown"]).pressIssue(usesHerdrNames: true) == .hostHasNoSuchKey)
        #expect(ComposerKeyButton(keys: ["home"]).pressIssue(usesHerdrNames: false) == nil)
        #expect(ComposerKeyButton(keys: ["ctrl+enter", "shift+tab", "f12"]).pressIssue(usesHerdrNames: true) == nil)
        #expect(ComposerKeyButton(keys: ["nope"]).pressIssue(usesHerdrNames: false) == .invalidKeys)
    }

    @Test func everyPresetCanBePressedOnEveryHost() {
        for preset in ComposerKeyPreset.all {
            #expect(preset.button().pressIssue(usesHerdrNames: true) == nil, "\(preset.id)")
            #expect(preset.button().pressIssue(usesHerdrNames: false) == nil, "\(preset.id)")
        }
    }

    @Test func aButtonSavesItsKeysUnderAnActionAndKeepsItsOrder() throws {
        let id = UUID()
        let button = ComposerKeyButton(id: id, label: "Go", keys: ["esc", "enter"])
        let data = try JSONEncoder().encode(button)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["id"] as? String == id.uuidString)
        #expect(object["label"] as? String == "Go")
        #expect((object["action"] as? [String: Any])?["keys"] as? [String] == ["esc", "enter"])
        #expect(try JSONDecoder().decode(ComposerKeyButton.self, from: data) == button)
    }

    @Test func anActionThisBuildDoesNotKnowDoesNotDecode() {
        let json = #"{"id":"\#(UUID().uuidString)","action":{"text":"hello"}}"#
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ComposerKeyButton.self, from: Data(json.utf8))
        }
    }
}
