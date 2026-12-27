import Foundation
import Testing

import HeelerCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport

@MainActor
@Suite("Shell terminal Composer")
struct ShellComposerTests {
    private static let enter = Data([0x0D])
    private static let bracketedPasteOn = Data("\u{1B}[?2004h".utf8)

    @Test func sendTypesTheLineThenPressesReturn() async throws {
        let (transport, store) = try await liveStore()

        #expect(store.sendLine("ls -la") == .sent)

        try #require(await eventually { await typed(on: transport).count >= 2 })
        #expect(await typed(on: transport) == [Data("ls -la".utf8), Self.enter])
    }

    @Test func aTerminalThatTakesNoInputRefusesAndWritesNothing() async throws {
        let transport = ScriptedTransport()
        let store = makeShellStore { request, handler in
            let session = try await transport.attachTerminal(request)
            try await handler.runEndingSession(session)
        }

        #expect(!store.takesInput)
        #expect(store.sendLine("ls") == .refused(.notReady))
        store.composerDraft.applyEditorDraft("ls", selection: NSRange(location: 2, length: 0))
        #expect(store.sendComposerDraft() == .refused(.notReady))
        #expect(store.composerDraft.text == "ls")
        #expect(await transport.attachInputs.isEmpty)
    }

    @Test func aRefusedSendKeepsTheDraftAndASentOneClearsIt() async throws {
        let (transport, store) = try await liveStore()
        store.composerDraft.applyEditorDraft("one\ntwo", selection: NSRange(location: 7, length: 0))

        #expect(store.sendComposerDraft() == .refused(.multilineWithoutBracketedPaste))
        #expect(store.composerDraft.text == "one\ntwo")

        store.composerDraft.applyEditorDraft("pwd", selection: NSRange(location: 3, length: 0))
        #expect(store.sendComposerDraft() == .sent)
        #expect(store.composerDraft.text.isEmpty)
        try #require(await eventually { await typed(on: transport).count >= 2 })
        #expect(await typed(on: transport) == [Data("pwd".utf8), Self.enter])
    }

    @Test func aMultilineDraftIsFramedAsOnePasteWhenTheProgramAskedForIt() async throws {
        let (transport, store) = try await liveStore(bracketedPaste: true)

        #expect(store.sendLine("for i in 1 2\ndo echo $i\ndone") == .sent)

        try #require(await eventually { await typed(on: transport).count >= 2 })
        let framed = TerminalBracketedPaste.encode("for i in 1 2\ndo echo $i\ndone", bracketed: true)
        #expect(await typed(on: transport) == [framed, Self.enter])
    }

    @Test func aMultilineDraftWithoutBracketedPasteIsRefusedBeforeAnyByteGoes() async throws {
        let (transport, store) = try await liveStore()

        #expect(store.sendLine("rm a\nrm b") == .refused(.multilineWithoutBracketedPaste))

        #expect(await transport.attachInputs.filter(isKeystrokes).isEmpty)
    }

    @Test func carriageReturnsAreLineBreaksNotSubmitBytes() async throws {
        let (transport, store) = try await liveStore(bracketedPaste: true)

        #expect(store.sendLine("a\r\nb\rc") == .sent)

        try #require(await eventually { await typed(on: transport).count >= 2 })
        let framed = TerminalBracketedPaste.encode("a\nb\nc", bracketed: true)
        #expect(await typed(on: transport) == [framed, Self.enter])
    }

    @Test func trailingLineBreaksDoNotSubmitTwice() async throws {
        let (transport, store) = try await liveStore()

        #expect(store.sendLine("ls\n\n") == .sent)

        try #require(await eventually { await typed(on: transport).count >= 2 })
        #expect(await typed(on: transport) == [Data("ls".utf8), Self.enter])
    }

    @Test func blankAndUnsafeLinesAreRefused() async throws {
        let (transport, store) = try await liveStore()

        #expect(store.sendLine("") == .refused(.empty))
        #expect(store.sendLine(" \n\t ") == .refused(.empty))
        #expect(store.sendLine("echo \u{1B}[31mred") == .refused(.unsafeText))
        #expect(store.sendLine("a\u{7}b") == .refused(.unsafeText))

        #expect(await transport.attachInputs.filter(isKeystrokes).isEmpty)
    }

    @Test func returnFollowsTheProgramsKeyboardMode() async throws {
        let (transport, store) = try await liveStore()
        #expect(await transport.emitAttachOutput(Data("\u{1B}[>8u".utf8)))
        try #require(await eventually { store.terminal.modes.kittyKeyboardFlags == 8 })

        #expect(store.sendLine("ls") == .sent)

        try #require(await eventually { await typed(on: transport).count >= 2 })
        #expect(await typed(on: transport) == [Data("ls".utf8), Data("\u{1B}[13u".utf8)])
    }

    @Test func theDraftBelongsToItsTerminalAndKeepsItsSelection() {
        let first = makeShellStore { _, _ in }
        let second = makeShellStore { _, _ in }

        first.composerDraft.applyEditorDraft("git st", selection: NSRange(location: 3, length: 0))

        #expect(first.composerDraft.text == "git st")
        #expect(first.composerDraft.selection == NSRange(location: 3, length: 0))
        #expect(second.composerDraft.text.isEmpty)
    }

    @Test func presentationLocksAtAPasswordPromptAndSendsOnlyAReadyDraft() {
        func presentation(
            password: Bool = false, takesInput: Bool = true, draft: String = "ls",
            returnIsPending: Bool = false
        ) -> ShellComposerPresentation {
            ShellComposerPresentation(
                passwordPromptIsOffered: password, takesInput: takesInput, draft: draft,
                returnIsPending: returnIsPending)
        }

        #expect(presentation().canSend)
        #expect(presentation().acceptsTyping)
        #expect(!presentation(password: true).canSend)
        #expect(!presentation(password: true).acceptsTyping)
        #expect(!presentation(takesInput: false).canSend)
        #expect(presentation(takesInput: false).acceptsTyping)
        #expect(!presentation(draft: "").canSend)
        #expect(!presentation(draft: "  \n").canSend)
        #expect(presentation(draft: "", returnIsPending: true).canSend)
        #expect(!presentation(takesInput: false, draft: "", returnIsPending: true).canSend)
        #expect(!presentation(password: true, draft: "", returnIsPending: true).canSend)
    }

    @Test func everyRefusalButABlankLineSaysWhy() {
        let refusals: [ShellLineRefusal] = [
            .notReady, .unsafeText, .multilineWithoutBracketedPaste, .notDelivered,
        ]
        for refusal in refusals {
            #expect(refusal.message?.isEmpty == false)
        }
        #expect(ShellLineRefusal.empty.message == nil)
    }

    @Test func inputModeDefaultsToRawAndToggles() {
        #expect(ShellInputMode(rawValue: "composer") == .composer)
        #expect(ShellInputMode(rawValue: "raw") == .raw)
        #expect(ShellInputMode(rawValue: "unknown") == nil)
        #expect(ShellInputMode.raw.other == .composer)
        #expect(ShellInputMode.composer.other == .raw)
        #expect(ShellInputMode.defaultsKey == "shell-terminal.input-mode")
    }

    private func isKeystrokes(_ input: TerminalAttachInput) -> Bool {
        if case .keystrokes = input { true } else { false }
    }

    private func typed(on transport: ScriptedTransport) async -> [Data] {
        await transport.attachInputs.compactMap {
            if case .keystrokes(let bytes) = $0 { bytes } else { nil }
        }
    }

    private func liveStore(
        bracketedPaste: Bool = false
    ) async throws -> (ScriptedTransport, ShellTerminalStore) {
        let transport = ScriptedTransport()
        let store = makeShellStore { request, handler in
            await handler.transportDidBecomeReady(1)
            let session = try await transport.attachTerminal(request)
            try await handler.runEndingSession(session)
        }
        store.viewDidResize(cols: 80, rows: 24)
        try #require(await eventually { await transport.hasLiveAttachSession })
        let prompt = bracketedPaste ? Self.bracketedPasteOn + Data("$ ".utf8) : Data("$ ".utf8)
        #expect(await transport.emitAttachOutput(prompt))
        try #require(await eventually { store.takesInput })
        if bracketedPaste {
            try #require(await eventually { store.terminal.modes.usesBracketedPaste })
        }
        return (transport, store)
    }

    private func makeShellStore(runner: @escaping TerminalSessionRunner) -> ShellTerminalStore {
        ShellTerminalStore(
            identity: ShellTerminalIdentity(
                paneID: "w1:p-shell", tabID: "w1:t-shell", terminalID: "term-shell"),
            transportGeneration: 1,
            isOnStage: { true },
            runTerminal: runner)
    }

    private func eventually(
        timeout: Duration = .seconds(15),
        _ condition: () async -> Bool
    ) async -> Bool {
        var budget = PollBudget(timeout)
        while budget.hasTimeLeft {
            if await condition() { return true }
            try? await budget.nextPoll()
        }
        return await condition()
    }
}
