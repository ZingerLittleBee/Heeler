import Testing
import UIKit
@testable import Heeler

@Suite("Terminal links")
struct TerminalLinkTests {
    @Test func onlyOrdinaryWebLinksOpen() {
        #expect(TerminalLinkPolicy.url(for: "https://example.com/a")?.host == "example.com")
        #expect(TerminalLinkPolicy.url(for: "http://127.0.0.1:8899/health")?.host == "127.0.0.1")
        #expect(TerminalLinkPolicy.url(for: "HTTPS://example.com/A")?.host == "example.com")
        #expect(TerminalLinkPolicy.url(for: "https://example.com/a;b")?.absoluteString == "https://example.com/a;b")
        #expect(TerminalLinkPolicy.url(for: "javascript:alert(1)") == nil)
        #expect(TerminalLinkPolicy.url(for: "file:///etc/passwd") == nil)
        #expect(TerminalLinkPolicy.url(for: "heeler://agent") == nil)
        #expect(TerminalLinkPolicy.url(for: "https://") == nil)
    }

    @MainActor
    @Test func onlyActualChordsSuppressLinkActivation() {
        #expect(TerminalLinkTapRecognizer.isUnmodified([]))
        #expect(TerminalLinkTapRecognizer.isUnmodified([.alphaShift, .numericPad]))
        for modifier: UIKeyModifierFlags in [.shift, .control, .alternate, .command] {
            #expect(!TerminalLinkTapRecognizer.isUnmodified([modifier, .alphaShift]))
        }
    }
}
