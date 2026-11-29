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
    @Test func onlyActualChordsSuppressLinkActivation() {
        #expect(TerminalLinkTapRecognizer.isUnmodified([]))
        #expect(TerminalLinkTapRecognizer.isUnmodified([.alphaShift, .numericPad]))
        for modifier: UIKeyModifierFlags in [.shift, .control, .alternate, .command] {
            #expect(!TerminalLinkTapRecognizer.isUnmodified([modifier, .alphaShift]))
        }
    }

    enum MouseReporting: CaseIterable {
        case disabled, cell, pixel, remoteShift

        var mode: String {
            switch self {
            case .disabled: ""
            case .cell: "\u{1B}[?1003h\u{1B}[?1006h"
            case .pixel: "\u{1B}[?1003h\u{1B}[?1016h"
            case .remoteShift: "\u{1B}[?1003h\u{1B}[?1006h\u{1B}[>1s"
            }
        }
    }

    @MainActor
    @Test(arguments: MouseReporting.allCases)
    func ghosttyResolvesPlainAndExplicitLinksOnRepeatedTaps(mouseReporting: MouseReporting) async throws {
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
        terminal.receive(Data(
            "\(mouseReporting.mode)\(plain)\r\n\u{1B}]8;;\(explicit)\u{1B}\\Label\u{1B}]8;;\u{1B}\\"
                .utf8))
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while clock.now < deadline {
            terminal.reportViewportText()
            if terminal.viewportRows != nil, viewportText.contains(plain),
               viewportText.contains("Label"), terminal.isMouseCaptured == (mouseReporting != .disabled) {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(terminal.viewportRows != nil)
        try #require(viewportText.contains(plain))
        try #require(viewportText.contains("Label"))
        try #require(terminal.isMouseCaptured == (mouseReporting != .disabled))

        let grid = terminal.gridPointMapper
        let first = CGPoint(x: grid.gridOrigin.x + grid.cellSize.width * 1.5,
                            y: grid.gridOrigin.y + grid.cellSize.height * 0.5)
        let second = CGPoint(x: first.x, y: first.y + grid.cellSize.height)
        let miss = CGPoint(x: first.x, y: second.y + grid.cellSize.height)
        let expectedPlain = mouseReporting == .remoteShift ? nil : plain
        let expectedExplicit = mouseReporting == .remoteShift ? nil : explicit
        #expect(terminal.webLink(at: first) == expectedPlain)
        #expect(terminal.webLink(at: first) == expectedPlain)
        #expect(terminal.webLink(at: second) == expectedExplicit)
        #expect(terminal.webLink(at: second) == expectedExplicit)
        #expect(terminal.webLink(at: miss) == nil)
        #expect(terminal.webLink(at: CGPoint(x: 0, y: first.y)) == nil)

        // Hover, probe a stationary click (link and miss), then move once.
        // Pixel mode reports every real move and exposes stray probe events.
        terminal.sendMousePos(x: first.x, y: first.y)
        #expect(terminal.webLink(at: first, isPointer: true) == expectedPlain)
        terminal.sendMousePos(x: first.x, y: first.y)
        terminal.sendMousePos(x: miss.x, y: miss.y)
        #expect(terminal.webLink(at: miss, isPointer: true) == nil)
        terminal.sendMousePos(x: miss.x, y: miss.y)

        if mouseReporting != .disabled {
            let deadline = clock.now.advanced(by: .seconds(2))
            while output.filter({ $0 == UInt8(ascii: "M") }).count < 2, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let events = String(decoding: output, as: UTF8.self).split(separator: "M")
        switch mouseReporting {
        case .disabled:
            #expect(events.isEmpty)
        case .cell, .remoteShift:
            #expect(events == ["\u{1B}[<35;2;1", "\u{1B}[<35;2;3"])
        case .pixel:
            #expect(events.count == 2)
            #expect(events.allSatisfy { $0.hasPrefix("\u{1B}[<35;") })

            // A native finger click can move Ghostty's cursor while the
            // hardware pointer remains parked. The next ordinary click must
            // still report the actual return to the pointer location.
            output.removeAll()
            terminal.sendMousePos(x: first.x, y: first.y)
            terminal.noteNativePointerPosition(first, modifiers: [])
            #expect(terminal.webLink(at: miss, isPointer: true) == nil)
            terminal.sendMousePos(x: miss.x, y: miss.y)
            let deadline = clock.now.advanced(by: .seconds(2))
            while output.filter({ $0 == UInt8(ascii: "M") }).count < 2, clock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(String(decoding: output, as: UTF8.self).split(separator: "M").count == 2)

            // Buffered clicks retain real sub-cell movement while the
            // button is held, including motion on the final release event.
            output.removeAll()
            let movement = CGPoint(x: first.x + 1, y: first.y)
            let release = CGPoint(x: first.x + 2, y: first.y)
            terminal.forwardCapturedPointerClick(TerminalPointerClick(
                press: first, moves: [movement, movement], release: release))
            let replayDeadline = clock.now.advanced(by: .seconds(2))
            while output.last != UInt8(ascii: "m"), clock.now < replayDeadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let replay = String(decoding: output, as: UTF8.self).split(separator: "\u{1B}")
            try #require(replay.count == 4)
            #expect(replay[0].hasPrefix("[<0;") && replay[0].hasSuffix("M"))
            #expect(replay[1].hasPrefix("[<32;") && replay[1].hasSuffix("M"))
            #expect(replay[2].hasPrefix("[<32;") && replay[2].hasSuffix("M"))
            #expect(replay[3].hasPrefix("[<0;") && replay[3].hasSuffix("m"))
        }
    }
}
