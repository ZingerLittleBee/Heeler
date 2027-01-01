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

    @Test func aSingleLineWithTabIsFramedWhenBracketedPasteIsOnAndRefusedWhenOff() async throws {
        let (plainTransport, plainStore) = try await liveStore(bracketedPaste: false)
        #expect(plainStore.sendLine("printf %s 'a\tb'") == .refused(.multilineWithoutBracketedPaste))
        #expect(await plainTransport.attachInputs.filter(isKeystrokes).isEmpty)

        let (bracketedTransport, bracketedStore) = try await liveStore(bracketedPaste: true)
        #expect(bracketedStore.sendLine("printf %s 'a\tb'") == .sent)
        try #require(await eventually { await typed(on: bracketedTransport).count >= 2 })
        let framed = TerminalBracketedPaste.encode("printf %s 'a\tb'", bracketed: true)
        #expect(await typed(on: bracketedTransport) == [framed, Self.enter])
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
        #expect(!presentation(draft: "", returnIsPending: true).acceptsTyping)
        #expect(presentation(draft: "git status", returnIsPending: true).canSend)
        #expect(!presentation(draft: "git status", returnIsPending: true).acceptsTyping)
        #expect(!presentation(takesInput: false, draft: "", returnIsPending: true).canSend)
        #expect(!presentation(password: true, draft: "", returnIsPending: true).canSend)
    }

    private static let target = SendToTarget(
        id: .init(hostID: Host.ID(), paneID: "w1:p2"), address: "w1:p2", name: "Reviewer",
        receivesNatively: false)

    @Test func sendGoesToTheChosenAgentOnlyWithAMessageAndNeverUnderAPasswordLock() {
        func presentation(
            password: Bool = false, takesInput: Bool = true, draft: String = "ls", recipient: Bool = true,
            returnIsPending: Bool = false, voiceBusy: Bool = false
        ) -> ShellComposerPresentation {
            ShellComposerPresentation(
                passwordPromptIsOffered: password, takesInput: takesInput, draft: draft,
                returnIsPending: returnIsPending, hasRecipient: recipient, voiceBlocksSend: voiceBusy)
        }

        #expect(presentation().sendsToAgent)
        #expect(presentation().canSend)
        #expect(presentation(takesInput: false).canSend, "an Agent can be written to while the shell cannot be typed into")
        #expect(!presentation(recipient: false).sendsToAgent)
        #expect(!presentation(draft: " \n").sendsToAgent)
        #expect(!presentation(draft: "", returnIsPending: true).sendsToAgent)
        #expect(!presentation(draft: "git status", returnIsPending: true).sendsToAgent)
        #expect(!presentation(draft: "git status", returnIsPending: true).offersSendTo)
        #expect(!presentation(draft: "git status", returnIsPending: true).offersVoice)
        #expect(
            presentation(draft: "git status", returnIsPending: true).canSend,
            "a filled password with an existing draft still submits Return to the shell")
        #expect(
            presentation(draft: "", returnIsPending: true).canSend,
            "an empty draft with a pending Return still presses Return in the shell")
        #expect(!presentation(password: true).sendsToAgent)
        #expect(!presentation(password: true).canSend)
        #expect(!presentation(password: true).offersSendTo)
        #expect(!presentation(password: true).offersVoice)
        #expect(presentation().offersSendTo)
        #expect(presentation().offersVoice)
        #expect(!presentation(voiceBusy: true).canSend, "Send waits for dictated text")
    }

    @Test func theLockHoldsBackTheRecipientAndAnEmptyDraftHasNone() {
        let draft = ShellComposerDraft()
        draft.recipient = Self.target
        #expect(draft.recipientForSend == nil, "nothing to send")
        draft.applyEditorDraft("echo hi", selection: NSRange(location: 7, length: 0))
        #expect(draft.recipientForSend == Self.target)
        draft.setPasswordLock(true)
        #expect(draft.recipientForSend == nil, "a locked field's content goes nowhere")
        draft.setPasswordLock(false)
        #expect(draft.recipientForSend == Self.target)
    }

    @Test func aMessageForAnAgentKeepsItsLinesAndRefusesControlCharactersAndLockedDrafts() throws {
        #expect(try ShellTerminalStore.agentMessage(from: "  a\r\nb \n", isLockedForPassword: false).get() == "a\nb")
        #expect(
            ShellTerminalStore.agentMessage(from: "rm\u{1B}[2J", isLockedForPassword: false)
                == .failure(.unsafeText))
        #expect(ShellTerminalStore.agentMessage(from: " ", isLockedForPassword: false) == .failure(.empty))
        #expect(
            ShellTerminalStore.agentMessage(from: "hunter2", isLockedForPassword: true) == .failure(.empty),
            "a locked field's content never leaves")
    }

    @Test func theChosenAgentBelongsToTheDraftAndSendingClearsOnlyWhatWentOut() {
        let store = makeShellStore { _, _ in }
        let other = makeShellStore { _, _ in }
        store.composerDraft.recipient = Self.target
        store.composerDraft.applyEditorDraft("check this", selection: NSRange(location: 10, length: 0))

        #expect(other.composerDraft.recipient == nil)

        store.composerDraft.didSend("check this", to: Self.target)
        #expect(store.composerDraft.text.isEmpty)
        #expect(store.composerDraft.recipient == nil)

        store.composerDraft.recipient = Self.target
        store.composerDraft.applyEditorDraft("check this\r\n", selection: NSRange(location: 12, length: 0))
        store.composerDraft.didSend("check this", to: Self.target)
        #expect(store.composerDraft.text.isEmpty, "trailing line breaks go with the message")

        store.composerDraft.recipient = Self.target
        store.composerDraft.applyEditorDraft("check this too", selection: NSRange(location: 14, length: 0))
        store.composerDraft.didSend("check this", to: Self.target)
        #expect(store.composerDraft.text == " too", "what was typed while the message went stays")
        #expect(store.composerDraft.recipient == nil)

        store.composerDraft.recipient = Self.target
        store.composerDraft.applyEditorDraft("  check this too", selection: NSRange(location: 16, length: 0))
        store.composerDraft.didSend("check this", to: Self.target)
        #expect(store.composerDraft.text == " too", "leading spaces do not leave the sent prefix behind")
        #expect(store.composerDraft.recipient == nil)

        store.composerDraft.recipient = Self.target
        store.composerDraft.applyEditorDraft("\n  check this\nmore", selection: NSRange(location: 18, length: 0))
        store.composerDraft.didSend("check this", to: Self.target)
        #expect(store.composerDraft.text == "\nmore")
        #expect(store.composerDraft.recipient == nil)

        store.composerDraft.recipient = Self.target
        store.composerDraft.applyEditorDraft("changed", selection: NSRange(location: 7, length: 0))
        store.composerDraft.didSend("check this", to: Self.target)
        #expect(store.composerDraft.text == "changed")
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
