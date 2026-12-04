import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

/// The terminal view's bytes for Direct Input and the tools keyboard, read
/// back into tmux key names and text (ADR 0045). The view encodes each key the
/// way Ghostty does for its current keyboard mode, which `TerminalKeyEncoder`
/// mirrors; whichever mode that is, the same key reads as the same name.
struct TmuxKeyReaderTests {
    private static func key(_ name: String, extended: Bool = false) -> TmuxInput {
        .key(TmuxKey(name: name, isExtended: extended))
    }

    private static func text(_ text: String) -> TmuxInput { .text(text) }

    /// The view's keyboard modes: none asked for, kitty's disambiguation
    /// alone, and every kitty flag (events, alternates, all keys, text).
    private static let modes = ["legacy": "", "kitty": "\u{1B}[>1u", "kitty all": "\u{1B}[>31u"]

    /// A key in `TerminalKeyEncoder`'s grammar, the tmux input it reads as,
    /// and what it reads as where a mode's bytes say less.
    private static let keys: [(spec: String, reads: TmuxInput, except: [String: TmuxInput])] = [
        ("a", text("a"), [:]),
        ("shift+a", text("A"), [:]),
        ("1", text("1"), [:]),
        ("shift+1", text("!"), [:]),
        ("space", text(" "), [:]),
        ("enter", key("Enter"), [:]),
        ("tab", key("Tab"), [:]),
        ("shift+tab", key("BTab"), [:]),
        ("esc", key("Escape"), [:]),
        ("backspace", key("BSpace"), [:]),
        ("up", key("Up"), [:]),
        ("down", key("Down"), [:]),
        ("left", key("Left"), [:]),
        ("right", key("Right"), [:]),
        ("home", key("Home"), [:]),
        ("end", key("End"), [:]),
        ("pageup", key("PPage"), [:]),
        ("pagedown", key("NPage"), [:]),
        ("insert", key("IC"), [:]),
        ("delete", key("DC"), [:]),
        ("f1", key("F1"), [:]),
        ("f2", key("F2"), [:]),
        ("f3", key("F3"), [:]),
        ("f4", key("F4"), [:]),
        ("f5", key("F5"), [:]),
        ("f10", key("F10"), [:]),
        ("f12", key("F12"), [:]),
        ("shift+up", key("S-Up"), [:]),
        ("ctrl+left", key("C-Left"), [:]),
        ("alt+right", key("M-Right"), [:]),
        ("ctrl+shift+right", key("C-S-Right"), [:]),
        ("shift+home", key("S-Home"), [:]),
        ("ctrl+end", key("C-End"), [:]),
        ("shift+f5", key("S-F5"), [:]),
        ("ctrl+f3", key("C-F3"), [:]),
        ("alt+f1", key("M-F1"), [:]),
        ("ctrl+delete", key("C-DC"), [:]),
        ("ctrl+a", key("C-a"), [:]),
        ("ctrl+c", key("C-c"), [:]),
        ("ctrl+j", key("C-j"), [:]),
        ("ctrl+z", key("C-z"), [:]),
        ("ctrl+space", key("C-Space"), [:]),
        ("ctrl+backslash", key(#"C-\"#), [:]),
        ("ctrl+]", key("C-]"), [:]),
        ("ctrl+shift+6", key("C-^"), [:]),
        // A desktop terminal sends these as NUL, ESC and DEL.
        ("ctrl+shift+2", key("C-Space"), [:]),
        ("ctrl+[", key("Escape"), [:]),
        ("ctrl+alt+[", key("M-Escape"), [:]),
        ("ctrl+shift+/", key("BSpace"), [:]),
        ("ctrl+/", key("C-/"), ["legacy": key("C-_")]),
        ("alt+a", key("M-a"), [:]),
        ("alt+shift+a", key("M-A"), [:]),
        ("alt+1", key("M-1"), [:]),
        ("alt+.", key("M-."), [:]),
        ("alt+space", key("M-Space"), [:]),
        ("ctrl+alt+a", key("C-M-a"), [:]),
        ("alt+enter", key("M-Enter"), [:]),
        ("alt+tab", key("M-Tab"), [:]),
        ("alt+backspace", key("M-BSpace"), [:]),
        ("alt+esc", key("M-Escape"), [:]),
        // No legacy encoding: tmux encodes these only in an extended mode.
        ("shift+enter", key("S-Enter", extended: true), [:]),
        ("ctrl+enter", key("C-Enter", extended: true), [:]),
        ("ctrl+shift+enter", key("C-S-Enter", extended: true), [:]),
        ("shift+space", key("S-Space", extended: true), ["legacy": text(" "), "kitty": text(" ")]),
        ("ctrl+tab", key("C-Tab", extended: true), [:]),
        ("ctrl+shift+tab", key("C-BTab", extended: true), [:]),
        ("ctrl+backspace", key("C-BSpace", extended: true), ["legacy": key("C-h")]),
        ("ctrl+shift+a", key("C-S-A", extended: true), [:]),
        ("ctrl+shift+v", key("C-S-V", extended: true), [:]),
        ("ctrl+alt+shift+a", key("C-M-S-A", extended: true), [:]),
        ("ctrl+1", key("C-1", extended: true), ["legacy": text("1")]),
        ("ctrl+.", key("C-.", extended: true), [:]),
        ("ctrl+,", key("C-,", extended: true), [:]),
        ("shift+esc", key("S-Escape", extended: true), [:]),
    ]

    @Test(arguments: modes.keys.sorted())
    func eachKeyReadsAsOneNameInEveryKeyboardMode(_ mode: String) throws {
        var modes = TerminalModeTracker()
        modes.receive(Data((Self.modes[mode] ?? "").utf8))
        for (spec, reads, except) in Self.keys {
            let bytes = try #require(TerminalKeyEncoder.encode(spec, modes: modes), "\(spec)")
            #expect(TmuxKeyReader.read(bytes) == [except[mode] ?? reads], "\(spec) in \(mode)")
        }
    }

    @Test func cursorKeysReadAlikeInApplicationMode() {
        #expect(TmuxKeyReader.read(Data("\u{1B}OA\u{1B}OD\u{1B}OH\u{1B}OF".utf8))
            == ["Up", "Left", "Home", "End"].map { Self.key($0) })
    }

    /// xterm's modifyOtherKeys form, which Ghostty also writes for a key with
    /// no legacy encoding.
    @Test func modifyOtherKeysReadsAsTheKey() {
        let cases: [(String, TmuxInput)] = [
            ("\u{1B}[27;2;13~", Self.key("S-Enter", extended: true)),
            ("\u{1B}[27;6;9~", Self.key("C-BTab", extended: true)),
            ("\u{1B}[27;2;9~", Self.key("BTab")),
            ("\u{1B}[27;6;65~", Self.key("C-S-A", extended: true)),
            ("\u{1B}[27;5;97~", Self.key("C-a")),
            ("\u{1B}[27;3;97~", Self.key("M-a")),
            ("\u{1B}[27;5;47~", Self.key("C-/")),
            ("\u{1B}[27;2;32~", Self.key("S-Space", extended: true)),
            ("\u{1B}[27;5;32~", Self.key("C-Space")),
            ("\u{1B}[27;5;64~", Self.key("C-Space")),
            ("\u{1B}[27;5;91~", Self.key("Escape")),
            ("\u{1B}[27;5;93~", Self.key("C-]")),
            ("\u{1B}[27;5;63~", Self.key("BSpace")),
            ("\u{1B}[27;3;127~", Self.key("M-BSpace")),
        ]
        for (bytes, reads) in cases {
            #expect(TmuxKeyReader.read(Data(bytes.utf8)) == [reads], "\(bytes.debugDescription)")
        }
    }

    @Test func controlBytesReadAsControlKeys() {
        let cases: [(UInt8, String)] = [
            (0x00, "C-Space"), (0x01, "C-a"), (0x08, "C-h"), (0x09, "Tab"), (0x0A, "C-j"), (0x0D, "Enter"),
            (0x1A, "C-z"), (0x1C, #"C-\"#), (0x1D, "C-]"), (0x1E, "C-^"), (0x1F, "C-_"), (0x7F, "BSpace"),
        ]
        for (byte, name) in cases {
            #expect(TmuxKeyReader.read(Data([byte])) == [Self.key(name)], "\(byte)")
        }
    }

    @Test func textIsReadInRunsAndNeverHoldsAControlCharacter() {
        #expect(
            TmuxKeyReader.read(Data("ls -la\r中文 👍🏽\u{1B}[Aok".utf8))
                == [Self.text("ls -la"), Self.key("Enter"), Self.text("中文 👍🏽"), Self.key("Up"), Self.text("ok")])
        #expect(TmuxKeyReader.read(Data("a\tb\nc".utf8))
            == [Self.text("a"), Self.key("Tab"), Self.text("b"), Self.key("C-j"), Self.text("c")])
        #expect(TmuxKeyReader.read(Data("a\u{85}b".utf8)) == [Self.text("ab")])
        #expect(TmuxKeyReader.read(Data([0x61, 0xFF, 0x62])) == [Self.text("ab")])
    }

    @Test func aBracketedPasteIsOnePaste() {
        #expect(
            TmuxKeyReader.read(Data("x\u{1B}[200~line one\nline \"two\"\r\n\u{1B}[201~\r".utf8))
                == [Self.text("x"), .paste("line one\nline \"two\"\r\n"), Self.key("Enter")])
        #expect(TmuxKeyReader.read(Data("\u{1B}[200~unended".utf8)) == [.paste("unended")])
    }

    /// The view answers a program's queries; tmux answered the program
    /// itself, and none of these is a key.
    @Test func whatIsNotAKeyIsDropped() {
        let reports = [
            "\u{1B}[12;5R", "\u{1B}[?62;22c", "\u{1B}[>1;10;0c", "\u{1B}[?1u", "\u{1B}[?2004;1$y",
            "\u{1B}]11;rgb:0000/0000/0000\u{1B}\\", "\u{1B}]10;rgb:ffff/ffff/ffff\u{07}", "\u{1B}P1+r\u{1B}\\",
            "\u{1B}[57441;2u", "\u{1B}[97;9u", "\u{1B}[97;1:3u",
        ]
        for report in reports {
            #expect(TmuxKeyReader.read(Data(report.utf8)) == [], "\(report.debugDescription)")
        }
        #expect(
            TmuxKeyReader.read(Data("a\u{1B}[I\u{1B}[<65;1;1Mb".utf8))
                == [
                    Self.text("a"),
                    .reports([
                        TmuxReport(bytes: Array("\u{1B}[I".utf8)), TmuxReport(bytes: Array("\u{1B}[<65;1;1M".utf8)),
                    ]),
                    Self.text("b"),
                ])
    }

    /// Escape followed by what starts no sequence is Alt with that key.
    @Test func escapeBeforeAnotherKeyIsAlt() {
        #expect(TmuxKeyReader.read(Data("\u{1B}".utf8)) == [Self.key("Escape")])
        #expect(TmuxKeyReader.read(Data("\u{1B}[".utf8)) == [Self.key("M-[")])
        #expect(TmuxKeyReader.read(Data("\u{1B}O".utf8)) == [Self.key("M-O")])
        #expect(TmuxKeyReader.read(Data("\u{1B}]".utf8)) == [Self.key("M-]")])
        #expect(TmuxKeyReader.read(Data("\u{1B}é".utf8)) == [Self.key("M-é")])
        #expect(TmuxKeyReader.read(Data("\u{1B}\u{1B}[A".utf8)) == [Self.key("M-Up")])
    }
}

/// The view's writes read one after another: a bracketed paste goes on
/// across them, and so do a paste's start marker and a character cut short.
struct TmuxInputStreamTests {
    private static let pasted = Data("\u{1B}[200~line one\nline \"two\" 中\u{1B}[201~\r".utf8)
    private static let read: [TmuxInput] = [.paste("line one\nline \"two\" 中"), .key(TmuxKey(name: "Enter", isExtended: false))]

    /// Reads `parts` as writes; another is queued behind each but the last
    /// when `queued`.
    private func read(_ parts: [Data], queued: Bool, into stream: inout TmuxInputStream) -> [TmuxInput] {
        var inputs: [TmuxInput] = []
        for (index, part) in parts.enumerated() {
            TmuxKeyReader.append(stream.read(part, moreQueued: queued && index < parts.count - 1), to: &inputs)
        }
        return inputs
    }

    private func read(_ parts: [Data], queued: Bool) -> [TmuxInput] {
        var stream = TmuxInputStream()
        return read(parts, queued: queued, into: &stream)
    }

    /// Cut at every byte: inside the start marker, in the text, inside a
    /// character, and inside the end marker.
    @Test func aPasteCutAnywhereIsOnePaste() {
        let bytes = Self.pasted
        for cut in 1..<bytes.count {
            let parts = [Data(bytes.prefix(cut)), Data(bytes.dropFirst(cut))]
            #expect(read(parts, queued: true) == Self.read, "cut at \(cut)")
        }
    }

    @Test func aPasteCutTwiceAnywhereIsOnePaste() {
        let bytes = Self.pasted
        for first in 1..<bytes.count {
            for second in (first + 1)..<bytes.count {
                let parts = [
                    Data(bytes.prefix(first)), Data(bytes.prefix(second).dropFirst(first)), Data(bytes.dropFirst(second)),
                ]
                #expect(read(parts, queued: true) == Self.read, "cut at \(first) and \(second)")
            }
        }
    }

    /// `ESC [ 2` and more of the start marker are no key, so they wait even
    /// with nothing queued; the rest of the paste comes whenever it comes.
    @Test func aPasteCutAfterItsStartMarkerBeganWaitsForTheRest() {
        let bytes = Self.pasted
        for cut in 3..<bytes.count {
            let parts = [Data(bytes.prefix(cut)), Data(bytes.dropFirst(cut))]
            #expect(read(parts, queued: false) == Self.read, "cut at \(cut)")
        }
    }

    /// `ESC` and `ESC [` are keys: they wait only while another write is
    /// queued, and join it only when it goes on with a paste.
    @Test func escapeAtTheEndOfAWriteIsAKeyUnlessAPasteFollows() {
        let escape = TmuxInput.key(TmuxKey(name: "Escape", isExtended: false))
        #expect(read([Data("\u{1B}".utf8)], queued: false) == [escape])
        #expect(read([Data("\u{1B}[".utf8)], queued: false) == [.key(TmuxKey(name: "M-[", isExtended: false))])
        #expect(read([Data("\u{1B}".utf8), Data(":".utf8)], queued: true) == [escape, .text(":")])
        #expect(read([Data("\u{1B}".utf8), Data("\u{1B}".utf8)], queued: true) == [escape, escape])
        #expect(
            read([Data("\u{1B}".utf8), Data("\u{1B}[200~x\u{1B}[201~".utf8)], queued: true) == [escape, .paste("x")])
        #expect(read([Data("ab\u{1B}".utf8), Data("[200~x\u{1B}[201~".utf8)], queued: true) == [.text("ab"), .paste("x")])
    }

    @Test func aCharacterCutShortWaitsForTheRest() {
        let han = Array("中".utf8), accent = Array("é".utf8)
        #expect(read([Data(han.prefix(2)), Data(han.suffix(1))], queued: false) == [.text("中")])
        #expect(read([Data("a".utf8) + Data(han.prefix(1)), Data(han.dropFirst())], queued: false) == [.text("a中")])
        #expect(
            read([Data([0x1B] + accent.prefix(1)), Data(accent.suffix(1))], queued: false)
                == [.key(TmuxKey(name: "M-é", isExtended: false))])
        // What does not go on with the character drops it, as invalid UTF-8.
        #expect(read([Data(han.prefix(2)), Data("b".utf8)], queued: false) == [.text("b")])
    }

    /// Past the limit, what arrived is pasted at a character boundary and the
    /// rest goes on; nothing is lost and no character is split.
    @Test func aPasteOverTheLimitGoesInPartsWholeCharacters() {
        let body = "aé中bcdefg👍🏽hijklmnop中q"
        var stream = TmuxInputStream(pasteLimit: 8)
        let bytes = Array(("\u{1B}[200~" + body + "\u{1B}[201~x").utf8)
        let inputs = read(bytes.map { Data([$0]) }, queued: true, into: &stream)
        var pastes: [String] = []
        for input in inputs {
            if case .paste(let text) = input { pastes.append(text) }
        }
        #expect(pastes.count > 1)
        #expect(pastes.joined() == body)
        #expect(pastes.allSatisfy { $0.utf8.count <= 8 && !$0.contains("\u{FFFD}") })
        #expect(inputs.last == .text("x"))
    }

    @Test func anOpenPasteEndsWithWhatArrived() {
        var stream = TmuxInputStream()
        #expect(stream.read(Data("\u{1B}[200~half".utf8), moreQueued: false) == [])
        #expect(stream.end() == [.paste("half")])
    }
}
