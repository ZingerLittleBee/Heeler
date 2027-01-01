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

@Suite("Input shortcut strip presentation")
struct InputShortcutStripPresentationTests {
    @Test func theStripScrollsTheKeysAndPinsEnterAndMore() {
        let presentation = InputShortcutStripPresentation()
        #expect(presentation.leadingItems == [
            .key(.escape), .key(.tab), .key(.shiftTab),
            .key(.up), .key(.down), .key(.left), .key(.right),
            .key(.backspace), .key(.shiftEnter), .paste,
        ])
        #expect(presentation.trailingItems == [.key(.enter), .more])
    }

    @Test func theShellTerminalStripDropsPasteAndMoreAndPinsEnter() {
        let presentation = InputShortcutStripPresentation(surface: .shellTerminal)
        #expect(presentation.leadingItems == [
            .key(.escape), .key(.tab), .key(.shiftTab),
            .key(.up), .key(.down), .key(.left), .key(.right),
            .key(.backspace), .key(.shiftEnter),
        ])
        #expect(presentation.trailingItems == [.key(.enter)])
    }

    @Test func theKeyboardIconsFollowTheKeyboardAndSwapGlyphsWhenKeysShow() {
        let textKeyboard = TerminalKeyboardStripPresentation(
            isKeyboardUp: true, isToolsKeyboardPresented: false, offersKeyboardSwitch: true)
        #expect(textKeyboard.showsKeyboardSwitch)
        #expect(textKeyboard.keyboardSwitchSymbol == "wrench.and.screwdriver")
        #expect(textKeyboard.keyboardToggleSymbol == "keyboard.chevron.compact.down")

        let keysKeyboard = TerminalKeyboardStripPresentation(
            isKeyboardUp: true, isToolsKeyboardPresented: true, offersKeyboardSwitch: true)
        #expect(keysKeyboard.showsKeyboardSwitch)
        #expect(keysKeyboard.keyboardSwitchSymbol == "keyboard")

        let keyboardDown = TerminalKeyboardStripPresentation(
            isKeyboardUp: false, isToolsKeyboardPresented: false, offersKeyboardSwitch: true)
        #expect(!keyboardDown.showsKeyboardSwitch)
        #expect(keyboardDown.keyboardToggleSymbol == "keyboard")

        let noSwitch = TerminalKeyboardStripPresentation(
            isKeyboardUp: true, isToolsKeyboardPresented: false, offersKeyboardSwitch: false)
        #expect(!noSwitch.showsKeyboardSwitch)
    }
}
