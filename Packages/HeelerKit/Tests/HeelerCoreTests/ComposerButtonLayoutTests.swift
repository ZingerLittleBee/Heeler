import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@Suite("Composer button layout")
struct ComposerButtonLayoutTests {
    @Test func standardLayoutKeepsTodaysButtons() {
        let layout = ComposerButtonLayout.standard
        #expect(layout.left == [.add, .commandMode, .links, .sendTo])
        #expect(layout.right == [.voice])
        #expect(layout.hidden == [.model, .effort])
        #expect(layout.isValid)
    }

    @Test func shiftMovesAButtonAlongItsSideAndStopsAtTheEnds() {
        let layout = ComposerButtonLayout.standard
        #expect(layout.shifted(.add, by: 1).left == [.commandMode, .add, .links, .sendTo])
        #expect(layout.shifted(.links, by: -1).left == [.add, .links, .commandMode, .sendTo])
        #expect(layout.shifted(.add, by: -1) == layout)
        #expect(layout.shifted(.sendTo, by: 1) == layout)
        #expect(layout.shifted(.voice, by: 1) == layout)
    }

    @Test func movingAcrossLandsAtTheEndOfTheOtherSide() {
        let layout = ComposerButtonLayout.standard.movedAcross(.commandMode)
        #expect(layout.left == [.add, .links, .sendTo])
        #expect(layout.right == [.voice, .commandMode])
        #expect(layout.movedAcross(.commandMode) == ComposerButtonLayout(
            left: [.add, .links, .sendTo, .commandMode], right: [.voice]))
    }

    @Test func theMicStaysBesideSend() {
        let layout = ComposerButtonLayout.standard
        #expect(layout.movedAcross(.voice) == layout)
        let hidden = layout.hiding(.voice)
        #expect(hidden.hidden == [.model, .effort, .voice])
        #expect(hidden.showing(.voice, on: .left).right == [.voice])
        #expect(!ComposerButtonLayout(left: [.voice], right: []).isValid)
    }

    @Test func hidingAndShowingRoundTrip() {
        let layout = ComposerButtonLayout.standard.hiding(.links)
        #expect(layout.left == [.add, .commandMode, .sendTo])
        #expect(layout.hidden == [.links, .model, .effort])
        #expect(layout.showing(.links, on: .right).right == [.voice, .links])
        #expect(layout.showing(.links, on: .left).left == [.add, .commandMode, .sendTo, .links])
        #expect(layout.showing(.add, on: .right) == layout)
        #expect(layout.hiding(.links) == layout)
    }

    @Test func sendToIsOnByDefaultAndSavedByName() throws {
        #expect(ComposerButtonLayout.standard.left.contains(.sendTo))
        let data = try JSONEncoder().encode(ComposerButtonLayout(left: [], right: [.sendTo]))
        #expect(String(decoding: data, as: UTF8.self).contains("\"send_to\""))
    }

    @Test func aRepeatedButtonIsInvalid() {
        #expect(!ComposerButtonLayout(left: [.add, .add], right: []).isValid)
        #expect(!ComposerButtonLayout(left: [.add], right: [.add]).isValid)
        #expect(ComposerButtonLayout(left: [], right: []).isValid)
    }

    @Test func encodesAndDecodesWithItsButtonNames() throws {
        let layout = ComposerButtonLayout(left: [.commandMode], right: [.voice, .add])
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(ComposerButtonLayout.self, from: data) == layout)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("command_mode"))
    }

    @Test func lenientDecodingDropsUnknownRepeatedAndMisplacedButtons() throws {
        let json = #"{"left":["add","teleport","add","voice","links"],"right":["voice","hologram","command_mode"]}"#
        let decoded = try JSONDecoder().decode(ComposerButtonLayout.Lenient.self, from: Data(json.utf8))
        #expect(decoded.layout == ComposerButtonLayout(left: [.add, .links], right: [.voice, .commandMode]))
        #expect(decoded.layout.isValid)
    }

    private func key(_ keys: String..., label: String? = nil, id: UUID = UUID()) -> ComposerKeyButton {
        ComposerKeyButton(id: id, label: label, keys: keys)
    }

    @Test func noKeyButtonsByDefault() {
        #expect(ComposerButtonLayout.standard.keys.isEmpty)
        #expect(ComposerButtonLayout(left: [], right: []).keys.isEmpty)
    }

    @Test func aLayoutWithoutKeyButtonsSavesTheSameBytesAsBefore() throws {
        let data = try JSONEncoder().encode(ComposerButtonLayout.standard)
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("keys"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["left", "right"])
    }

    @Test func aLayoutSavedBeforeKeyButtonsExistedLoadsAsItWas() throws {
        let json = #"{"left":["add","links"],"right":["voice"]}"#
        let expected = ComposerButtonLayout(left: [.add, .links], right: [.voice])
        let lenient = try JSONDecoder().decode(ComposerButtonLayout.Lenient.self, from: Data(json.utf8))
        #expect(lenient.layout == expected)
        #expect(lenient.layout.keys.isEmpty)
        #expect(try JSONDecoder().decode(ComposerButtonLayout.self, from: Data(json.utf8)) == expected)
    }

    @Test func keyButtonsRoundTripInOrder() throws {
        let layout = ComposerButtonLayout.standard.addingKey(key("ctrl+enter", label: "Go"))
            .addingKey(key("esc", "esc")).addingKey(key("shift+tab"))
        let data = try JSONEncoder().encode(layout)
        #expect(try JSONDecoder().decode(ComposerButtonLayout.self, from: data) == layout)
        #expect(try JSONDecoder().decode(ComposerButtonLayout.Lenient.self, from: data).layout == layout)
        #expect(layout.keys.map(\.names) == [["ctrl+enter"], ["esc", "esc"], ["shift+tab"]])
    }

    @Test func lenientDecodingDropsBadKeyButtonsAndKeepsTheLayout() throws {
        let good = UUID(), duplicate = UUID(), unique = UUID()
        let json = """
            {"left":["add"],"right":["voice"],"keys":[
              {"id":"\(good)","action":{"keys":["ctrl+enter"]}},
              {"id":"\(UUID())","action":{"keys":["hyper+nope"]}},
              {"id":"\(UUID())","action":{"keys":[]}},
              {"id":"\(UUID())","action":{"text":"hello"}},
              {"id":"\(UUID())","label":7,"action":{"keys":["tab"]}},
              {"id":"not-a-uuid","action":{"keys":["tab"]}},
              {"label":"x"},
              12,
              "oops",
              {"id":"\(good)","action":{"keys":["tab"]}},
              {"id":"\(duplicate)","label":"  Spacey label that is far too long  ","action":{"keys":["shift+tab"]}},
              {"id":"\(unique)","action":{"keys":["f5"]}}
            ]}
            """
        let layout = try JSONDecoder().decode(ComposerButtonLayout.Lenient.self, from: Data(json.utf8)).layout
        #expect(layout.left == [.add] && layout.right == [.voice])
        #expect(layout.keys.map(\.id) == [good, duplicate, unique])
        #expect(layout.keys.map(\.names) == [["ctrl+enter"], ["shift+tab"], ["f5"]])
        #expect(layout.keys[1].label == "Spacey label that is far")
        #expect(layout.isValid)
    }

    @Test func aKeysFieldThatIsNotAListIsNoKeyButtons() throws {
        for field in [#""oops""#, "7", "null", #"{"a":1}"#] {
            let json = #"{"left":["add"],"right":["voice"],"keys":\#(field)}"#
            let layout = try JSONDecoder().decode(ComposerButtonLayout.Lenient.self, from: Data(json.utf8)).layout
            #expect(layout == ComposerButtonLayout(left: [.add], right: [.voice]), "\(field)")
        }
    }

    @Test func lenientDecodingStopsAtTheHostsLimit() throws {
        let entries = (0..<(ComposerKeyButton.maxCount + 6))
            .map { _ in #"{"id":"\#(UUID())","action":{"keys":["tab"]}}"# }
        let json = #"{"left":[],"right":[],"keys":[\#(entries.joined(separator: ","))]}"#
        let layout = try JSONDecoder().decode(ComposerButtonLayout.Lenient.self, from: Data(json.utf8)).layout
        #expect(layout.keys.count == ComposerKeyButton.maxCount)
        #expect(layout.isValid)
    }

    @Test func movingAndHidingButtonsKeepsTheKeyButtons() {
        let keyed = ComposerButtonLayout.standard.addingKey(key("tab"))
        #expect(keyed.hiding(.links).keys == keyed.keys)
        #expect(keyed.movedAcross(.commandMode).keys == keyed.keys)
        #expect(keyed.shifted(.add, by: 1).keys == keyed.keys)
        #expect(keyed.hiding(.links).showing(.links, on: .right).keys == keyed.keys)
    }

    @Test func keyButtonsAreAddedReplacedRemovedAndMoved() {
        let first = key("enter"), second = key("esc"), third = key("tab")
        var layout = ComposerButtonLayout.standard.addingKey(first).addingKey(second).addingKey(third)
        #expect(layout.keys == [first, second, third])
        #expect(layout.addingKey(first) == layout)

        layout = layout.shiftedKey(id: third.id, by: -1)
        #expect(layout.keys == [first, third, second])
        #expect(layout.shiftedKey(id: first.id, by: -1) == layout)
        #expect(layout.shiftedKey(id: second.id, by: 1) == layout)
        #expect(layout.shiftedKey(id: UUID(), by: 1) == layout)

        var edited = second
        edited.action = .keys(["ctrl+c"])
        edited.label = "Stop"
        layout = layout.replacingKey(edited)
        #expect(layout.keys == [first, third, edited])
        #expect(layout.replacingKey(key("up")) == layout)

        layout = layout.removingKey(id: third.id)
        #expect(layout.keys == [first, edited])
        #expect(layout.removingKey(id: UUID()) == layout)
    }

    @Test func addingKeysStopsAtTheLimit() {
        var layout = ComposerButtonLayout.standard
        for _ in 0..<ComposerKeyButton.maxCount { layout = layout.addingKey(key("tab")) }
        #expect(layout.keys.count == ComposerKeyButton.maxCount)
        #expect(!layout.canAddKey)
        #expect(layout.addingKey(key("esc")) == layout)
        #expect(layout.isValid)
    }

    @Test func theStarterSetSkipsKeysAlreadyThere() {
        let layout = ComposerButtonLayout.standard.addingKey(key("esc"))
            .addingKeys(from: ComposerKeyPreset.common)
        #expect(layout.keys.map(\.names) == [["esc"], ["enter"], ["tab"], ["shift+tab"], ["ctrl+c"], ["up"], ["down"]])
        #expect(layout.addingKeys(from: ComposerKeyPreset.common) == layout)
        #expect(Set(layout.keys.map(\.id)).count == layout.keys.count)
        #expect(layout.isValid)
    }

    @Test func theStarterSetHonoursTheLimit() {
        var layout = ComposerButtonLayout.standard
        for _ in 0..<(ComposerKeyButton.maxCount - 2) { layout = layout.addingKey(key("tab", "tab")) }
        layout = layout.addingKeys(from: ComposerKeyPreset.common)
        #expect(layout.keys.count == ComposerKeyButton.maxCount)
    }

    @Test func aLayoutWithBadKeyButtonsIsInvalid() {
        let id = UUID()
        #expect(!ComposerButtonLayout(left: [], right: [], keys: [key("tab", id: id), key("esc", id: id)]).isValid)
        #expect(!ComposerButtonLayout(left: [], right: [], keys: [key("nope")]).isValid)
        #expect(!ComposerButtonLayout(left: [], right: [], keys: [ComposerKeyButton(keys: [])]).isValid)
        let longLabel = ComposerKeyButton(label: String(repeating: "x", count: 25), keys: ["tab"])
        #expect(!ComposerButtonLayout(left: [], right: [], keys: [longLabel]).isValid)
        let tooMany = (0...ComposerKeyButton.maxCount).map { _ in key("tab") }
        #expect(!ComposerButtonLayout(left: [], right: [], keys: tooMany).isValid)
        #expect(ComposerButtonLayout(left: [], right: [], keys: [key("tab"), key("esc")]).isValid)
    }

    @Test func lenientDecodingStillRejectsAWrongStructure() {
        for json in [#"{"left":["add"]}"#, #"{"left":"add","right":[]}"#, #"[]"#] {
            #expect(throws: DecodingError.self) {
                try JSONDecoder().decode(ComposerButtonLayout.Lenient.self, from: Data(json.utf8))
            }
        }
    }
}

@MainActor
@Suite("Composer button layout store")
struct ComposerButtonLayoutStoreTests {
    private let key = "composer-button-layouts"

    @Test func aHostWithNoChoiceFollowsTheStandardButtons() {
        let store = ComposerButtonLayoutStore(defaults: InMemoryUserDefaults())
        #expect(store.layout(for: UUID()) == .standard)
        #expect(store.hostLayouts.isEmpty)
    }

    @Test func layoutsPersistPerHost() throws {
        let defaults = InMemoryUserDefaults()
        let first = UUID(), second = UUID()
        let custom = ComposerButtonLayout.standard.hiding(.links)
        let store = ComposerButtonLayoutStore(defaults: defaults)
        try store.setLayout(custom, for: first)

        let reloaded = ComposerButtonLayoutStore(defaults: defaults)
        #expect(reloaded.layout(for: first) == custom)
        #expect(reloaded.layout(for: second) == .standard)
    }

    @Test func aNameFromAnotherBuildIsDroppedNotFatal() throws {
        let defaults = InMemoryUserDefaults()
        let host = UUID()
        try ComposerButtonLayoutStore(defaults: defaults).setLayout(
            ComposerButtonLayout(left: [.add, .links], right: [.voice]), for: host)
        let saved = try #require(defaults.data(forKey: key))
        let text = try #require(String(data: saved, encoding: .utf8))
        #expect(text.contains(#""links""#))
        defaults.set(Data(text.replacingOccurrences(of: #""links""#, with: #""teleport""#).utf8), forKey: key)

        let store = ComposerButtonLayoutStore(defaults: defaults)
        #expect(store.catalogLoadError == nil)
        #expect(store.layout(for: host) == ComposerButtonLayout(left: [.add], right: [.voice]))
    }

    @Test func anUnreadableCatalogKeepsItsBytesAndRefusesWritesUntilReset() throws {
        let defaults = InMemoryUserDefaults()
        let bytes = Data(#"{"version":9,"hostLayouts":{}}"#.utf8)
        defaults.set(bytes, forKey: key)
        let store = ComposerButtonLayoutStore(defaults: defaults)
        #expect(store.catalogLoadError == .catalogUnreadable)
        #expect(throws: ComposerButtonLayoutStoreError.catalogUnreadable) {
            try store.setLayout(.standard, for: UUID())
        }
        #expect(defaults.data(forKey: key) == bytes)

        store.resetUnreadableCatalog()
        #expect(store.catalogLoadError == nil)
        try store.setLayout(.standard.hiding(.add), for: UUID())
    }

    @Test func anInvalidLayoutIsRefusedAndSavesNothing() throws {
        let defaults = InMemoryUserDefaults()
        let store = ComposerButtonLayoutStore(defaults: defaults)
        let good = UUID(), bad = UUID()
        #expect(throws: ComposerButtonLayoutStoreError.invalidLayout) {
            try store.setLayouts([
                good: .standard.hiding(.add),
                bad: ComposerButtonLayout(left: [.add, .add], right: []),
            ])
        }
        #expect(store.hostLayouts.isEmpty)
        #expect(defaults.data(forKey: key) == nil)
    }

    @Test func launchBeforeFirstUnlockKeepsSavedLayouts() throws {
        let saved = InMemoryUserDefaults()
        let host = UUID(), other = UUID()
        let custom = ComposerButtonLayout.standard.hiding(.commandMode)
        try ComposerButtonLayoutStore(defaults: saved).setLayout(custom, for: host)
        let data = try #require(saved.data(forKey: key))

        let defaults = InMemoryUserDefaults()
        var isUnlocked = false
        let store = ComposerButtonLayoutStore(defaults: defaults, isProtectedDataAvailable: { isUnlocked })
        #expect(store.isAwaitingProtectedData)
        #expect(throws: ComposerButtonLayoutStoreError.awaitingProtectedData) {
            try store.setLayout(.standard, for: other)
        }
        #expect(defaults.data(forKey: key) == nil)

        defaults.set(data, forKey: key)
        isUnlocked = true
        #expect(store.reloadIfAwaitingProtectedData())
        #expect(store.layout(for: host) == custom)
    }

    @Test func aCatalogSavedBeforeKeyButtonsExistedLoadsAsItWas() throws {
        let defaults = InMemoryUserDefaults()
        let host = UUID(), other = UUID()
        let json =
            #"{"version":1,"hostLayouts":["\#(host)",{"left":["add","links"],"right":["voice"]},"\#(other)",{"left":[],"right":["voice"]}]}"#
        defaults.set(Data(json.utf8), forKey: key)

        let store = ComposerButtonLayoutStore(defaults: defaults)
        #expect(store.catalogLoadError == nil)
        #expect(store.layout(for: host) == ComposerButtonLayout(left: [.add, .links], right: [.voice]))
        #expect(store.layout(for: other) == ComposerButtonLayout(left: [], right: [.voice]))
        #expect(store.layout(for: host).keys.isEmpty)
        #expect(store.layout(for: UUID()) == .standard)
    }

    @Test func keyButtonsPersistPerHost() throws {
        let defaults = InMemoryUserDefaults()
        let first = UUID(), second = UUID()
        let keyed = ComposerButtonLayout.standard
            .addingKey(ComposerKeyButton(label: "Go", keys: ["ctrl+enter"]))
            .addingKey(ComposerKeyButton(keys: ["esc", "esc"]))
        try ComposerButtonLayoutStore(defaults: defaults).setLayout(keyed, for: first)

        let reloaded = ComposerButtonLayoutStore(defaults: defaults)
        #expect(reloaded.catalogLoadError == nil)
        #expect(reloaded.layout(for: first) == keyed)
        #expect(reloaded.layout(for: second) == .standard)
        #expect(reloaded.layout(for: second).keys.isEmpty)
    }

    @Test func aCorruptKeyButtonInTheSavedBytesIsDroppedAndNothingElseIsLost() throws {
        let defaults = InMemoryUserDefaults()
        let host = UUID(), other = UUID()
        let keep = ComposerKeyButton(keys: ["shift+tab"])
        let custom = ComposerButtonLayout.standard.hiding(.links).addingKey(keep).addingKey(ComposerKeyButton(keys: ["f5"]))
        let store = ComposerButtonLayoutStore(defaults: defaults)
        try store.setLayout(custom, for: host)
        try store.setLayout(.standard.hiding(.add), for: other)
        let saved = try #require(defaults.data(forKey: key))
        let text = try #require(String(data: saved, encoding: .utf8))
        #expect(text.contains(#""f5""#))
        defaults.set(Data(text.replacingOccurrences(of: #""f5""#, with: #""not a key""#).utf8), forKey: key)

        let reloaded = ComposerButtonLayoutStore(defaults: defaults)
        #expect(reloaded.catalogLoadError == nil)
        #expect(reloaded.layout(for: host) == ComposerButtonLayout.standard.hiding(.links).addingKey(keep))
        #expect(reloaded.layout(for: other) == .standard.hiding(.add))
    }

    @Test func aWrongTypedKeysFieldInTheSavedBytesLeavesTheCatalogReadable() throws {
        let defaults = InMemoryUserDefaults()
        let host = UUID()
        let json = #"{"version":1,"hostLayouts":["\#(host)",{"left":["add"],"right":["voice"],"keys":"oops"}]}"#
        defaults.set(Data(json.utf8), forKey: key)
        let store = ComposerButtonLayoutStore(defaults: defaults)
        #expect(store.catalogLoadError == nil)
        #expect(store.layout(for: host) == ComposerButtonLayout(left: [.add], right: [.voice]))
    }

    @Test func anInvalidKeyButtonIsRefusedAndSavesNothing() throws {
        let defaults = InMemoryUserDefaults()
        let store = ComposerButtonLayoutStore(defaults: defaults)
        let bad = ComposerButtonLayout.standard.addingKey(ComposerKeyButton(keys: ["hyper+nope"]))
        #expect(!bad.keys.isEmpty)
        #expect(throws: ComposerButtonLayoutStoreError.invalidLayout) {
            try store.setLayout(bad, for: UUID())
        }
        #expect(store.hostLayouts.isEmpty)
        #expect(defaults.data(forKey: key) == nil)
    }

    @Test func applyCopiesKeyButtonsToo() throws {
        let defaults = InMemoryUserDefaults()
        let source = UUID(), same = UUID(), keyless = UUID()
        let keyed = ComposerButtonLayout.standard.addingKeys(from: ComposerKeyPreset.common)
        let store = ComposerButtonLayoutStore(defaults: defaults)
        try store.setLayout(keyed, for: source)
        try store.setLayout(keyed, for: same)
        try store.setLayout(.standard.hiding(.links), for: keyless)

        #expect(try store.apply(from: source, to: [source, same, keyless]) == 1)
        #expect(store.layout(for: keyless) == keyed)
        #expect(store.layout(for: keyless).keys.count == ComposerKeyPreset.common.count)
        #expect(ComposerButtonLayoutStore(defaults: defaults).layout(for: keyless) == keyed)
    }

    @Test func aKeyOnlyDifferenceCountsAsAChangeWhenApplying() throws {
        let store = ComposerButtonLayoutStore(defaults: InMemoryUserDefaults())
        let source = UUID(), other = UUID()
        try store.setLayout(.standard.addingKey(ComposerKeyButton(keys: ["tab"])), for: source)
        #expect(try store.apply(from: source, to: [source, other]) == 1)
        #expect(store.layout(for: other).keys.count == 1)
        #expect(try store.apply(from: source, to: [source, other]) == 0)
    }

    @Test func applyingFromAHostWithoutKeysClearsTheOthers() throws {
        let store = ComposerButtonLayoutStore(defaults: InMemoryUserDefaults())
        let source = UUID(), other = UUID()
        try store.setLayout(.standard.addingKey(ComposerKeyButton(keys: ["tab"])), for: other)
        #expect(try store.apply(from: source, to: [source, other]) == 1)
        #expect(store.layout(for: other).keys.isEmpty)
    }

    @Test func applyCopiesOneHostsButtonsToTheOthersInOneWrite() throws {
        let defaults = InMemoryUserDefaults()
        let source = UUID(), same = UUID(), other = UUID()
        let custom = ComposerButtonLayout.standard.movedAcross(.links)
        let store = ComposerButtonLayoutStore(defaults: defaults)
        try store.setLayout(custom, for: source)
        try store.setLayout(custom, for: same)

        #expect(try store.apply(from: source, to: [source, same, other]) == 1)
        #expect(store.layout(for: other) == custom)
        #expect(try store.apply(from: source, to: [source, same, other]) == 0)
        #expect(ComposerButtonLayoutStore(defaults: defaults).layout(for: other) == custom)
    }
}
