import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("Diff layout settings")
struct DiffLayoutSettingsTests {
    @Test func defaultsToUnified() {
        let defaults = InMemoryUserDefaults()

        let settings = DiffLayoutSettings(defaults: defaults, offersSideBySide: true)

        #expect(settings.layout == .unified)
        #expect(settings.offersSideBySide)
        #expect(!DiffLayoutSettings(defaults: defaults, offersSideBySide: false).offersSideBySide)
    }

    @Test func selectionPersistsAcrossInstances() {
        let defaults = InMemoryUserDefaults()
        let settings = DiffLayoutSettings(defaults: defaults, offersSideBySide: true)

        settings.select(.sideBySide)

        #expect(defaults.string(forKey: "changes.diff-layout") == "sideBySide")
        #expect(DiffLayoutSettings(defaults: defaults, offersSideBySide: true).layout == .sideBySide)
        // A phone keeps the stored choice; the policy shows it Unified.
        #expect(DiffLayoutSettings(defaults: defaults, offersSideBySide: false).layout == .sideBySide)

        settings.select(.unified)

        #expect(defaults.string(forKey: "changes.diff-layout") == "unified")
        #expect(DiffLayoutSettings(defaults: defaults, offersSideBySide: true).layout == .unified)
    }

    @Test func unknownStoredValueFallsBackToUnified() {
        let defaults = InMemoryUserDefaults()
        defaults.set("columns", forKey: "changes.diff-layout")

        #expect(DiffLayoutSettings(defaults: defaults, offersSideBySide: true).layout == .unified)
    }

    @Test func segmentsAreSideBySideThenUnified() {
        #expect(DiffLayout.allCases == [.sideBySide, .unified])
        #expect(DiffLayout.allCases.map(\.title) == ["Side by Side", "Unified"])
    }
}
