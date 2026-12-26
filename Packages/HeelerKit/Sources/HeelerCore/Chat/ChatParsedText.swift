import os

package final class ChatParsedText<Value: Sendable>: Sendable, Equatable {
    package let text: String
    private let storage = OSAllocatedUnfairLock<Value?>(initialState: nil)

    package init(_ text: String) {
        self.text = text
    }

    package func value(_ parse: (String) -> Value) -> Value {
        if let value = storage.withLock({ $0 }) { return value }
        let value = parse(text)
        storage.withLock { $0 = value }
        return value
    }

    package static func == (lhs: ChatParsedText, rhs: ChatParsedText) -> Bool {
        lhs.text == rhs.text
    }
}
