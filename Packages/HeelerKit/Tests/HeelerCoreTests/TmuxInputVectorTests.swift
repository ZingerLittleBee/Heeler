import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

/// The 2026-11-10 input measurements on tmux 3.3a and 3.7b (ADR 0045's
/// Evidence), from `plugin/test-vectors/tmux-input-v1.json`: what Heeler sends
/// for each key and text, and what the Pane's program read for it, per
/// version, `extended-keys` setting and program keyboard mode.
struct TmuxInputVectorTests {
    private let vector: TmuxInputVectorFile

    init() throws {
        vector = try TmuxInputVectorFile.load()
    }

    private static func expected(_ key: TmuxInputVectorFile.Key) -> TmuxInput? {
        if let text = key.text { return .text(text) }
        guard let name = key.key else { return nil }
        return .key(TmuxKey(name: name, isExtended: key.extended ?? false))
    }

    /// The same key in kitty's CSI u form, for one in xterm's
    /// modifyOtherKeys form.
    private static func csiU(_ desktop: Data) -> Data? {
        let text = String(decoding: desktop, as: UTF8.self)
        guard text.hasPrefix("\u{1B}[27;"), text.hasSuffix("~") else { return nil }
        let fields = text.dropFirst(5).dropLast().split(separator: ";")
        guard fields.count == 2 else { return nil }
        return Data("\u{1B}[\(fields[1]);\(fields[0])u".utf8)
    }

    /// A desktop terminal's bytes for a key, legacy or modifyOtherKeys, and
    /// their CSI u form read as the name Heeler sends.
    @Test func eachKeyReadsAsHeelersName() throws {
        for key in vector.keys {
            let expected = try #require(Self.expected(key), "\(key.name)")
            let desktop = TmuxInputVectorFile.bytes(key.desktop)
            #expect(TmuxKeyReader.read(desktop) == [expected], "\(key.name)")
            if let csiU = Self.csiU(desktop) {
                #expect(TmuxKeyReader.read(csiU) == [expected], "\(key.name) as CSI u")
            }
            for alternate in key.alternates ?? [] {
                #expect(TmuxKeyReader.read(TmuxInputVectorFile.bytes(alternate)) == [expected], "\(key.name) as \(alternate)")
            }
        }
    }

    /// Where Heeler sends a key, the program reads what a desktop terminal's
    /// key gives it: `C-BTab` and `C-S-A` where `C-S-Tab` and `C-S-a` would
    /// differ, and a key with no legacy encoding only in an extended mode.
    @Test func whatHeelerSendsReachesTheProgramAsTheDesktopsKeyDoes() throws {
        for run in vector.runs {
            let label = "\(run.version) \(run.extendedKeys) \(run.extendedKeysFormat ?? "-") \(run.program)"
            for key in vector.keys {
                guard case .key(let tmuxKey) = try #require(Self.expected(key)) else {
                    #expect(run.heelerRead[key.name] == nil, "\(key.name) in \(label)")
                    continue
                }
                if tmuxKey.isSent(whilePaneKeyModeReads: run.paneKeyMode) {
                    #expect(
                        run.heelerRead[key.name] == nil,
                        "\(tmuxKey.name) in \(label) read \(run.heelerRead[key.name] ?? "") for \(run.read[key.name] ?? "")")
                }
            }
        }
    }

    @Test func extendedKeysGoOnlyInAnExtendedMode() {
        let extended = TmuxKey(name: "S-Enter", isExtended: true)
        #expect(extended.isSent(whilePaneKeyModeReads: "Ext 1"))
        #expect(extended.isSent(whilePaneKeyModeReads: "Ext 2\n"))
        #expect(!extended.isSent(whilePaneKeyModeReads: "VT10x"))
        #expect(!extended.isSent(whilePaneKeyModeReads: ""))
        #expect(TmuxKey(name: "Enter", isExtended: false).isSent(whilePaneKeyModeReads: ""))
    }

    /// Heeler's quoting is the one the measurements sent.
    @Test func textIsQuotedAsMeasured() {
        for text in vector.texts + vector.pasteTexts {
            #expect(TmuxArgument.quoted(text.text) == text.argument, "\(text.name)")
        }
    }

    /// A one-shot command's argv word arrives as Heeler meant it: tmux took an
    /// unescaped trailing `;` as the end of the command.
    @Test func aOneShotArgumentArrivesAsTheText() throws {
        for version in ["3.3a", "3.7b"] {
            let cases = vector.oneShot.filter { $0.version == version }
            for text in ["abc ;", #"abc \;"#, "a;b", #""q" $HOME ~ #{pane_id} {x}"#] {
                let argument = TmuxArgument.oneShot(text)
                let arrival = try #require(cases.first { $0.argument == argument }, "\(text) on \(version)")
                #expect(arrival.received == text, "\(text) on \(version)")
            }
            #expect(cases.contains { $0.argument == "abc ;" && $0.received == "abc " })
        }
    }
}
