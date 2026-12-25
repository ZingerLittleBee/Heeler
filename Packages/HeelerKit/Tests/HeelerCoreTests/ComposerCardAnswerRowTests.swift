import Foundation
import Testing

@testable import HeelerCore

@Suite("Composer buttons on a question card")
struct ComposerCardAnswerRowTests {
    private typealias Row = ComposerCardAnswerRow

    @Test func standardLayoutKeepsTheHostsOrderWithTheMicAtTheTrailingEnd() {
        let row = Row(layout: .standard, offersVoice: true)
        #expect(row.left.map(\.button) == [.add, .commandMode, .links, .sendTo])
        #expect(row.right.map(\.button) == [.voice])
    }

    @Test func onlyTheMicActsAndTheRestAreDimmedWithTheirOwnReason() {
        let row = Row(layout: .standard, offersVoice: true)
        let slots = Dictionary(uniqueKeysWithValues: row.items.map { ($0.button, $0.slot) })
        #expect(slots[.voice] == .voice)
        #expect(slots[.add] == .unavailable(.attachments))
        #expect(slots[.commandMode] == .unavailable(.commandMode))
        #expect(slots[.links] == .unavailable(.links))
        #expect(slots[.sendTo] == .unavailable(.sendTo))
    }

    @Test func modelAndEffortAreDimmedToo() {
        let layout = ComposerButtonLayout(left: [.model, .effort], right: [.voice])
        let row = Row(layout: layout, offersVoice: true)
        #expect(row.left.map(\.slot) == [.unavailable(.notForAnswers), .unavailable(.notForAnswers)])
    }

    @Test func aHostsOwnChoicesAndOrderApply() {
        let layout = ComposerButtonLayout(left: [.sendTo, .add], right: [.links, .voice])
        let row = Row(layout: layout, offersVoice: true)
        #expect(row.left.map(\.button) == [.sendTo, .add])
        #expect(row.right.map(\.button) == [.links, .voice])
    }

    @Test func aHiddenButtonStaysHidden() {
        let layout = ComposerButtonLayout.standard.hiding(.links).hiding(.sendTo)
        let row = Row(layout: layout, offersVoice: true)
        #expect(row.items.map(\.button) == [.add, .commandMode, .voice])
    }

    @Test func aFieldThatTakesNoFreeTextHasNoMicAndNoRow() {
        let row = Row(layout: .standard, offersVoice: false)
        #expect(row.isEmpty)
        #expect(Row.slot(for: .voice, offersVoice: false) == nil)
    }

    @Test func aHostThatHidFromItsLayoutTheMicHasNoRow() {
        let layout = ComposerButtonLayout.standard.hiding(.voice)
        #expect(Row(layout: layout, offersVoice: true).isEmpty)
    }

    @Test func everyComposerButtonIsAccountedFor() {
        for button in ComposerButton.allCases {
            let slot = Row.slot(for: button, offersVoice: true)
            #expect(slot != nil, "\(button) has a place on the card")
            if button != .voice { #expect(slot != .voice) }
        }
    }
}
