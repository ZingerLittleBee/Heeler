import Foundation

package enum TerminalFunctionKey: Int, CaseIterable, Hashable {
    case f1 = 1, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12

    package var title: String { "F\(rawValue)" }
}

package enum AgentQuickKey: Hashable {
    case escape
    case tab
    case shiftTab
    case shiftEnter
    case left
    case up
    case down
    case right
    case enter
    case backspace
    case home
    case end
    case insert
    case forwardDelete
    case function(TerminalFunctionKey)
    case character(Character)
    case pageUp
    case pageDown

    package var title: String? {
        switch self {
        case .escape: "Esc"
        case .tab: "Tab"
        case .shiftTab: "⇧Tab"
        case .shiftEnter: "⇧Enter"
        case .enter: "Enter"
        case .backspace: String(localized: "Backspace")
        case .home: "Home"
        case .end: "End"
        case .insert: "Insert"
        case .forwardDelete: String(localized: "Forward Delete")
        case .function(let key): key.title
        case .character(let character): character == " " ? String(localized: "Space") : String(character)
        case .pageUp: "PgUp"
        case .pageDown: "PgDn"
        case .left, .up, .down, .right: nil
        }
    }

    package var systemImageName: String? {
        switch self {
        case .left: "arrow.left"
        case .up: "arrow.up"
        case .down: "arrow.down"
        case .right: "arrow.right"
        default: nil
        }
    }

    package var accessibilityLabel: String {
        switch self {
        case .escape: String(localized: "Escape")
        case .tab: String(localized: "Tab key", defaultValue: "Tab", comment: "VoiceOver label of the Tab key")
        case .shiftTab: String(localized: "Shift Tab")
        case .shiftEnter: String(localized: "Shift Enter")
        case .left: String(localized: "Left Arrow")
        case .up: String(localized: "Up Arrow")
        case .down: String(localized: "Down Arrow")
        case .right: String(localized: "Right Arrow")
        case .enter: String(localized: "Enter")
        case .backspace: String(localized: "Backspace")
        case .home: String(localized: "Home key", defaultValue: "Home", comment: "VoiceOver label of the Home key")
        case .end: String(localized: "End key", defaultValue: "End", comment: "VoiceOver label of the End key")
        case .insert: String(localized: "Insert key", defaultValue: "Insert", comment: "VoiceOver label of the Insert key")
        case .forwardDelete: String(localized: "Forward Delete")
        case .function(let key): key.title
        case .character(let character): character == " " ? String(localized: "Space") : String(character)
        case .pageUp: String(localized: "Page Up")
        case .pageDown: String(localized: "Page Down")
        }
    }
}
