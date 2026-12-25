import CoreGraphics
import Foundation
import Testing

@testable import HeelerCore

@Suite("Composer key row presentation")
struct ComposerKeyRowPresentationTests {
    private typealias Row = ComposerKeyRowPresentation

    @Test func theRowIsAbsentWithoutKeyButtonsOrWhileFolded() {
        #expect(Row.visibility(keyCount: 0, isFolded: false, isCovered: false) == .absent)
        #expect(Row.visibility(keyCount: 0, isFolded: false, isCovered: true) == .absent)
        #expect(Row.visibility(keyCount: 3, isFolded: true, isCovered: false) == .absent)
        #expect(Row.visibility(keyCount: 3, isFolded: true, isCovered: true) == .absent)
    }

    @Test func theVoiceBarCoversTheRowInsteadOfRemovingIt() {
        #expect(Row.visibility(keyCount: 1, isFolded: false, isCovered: true) == .covered)
        #expect(Row.visibility(keyCount: 1, isFolded: false, isCovered: false) == .visible)
    }

    @Test func theScrollerKeepsAUsableWidthInTheActionRowOrTakesItsOwnLine() {
        let leading: CGFloat = 4 * 44 + 3 * 8
        let trailing: CGFloat = 3 * 44 + 2 * 8
        #expect(!Row.fitsInActionRow(rowWidth: 343, leadingWidth: leading, trailingWidth: trailing))
        #expect(!Row.fitsInActionRow(rowWidth: 288, leadingWidth: leading, trailingWidth: trailing))
        #expect(Row.fitsInActionRow(rowWidth: 460, leadingWidth: leading, trailingWidth: trailing))
        #expect(Row.fitsInActionRow(rowWidth: 0, leadingWidth: leading, trailingWidth: trailing))
        let exactly = leading + trailing + 2 * Row.actionRowSpacing + Row.minimumInlineWidth
        #expect(Row.fitsInActionRow(rowWidth: exactly, leadingWidth: leading, trailingWidth: trailing))
        #expect(!Row.fitsInActionRow(rowWidth: exactly - 1, leadingWidth: leading, trailingWidth: trailing))
    }

    @Test func aWideLabelMovesTheScrollerToItsOwnLine() {
        let leading: CGFloat = 2 * 44 + 8
        let trailing: CGFloat = 2 * 44 + 8
        let wide = Row.estimatedChipWidth(labelLength: 17)
        #expect(wide > 120)
        #expect(Row.fitsInActionRow(rowWidth: 370, leadingWidth: leading, trailingWidth: trailing))
        #expect(!Row.fitsInActionRow(rowWidth: 370, leadingWidth: leading, trailingWidth: trailing, widestChipWidth: wide))
        #expect(Row.fitsInActionRow(rowWidth: 600, leadingWidth: leading, trailingWidth: trailing, widestChipWidth: wide))
        #expect(Row.estimatedChipWidth(labelLength: 2) == Row.minimumChipWidth)
        #expect(Row.estimatedChipWidth(labelLength: -1) == Row.minimumChipWidth)
    }

    @Test func chipsAreAvailableWhenNothingHoldsThem() {
        #expect(Row.unavailable(.init()) == nil)
    }

    @Test func eachConditionDimsTheChipsWithItsOwnReason() {
        #expect(Row.unavailable(.init(hasKeyPath: false)) == .noKeyPath)
        #expect(Row.unavailable(.init(isConnectionAvailable: false)) == .notConnected)
        #expect(Row.unavailable(.init(isConnectionRecovering: true)) == .reconnecting)
        #expect(Row.unavailable(.init(isMessageSending: true)) == .messageSending)
        #expect(Row.unavailable(.init(isChangingSetting: true)) == .settingChanging)
        #expect(Row.unavailable(.init(isStopping: true)) == .stopping)
        #expect(Row.unavailable(.init(isCommandMode: true)) == .commandMode)
    }

    @Test func noKeyPathIsReportedBeforeAnythingElse() {
        let everything = Row.Conditions(
            hasKeyPath: false, isConnectionAvailable: false, isConnectionRecovering: true, isMessageSending: true,
            isChangingSetting: true, isStopping: true, isCommandMode: true)
        #expect(Row.unavailable(everything) == .noKeyPath)
        var withPath = everything
        withPath.hasKeyPath = true
        #expect(Row.unavailable(withPath) == .reconnecting)
        withPath.isConnectionRecovering = false
        #expect(Row.unavailable(withPath) == .notConnected)
    }

    @Test func aSendingMessageHoldsTheKeysThatCouldLandInIt() {
        #expect(Row.unavailable(.init(isMessageSending: true, isStopping: true)) == .messageSending)
    }

    @Test func inTheSingleRowLayoutTheScrollerTakesAtMostFortyPercentButOneChip() {
        #expect(Row.singleRowCap(rowWidth: 0) == nil)
        #expect(Row.singleRowCap(rowWidth: 500) == 200)
        #expect(Row.singleRowCap(rowWidth: 50) == Row.minimumChipWidth)
        #expect(Row.singleRowCap(rowWidth: 1000) == 400)
    }

    @Test func aRowTooNarrowForTheEditorLeavesTheScrollerOut() {
        #expect(Row.singleRowFits(rowWidth: 0))
        #expect(Row.singleRowFits(rowWidth: 568 - 24))
        #expect(Row.singleRowFits(rowWidth: Row.minimumSingleRowWidth))
        #expect(!Row.singleRowFits(rowWidth: Row.minimumSingleRowWidth - 1))
        #expect(!Row.singleRowFits(rowWidth: 280))
    }

    @Test func theScrollerIsAsWideAsItsChipsUpToTheCap() {
        #expect(Row.scrollerMaxWidth(contentWidth: 0, cap: nil) == nil)
        #expect(Row.scrollerMaxWidth(contentWidth: 0, cap: 200) == 200)
        #expect(Row.scrollerMaxWidth(contentWidth: 120, cap: nil) == 120)
        #expect(Row.scrollerMaxWidth(contentWidth: 120, cap: 200) == 120)
        #expect(Row.scrollerMaxWidth(contentWidth: 320, cap: 200) == 200)
    }

    @Test func anEdgeFadesInOverTwelvePointsAndNeverPastFull() {
        #expect(Row.fadeStrength(distanceToEdge: 0) == 0)
        #expect(Row.fadeStrength(distanceToEdge: -5) == 0)
        #expect(Row.fadeStrength(distanceToEdge: 6) == 0.5)
        #expect(Row.fadeStrength(distanceToEdge: 12) == 1)
        #expect(Row.fadeStrength(distanceToEdge: 400) == 1)
    }
}
