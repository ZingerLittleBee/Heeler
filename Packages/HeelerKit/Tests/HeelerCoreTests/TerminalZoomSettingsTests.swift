import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@MainActor
@Suite("Terminal zoom settings")
struct TerminalZoomSettingsTests {
    @Test func defaultsToEightPoints() {
        let defaults = InMemoryUserDefaults()

        #expect(TerminalZoomSettings(defaults: defaults).fontSize == 8)
    }

    @Test func fontSizePersistsAcrossStoreInstances() {
        let defaults = InMemoryUserDefaults()
        let settings = TerminalZoomSettings(defaults: defaults)

        settings.setFontSize(21)

        #expect(TerminalZoomSettings(defaults: defaults).fontSize == 21)
    }

    @Test func adjustingStepsFromTheCurrentSize() {
        let defaults = InMemoryUserDefaults()
        let settings = TerminalZoomSettings(defaults: defaults)

        settings.adjust(by: 1)
        settings.adjust(by: 1)
        settings.adjust(by: -1)

        #expect(settings.fontSize == 9)
    }

    @Test func fractionalZoomLandsOnWholePoints() {
        let defaults = InMemoryUserDefaults()
        let settings = TerminalZoomSettings(defaults: defaults)

        settings.setFontSize(17.4)

        #expect(settings.fontSize == 17)
    }

    @Test(arguments: [(Float(-3), Float(4)), (Float(1), Float(4)), (Float(400), Float(32))])
    func outOfRangeSizesClampToTheSupportedWindow(requested: Float, expected: Float) {
        let defaults = InMemoryUserDefaults()
        let settings = TerminalZoomSettings(defaults: defaults)

        settings.setFontSize(requested)

        #expect(settings.fontSize == expected)
    }

    @Test func persistedSizeFromAWiderRangeIsClampedOnLoad() {
        let defaults = InMemoryUserDefaults()
        defaults.set(Float(64), forKey: "terminal-font-size")

        #expect(TerminalZoomSettings(defaults: defaults).fontSize == 32)
    }
}
