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
