import GhosttyTerminal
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
    @Test(arguments: [false, true])
    func ghosttyResolvesPlainAndExplicitLinksOnRepeatedTaps(mouseReporting: Bool) async throws {
        var viewportText = ""
        var output = Data()
        let frame = CGRect(x: 0, y: 0, width: 440, height: 260)
        let terminal = HeelerTerminalView(
            frame: frame, onSizeChanged: nil,
            onViewportTextChanged: { viewportText = $0 },
            onSend: { output.append($0) }, onScroll: nil, onPaste: nil,
            theme: TerminalThemeSettings().terminalTheme(for: .dark),
            fontSize: 14, fontFamily: nil, clipboard: .system)
        let window = UIWindow(frame: frame)
        window.isHidden = false
        window.addSubview(terminal)
        defer { window.isHidden = true }
        terminal.layoutIfNeeded()
        let plain = "https://example.com/first"
        let explicit = "https://example.org/second"
        let mouseMode = mouseReporting ? "\u{1B}[?1003h\u{1B}[?1006h" : ""
        terminal.receive(Data(
            "\(mouseMode)\(plain)\r\n\u{1B}]8;;\(explicit)\u{1B}\\Label\u{1B}]8;;\u{1B}\\"
                .utf8))
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            terminal.reportViewportText()
            if terminal.viewportRows != nil, viewportText.contains(plain),
               viewportText.contains("Label"), terminal.isMouseCaptured == mouseReporting {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(terminal.viewportRows != nil)
        try #require(viewportText.contains(plain))
        try #require(viewportText.contains("Label"))
        try #require(terminal.isMouseCaptured == mouseReporting)

        let grid = terminal.gridPointMapper
        let first = CGPoint(x: grid.gridOrigin.x + grid.cellSize.width * 1.5,
                            y: grid.gridOrigin.y + grid.cellSize.height * 0.5)
        let second = CGPoint(x: first.x, y: first.y + grid.cellSize.height)
        let miss = CGPoint(x: first.x, y: second.y + grid.cellSize.height)
        #expect(terminal.webLink(at: first) == plain)
        #expect(terminal.webLink(at: first) == plain)
        #expect(terminal.webLink(at: second) == explicit)
        #expect(terminal.webLink(at: second) == explicit)
        #expect(terminal.webLink(at: miss) == nil)
        #expect(terminal.webLink(at: CGPoint(x: 0, y: first.y)) == nil)

        // Follow every probe with real pointer movement. Any-motion mode
        // exposes leaked probes as extra events and a lost restore as none.
        terminal.sendMousePos(x: miss.x, y: miss.y)
        if mouseReporting {
            let deadline = clock.now.advanced(by: .seconds(2))
            while output.isEmpty, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        #expect(String(decoding: output, as: UTF8.self) == (
            mouseReporting ? "\u{1B}[<35;2;3M" : ""))
    }
}
