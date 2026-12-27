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
import HeelerExtensionCore

/// A projection other than herdr-core supplies Composer Send, or declines it.
/// `ConsoleStore` must take that answer instead of testing the projection's type.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ConsoleProjectionInputTests {
    @Test func anOfferedCheckedSendSubmitsWithoutPrompting() async {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.replaceDraft(with: "hello")

        let result = await composer.send()

        #expect(result == .submittedViaAttach)
        #expect(rig.projection.sent == ["hello"])
        #expect(rig.projection.prompted.isEmpty)
    }

    @Test func aProjectionThatOffersNoCheckedSendPrompts() async {
        let rig = makeRig(offersSend: false)
        defer { rig.store.setHosts([]) }
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.replaceDraft(with: "hello")

        let result = await composer.send()

        #expect(result == .deliveredViaPrompt)
        #expect(rig.projection.prompted == ["hello"])
        #expect(rig.projection.sent.isEmpty)
    }

    /// Editing a Host replaces its projection and keeps the Composer. Send must
    /// ask for the projection that is current then, not the one it opened on.
    @Test func checkedSendAsksForTheProjectionLive() async {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }
        let session = rig.store.composerSession(for: rig.agent)
        let replacement = ScriptedInputProjection(host: rig.host, offersSend: true)
        replacement.agentsByPane = [rig.agent.agent.paneID: rig.agent]
        rig.installed.current = replacement
        var edited = rig.host
        edited.name = "renamed"
        rig.store.setHosts([edited])
        #expect(rig.store.composerSession(for: rig.agent) === session)
        session.composer.replaceDraft(with: "hello")

        let result = await session.composer.send()

        #expect(result == .submittedViaAttach)
        #expect(rig.projection.sent == ["hello"])
        #expect(replacement.sent.isEmpty)
        #expect(rig.projection.liveAtSend === replacement)
    }

    @Test func anOfferedStopRunsInsteadOfEsc() async {
        let rig = makeRig(offersSend: false, kind: "grok", stop: .interrupt)
        defer { rig.store.setHosts([]) }
        var pressedEsc = false
        let interrupt = rig.store.terminalInterrupt(for: rig.agent) {
            pressedEsc = true
            return .sent
        }

        let outcome = await interrupt?.perform()

        #expect(interrupt?.accessibilityHint == "Stops through the projection")
        #expect(interrupt?.wait == .coreInterrupt)
        #expect(outcome == .sent)
        #expect(rig.projection.stopped)
        #expect(!pressedEsc)
    }

    @Test func aProjectionThatKeepsSendOffersNoInterrupt() {
        let rig = makeRig(offersSend: false, kind: "claude", stop: .keepSend)
        defer { rig.store.setHosts([]) }
        var pressedEsc = false
        let interrupt = rig.store.terminalInterrupt(for: rig.agent) {
            pressedEsc = true
            return .sent
        }

        #expect(interrupt == nil)
        #expect(!pressedEsc)
    }

    @Test func aProjectionWithoutStopPressesEsc() async {
        let rig = makeRig(offersSend: false, kind: "claude")
        defer { rig.store.setHosts([]) }
        var pressedEsc = false
        let interrupt = rig.store.terminalInterrupt(for: rig.agent) {
            pressedEsc = true
            return .sent
        }

        let outcome = await interrupt?.perform()

        #expect(interrupt?.accessibilityHint == AgentComposerInterrupt.escapeHint)
        #expect(interrupt?.wait == .escape)
        #expect(outcome == .sent)
        #expect(pressedEsc)
        #expect(!rig.projection.stopped)
    }

    @Test func aProjectionWithoutStopKeepsSendForGrok() {
        let rig = makeRig(offersSend: false, kind: "grok")
        defer { rig.store.setHosts([]) }
        var pressedEsc = false
        let interrupt = rig.store.terminalInterrupt(for: rig.agent) {
            pressedEsc = true
            return .sent
        }

        #expect(interrupt == nil)
        #expect(!pressedEsc)
    }

    @Test func checkedStopAsksForTheProjectionLive() async {
        let rig = makeRig(offersSend: false, stop: .interrupt)
        defer { rig.store.setHosts([]) }
        let interrupt = rig.store.terminalInterrupt(for: rig.agent) { .sent }
        let replacement = ScriptedInputProjection(host: rig.host, offersSend: false, stop: .interrupt)
        rig.installed.current = replacement
        var edited = rig.host
        edited.name = "renamed"
        rig.store.setHosts([edited])

        let outcome = await interrupt?.perform()

        #expect(outcome == .sent)
        #expect(rig.projection.stopped)
        #expect(!replacement.stopped)
        #expect(rig.projection.liveAtStop === replacement)
    }

    @Test func anOfferedChatTypingReplacesThePaneScreen() async throws {
        let rig = makeRig(offersSend: false, kind: "claude", offersChatTyping: true)
        defer { rig.store.setHosts([]) }
        await rig.store.resolveHostPlatform(rig.host.id)
        let chat = try #require(rig.store.chatStore(for: rig.agent, program: .claude))

        let screen = try await chat.screenIO.readScreen()

        #expect(screen.rows.first?.text == "offered")
        #expect(rig.projection.screenReads == 0)
    }

    @Test func aProjectionWithoutChatTypingReadsThePane() async throws {
        let rig = makeRig(offersSend: false, kind: "claude")
        defer { rig.store.setHosts([]) }
        await rig.store.resolveHostPlatform(rig.host.id)
        let chat = try #require(rig.store.chatStore(for: rig.agent, program: .claude))

        let screen = try await chat.screenIO.readScreen()

        #expect(screen.rows.first?.text == "host")
        #expect(rig.projection.screenReads == 1)
    }

    @Test func checkedSendDoesNotTurnTransportErrorsIntoStagingMessages() async throws {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }
        rig.projection.fileStagingError = .timedOut
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("projection-staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("notes.txt")
        try Data("notes".utf8).write(to: file)
        let staging = rig.store.composerSession(for: rig.agent).staging

        await staging.beginAll([.file(file)])

        #expect(
            staging.state
                == .failed(
                    ComposerStagingStore.Failure(
                        medium: .file, message: "File preparation failed.", isRetryable: false)))
    }

    @Test func aProjectionMaySayTransportErrorsInStaging() async throws {
        let rig = makeRig(offersSend: false)
        defer { rig.store.setHosts([]) }
        rig.projection.stagingSaysTransportFailures = true
        rig.projection.fileStagingError = .timedOut
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("projection-staging-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("notes.txt")
        try Data("notes".utf8).write(to: file)
        let staging = rig.store.composerSession(for: rig.agent).staging

        await staging.beginAll([.file(file)])

        #expect(
            staging.state
                == .failed(
                    ComposerStagingStore.Failure(
                        medium: .file, message: TransportError.timedOut.presentation.message,
                        isRetryable: true)))
    }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct KeptReplyDraftTests {
    @Test func aReplyKeptBeforeTheComposerOpensIsItsDraft() {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }

        rig.store.keepReplyDraft("looks good, ship it", for: rig.agent.id)

        #expect(rig.store.composerSession(for: rig.agent).composer.draft == "looks good, ship it")
    }

    @Test func aReplyKeptWhileTheComposerIsOpenJoinsItsDraft() {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.replaceDraft(with: "first thought")

        rig.store.keepReplyDraft("second thought", for: rig.agent.id)

        #expect(composer.draft == "first thought\n\nsecond thought")
    }

    @Test func twoRepliesKeptBeforeTheComposerOpensBothSurvive() {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }

        rig.store.keepReplyDraft("one", for: rig.agent.id)
        rig.store.keepReplyDraft("two", for: rig.agent.id)

        #expect(rig.store.composerSession(for: rig.agent).composer.draft == "one\n\ntwo")
    }

    @Test func aBlankReplyKeepsNothing() {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }

        rig.store.keepReplyDraft("  \n ", for: rig.agent.id)

        #expect(rig.store.composerSession(for: rig.agent).composer.draft == "")
    }

    @Test func aKeptReplyIsNeverSent() async {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        _ = rig.store.composerSession(for: rig.agent)

        #expect(rig.projection.sent.isEmpty)
        #expect(rig.projection.prompted.isEmpty)
    }

    @Test func aReplyKeptInCommandModeLeavesCommandModeAndShowsTheReply() {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.replaceDraft(with: "chat words")
        composer.setCommandMode(true)
        #expect(composer.isCommandMode)

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)

        #expect(!composer.isCommandMode)
        #expect(composer.draft == "chat words\n\nship it")
    }

    @Test func aReplyKeptBeforeTheComposerOpensJoinsTheSessionDraftWhenBound() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["s1": UnsentTextStore.Kept(text: "unsent before")])

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "s1", program: .droid)

        #expect(composer.draft == "unsent before\n\nship it")
        let drafts = kept.drafts()
        #expect(drafts["s1"]?.text == "unsent before\n\nship it")
        #expect(drafts[nil] == nil)
    }

    @Test func aReplyKeptWhileTheComposerIsUnboundJoinsTheBoundSessionDraft() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["current": UnsentTextStore.Kept(text: "unsent before")])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: nil, program: .droid)

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.bindChatDraft(to: "current", program: .droid)

        #expect(composer.draft == "unsent before\n\nship it")
        let drafts = kept.drafts()
        #expect(drafts["current"]?.text == "unsent before\n\nship it")
        #expect(drafts[nil] == nil)
    }

    @Test func aReplyKeptWithOnlyAnOlderSessionDraftStaysWithTheBoundSession() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["old": UnsentTextStore.Kept(text: "old draft")])

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "current", program: .droid)

        #expect(composer.draft == "ship it")
        let drafts = kept.drafts()
        #expect(drafts["old"]?.text == "old draft")
        #expect(drafts["current"]?.text == "ship it")
        #expect(drafts[nil] == nil)
    }

    @Test func aReplyKeptWithOlderAndCurrentSessionDraftsJoinsOnlyTheCurrentSession() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts([
            "old": UnsentTextStore.Kept(text: "old draft"),
            "current": UnsentTextStore.Kept(text: "current draft"),
        ])

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "current", program: .droid)

        #expect(composer.draft == "current draft\n\nship it")
        let drafts = kept.drafts()
        #expect(drafts["old"]?.text == "old draft")
        #expect(drafts["current"]?.text == "current draft\n\nship it")
        #expect(drafts[nil] == nil)
    }

    @Test func twoRepliesKeptBeforeBindingBothFollowTheSessionDraft() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["current": UnsentTextStore.Kept(text: "unsent before")])
        let composer = rig.store.composerSession(for: rig.agent).composer

        rig.store.keepReplyDraft("one", for: rig.agent.id)
        rig.store.keepReplyDraft("two", for: rig.agent.id)
        composer.bindChatDraft(to: "current", program: .droid)

        #expect(composer.draft == "unsent before\n\none\n\ntwo")
        let drafts = kept.drafts()
        #expect(drafts["current"]?.text == "unsent before\n\none\n\ntwo")
        #expect(drafts[nil] == nil)
    }

    @Test func aReplyKeptInCommandModeWhileUnboundJoinsTheSessionDraftOnBind() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["current": UnsentTextStore.Kept(text: "unsent before")])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.setCommandMode(true)

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.bindChatDraft(to: "current", program: .droid)

        #expect(!composer.isCommandMode)
        #expect(composer.draft == "unsent before\n\nship it")
        let drafts = kept.drafts()
        #expect(drafts["current"]?.text == "unsent before\n\nship it")
        #expect(drafts[nil] == nil)
    }

    @Test func aReplyKeptBeforeTheComposerOpensWithNoSessionDraftIsTheDefaultDraft() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)

        #expect(unsent.text(of: rig.agent.id).drafts()[nil]?.text == "ship it")
    }

    @Test func aReplyForAnotherAgentStaysWithThatAgent() {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent.ID(hostID: rig.host.id, paneID: "w1:p2")

        rig.store.keepReplyDraft("for the other one", for: other)

        #expect(rig.store.composerSession(for: rig.agent).composer.draft == "")
    }

    @Test func aReplyClearsAnotherAgentRecipient() throws {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.recipient = .agent(target)

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "ship it")
    }

    @Test func aReplyDropsAnUntouchedMemberPrefillAndRestoresTheStashedDraft() {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.replaceDraft(with: "my own draft")
        composer.prefill("Please report your status", member: "worker")

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "my own draft\n\nship it")
    }

    @Test func aReplyDropsAnUntouchedMemberReminderWithoutStashedDraft() {
        let rig = makeRig(offersSend: true)
        defer { rig.store.setHosts([]) }
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.prefill("Please report your status", member: "worker")

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "ship it")
    }

    @Test func aReplyAfterSessionChangeMovesToTheNewSession() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "old", program: .droid)

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.bindChatDraft(to: "new", program: .droid)

        #expect(composer.draft == "ship it")
        let drafts = unsent.text(of: rig.agent.id).drafts()
        #expect(drafts["old"] == nil)
        #expect(drafts["new"]?.text == "ship it")
    }

    @Test func aReplyAfterSessionChangePreservesBothOldAndNewSessionDrafts() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts([
            "old": UnsentTextStore.Kept(text: "old thought"),
            "new": UnsentTextStore.Kept(text: "new thought"),
        ])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "old", program: .droid)

        rig.store.keepReplyDraft("one", for: rig.agent.id)
        rig.store.keepReplyDraft("two", for: rig.agent.id)
        composer.bindChatDraft(to: "new", program: .droid)

        #expect(composer.draft == "new thought\n\none\n\ntwo")
        let drafts = kept.drafts()
        #expect(drafts["old"]?.text == "old thought")
        #expect(drafts["new"]?.text == "new thought\n\none\n\ntwo")
    }

    @Test func anEditedReplyStaysWithTheSessionWhereItWasEdited() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "old", program: .droid)

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.applyEditorDraft("ship it soon", selection: NSRange(location: 12, length: 0))
        composer.bindChatDraft(to: "new", program: .droid)

        #expect(composer.draft == "")
        let drafts = unsent.text(of: rig.agent.id).drafts()
        #expect(drafts["old"]?.text == "ship it soon")
        #expect(drafts["new"] == nil)
    }

    @Test func aColdLaunchReplyMovesWhenCachedSessionUpdatesToNewSession() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "old", program: .droid)
        composer.bindChatDraft(to: "new", program: .droid)

        #expect(composer.draft == "ship it")
        let drafts = unsent.text(of: rig.agent.id).drafts()
        #expect(drafts["old"] == nil)
        #expect(drafts["new"]?.text == "ship it")
        #expect(drafts[nil] == nil)
    }

    @Test func aColdLaunchReplyPreservesOldAndNewSessionDraftsAcrossCachedToLiveSwitch() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts([
            "old": UnsentTextStore.Kept(text: "old draft"),
            "new": UnsentTextStore.Kept(text: "new draft"),
        ])

        rig.store.keepReplyDraft("one", for: rig.agent.id)
        rig.store.keepReplyDraft("two", for: rig.agent.id)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "old", program: .droid)
        #expect(composer.draft == "old draft\n\none\n\ntwo")
        composer.bindChatDraft(to: "new", program: .droid)

        #expect(composer.draft == "new draft\n\none\n\ntwo")
        let drafts = kept.drafts()
        #expect(drafts["old"]?.text == "old draft")
        #expect(drafts["new"]?.text == "new draft\n\none\n\ntwo")
        #expect(drafts[nil] == nil)
    }

    @Test func aColdLaunchReplyMovesEvenAfterAnIntermediateSessionSwitch() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["old": UnsentTextStore.Kept(text: "old draft")])

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "old", program: .droid)
        composer.bindChatDraft(to: "provisional", program: .droid)
        composer.bindChatDraft(to: "live", program: .droid)

        #expect(composer.draft == "ship it")
        let drafts = kept.drafts()
        #expect(drafts["old"]?.text == "old draft")
        #expect(drafts["provisional"] == nil)
        #expect(drafts["live"]?.text == "ship it")
    }

    @Test func aReplyWhileComposerIsUnboundMovesAcrossCachedToLiveSwitch() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["old": UnsentTextStore.Kept(text: "old draft")])
        let composer = rig.store.composerSession(for: rig.agent).composer

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.bindChatDraft(to: "old", program: .droid)
        composer.bindChatDraft(to: "new", program: .droid)

        #expect(composer.draft == "ship it")
        let drafts = kept.drafts()
        #expect(drafts["old"]?.text == "old draft")
        #expect(drafts["new"]?.text == "ship it")
    }

    @Test func aColdLaunchReplyEditedAfterInitialBindStaysWithThatSession() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "old", program: .droid)
        composer.applyEditorDraft("ship it now", selection: NSRange(location: 11, length: 0))
        composer.bindChatDraft(to: "new", program: .droid)

        #expect(composer.draft == "")
        let drafts = unsent.text(of: rig.agent.id).drafts()
        #expect(drafts["old"]?.text == "ship it now")
        #expect(drafts["new"] == nil)
    }

    @Test func aReplyWithAnAttachedImageStaysWithThatSessionOnSwitch() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "old", program: .droid)

        rig.store.keepReplyDraft("fix this layout", for: rig.agent.id)
        composer.imageStagingDidComplete(operationID: 1, path: "/tmp/shot.png", preview: nil)
        composer.bindChatDraft(to: "new", program: .droid)

        #expect(composer.draft == "")
        #expect(composer.imageAttachments.isEmpty)
        let drafts = unsent.text(of: rig.agent.id).drafts()
        #expect(drafts["old"]?.text == "fix this layout")
        #expect(drafts["new"] == nil)

        composer.bindChatDraft(to: "old", program: .droid)
        #expect(composer.draft == "fix this layout")
        #expect(composer.readyImagePaths == ["/tmp/shot.png"])
    }

    @Test func aReplyWithARemovedImageStaysWithThatSessionOnSwitch() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "old", program: .droid)
        composer.imageStagingDidComplete(operationID: 1, path: "/tmp/existing.png", preview: nil)
        let attachmentID = try #require(composer.imageAttachments.first?.id)

        rig.store.keepReplyDraft("fix this layout", for: rig.agent.id)
        composer.removeImageAttachment(id: attachmentID)
        composer.bindChatDraft(to: "new", program: .droid)

        #expect(composer.draft == "")
        let drafts = unsent.text(of: rig.agent.id).drafts()
        #expect(drafts["old"]?.text == "fix this layout")
        #expect(drafts["new"] == nil)
    }

    @Test func aReplyKeptDuringSendToSurvivesItsCompletion() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "current", program: .droid)
        composer.recipient = .agent(target)
        composer.replaceDraft(with: "please review")
        let sent = try #require(composer.draftForRecipient())

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.didSend(sent, to: target)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "ship it")
        #expect(unsent.text(of: rig.agent.id).drafts()["current"]?.text == "ship it")
    }

    @Test func aReplyRedirectedToAnotherAgentClearsAfterSendToCompletes() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "current", program: .droid)

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.recipient = .agent(target)
        let sent = try #require(composer.draftForRecipient())
        composer.didSend(sent, to: target)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "")
        #expect(unsent.text(of: rig.agent.id).drafts()["current"] == nil)
    }

    @Test func firstBindStashesSessionDraftInsteadOfMergingIntoSendToMessage() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["current": UnsentTextStore.Kept(text: "private note for droid")])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.recipient = .agent(target)
        composer.replaceDraft(with: "please review")

        composer.bindChatDraft(to: "current", program: .droid)

        #expect(composer.recipient == .agent(target))
        #expect(composer.draft == "please review")
        #expect(kept.drafts()["current"]?.text == "private note for droid")

        let sent = try #require(composer.draftForRecipient())
        composer.didSend(sent, to: target)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "private note for droid")
        #expect(kept.drafts()["current"]?.text == "private note for droid")
    }

    @Test func aReplyKeptDuringSendToPreservesStashedSessionDraft() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["current": UnsentTextStore.Kept(text: "private note for droid")])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.recipient = .agent(target)
        composer.replaceDraft(with: "please review")
        composer.bindChatDraft(to: "current", program: .droid)
        let sent = try #require(composer.draftForRecipient())

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.didSend(sent, to: target)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "private note for droid\n\nship it")
        #expect(kept.drafts()["current"]?.text == "private note for droid\n\nship it")
    }

    @Test func firstBindDefersMergingWhileInputMethodIsComposing() async {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["current": UnsentTextStore.Kept(text: "older draft")])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.setEditorComposing(true)
        composer.applyEditorDraft("ni hao", selection: NSRange(location: 6, length: 0))

        composer.bindChatDraft(to: "current", program: .droid)

        #expect(composer.draft == "ni hao")
        #expect(!composer.draftMatches("current"))

        composer.applyEditorDraft("你好", selection: NSRange(location: 2, length: 0))
        composer.setEditorComposing(false)
        composer.applyEditorDraft("你好", selection: NSRange(location: 2, length: 0))
        composer.setEditorComposing(false)
        await Task.yield()

        #expect(composer.draftMatches("current"))
        #expect(composer.draft == "older draft\n\n你好")
        let drafts = kept.drafts()
        #expect(drafts["current"]?.text == "older draft\n\n你好")
        #expect(drafts[nil] == nil)
    }

    @Test func firstBindDeferredAfterCompositionWaitsForCommittedTextInSameTurn() async {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["current": UnsentTextStore.Kept(text: "older draft")])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.setEditorComposing(true)
        composer.applyEditorDraft("你ni", selection: NSRange(location: 3, length: 0))
        composer.bindChatDraft(to: "current", program: .droid)

        composer.applyEditorDraft("你ni", selection: NSRange(location: 3, length: 0))
        composer.setEditorComposing(false)
        composer.applyEditorDraft("你你", selection: NSRange(location: 2, length: 0))
        composer.setEditorComposing(false)
        await Task.yield()

        #expect(composer.draftMatches("current"))
        #expect(composer.draft == "older draft\n\n你你")
        let drafts = kept.drafts()
        #expect(drafts["current"]?.text == "older draft\n\n你你")
        #expect(drafts[nil] == nil)
    }

    @Test func aColdLaunchReplyPreservesMentionsInTheExistingDraft() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let mention = ComposerMention(label: "droid", name: "droid", address: "w1:p1")
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts([
            nil: UnsentTextStore.Kept(text: "ask @droid to check", mentions: [mention])
        ])

        rig.store.keepReplyDraft("Ship it", for: rig.agent.id)

        let stored = kept.drafts()[nil]
        #expect(stored?.text == "ask @droid to check\n\nShip it")
        #expect(stored?.mentions == [mention])

        let composer = rig.store.composerSession(for: rig.agent).composer
        #expect(composer.draft == "ask @droid to check\n\nShip it")
        #expect(composer.mentions == [mention])
        #expect(composer.composedDraft == "ask droid (w1:p1) to check\n\nShip it")
    }

    @Test func aColdLaunchReplyDoesNotPromotePlainTextToAStaleMention() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let mention = ComposerMention(label: "droid", name: "droid", address: "w1:p1")
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts([
            nil: UnsentTextStore.Kept(text: "   ", mentions: [mention])
        ])

        rig.store.keepReplyDraft("ask @droid", for: rig.agent.id)

        let stored = kept.drafts()[nil]
        #expect(stored?.text == "ask @droid")
        #expect(stored?.mentions == nil)

        let composer = rig.store.composerSession(for: rig.agent).composer
        #expect(composer.draft == "ask @droid")
        #expect(composer.mentions.isEmpty)
        #expect(composer.composedDraft == "ask @droid")
    }

    @Test func anEditedReplySurvivesSendToCompletion() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "current", program: .droid)
        composer.recipient = .agent(target)
        composer.replaceDraft(with: "please review")
        let sent = try #require(composer.draftForRecipient())

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.applyEditorDraft(
            "please review\n\nship it now",
            selection: NSRange(location: 26, length: 0))
        composer.didSend(sent, to: target)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "ship it now")
        #expect(composer.draftSelection == NSRange(location: 11, length: 0))
        #expect(unsent.text(of: rig.agent.id).drafts()["current"]?.text == "ship it now")
    }

    @Test func anEditedReplyDuringSendToWithStashedDraftKeepsBoth() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["current": UnsentTextStore.Kept(text: "private note for droid")])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.recipient = .agent(target)
        composer.replaceDraft(with: "please review")
        composer.bindChatDraft(to: "current", program: .droid)
        let sent = try #require(composer.draftForRecipient())

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.applyEditorDraft(
            "please review\nprivate note for droid\n\nship it now",
            selection: NSRange(location: 49, length: 0))
        composer.didSend(sent, to: target)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "private note for droid\n\nship it now")
        #expect(kept.drafts()["current"]?.text == "private note for droid\n\nship it now")
    }

    @Test func aRewrittenReplyDuringSendToSurvivesCompletion() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "current", program: .droid)
        composer.recipient = .agent(target)
        composer.replaceDraft(with: "please review")
        let sent = try #require(composer.draftForRecipient())

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.applyEditorDraft("ship it now", selection: NSRange(location: 11, length: 0))
        composer.didSend(sent, to: target)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "ship it now")
        #expect(unsent.text(of: rig.agent.id).drafts()["current"]?.text == "ship it now")
    }

    @Test func anEditedReplyDuringSendToAfterSessionSwitchOnlyTrimsTheOriginalSession() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["next": UnsentTextStore.Kept(text: "draft for next")])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.bindChatDraft(to: "old", program: .droid)
        composer.recipient = .agent(target)
        composer.replaceDraft(with: "please review")
        let sent = try #require(composer.draftForRecipient())

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.applyEditorDraft(
            "please review\n\nship it now",
            selection: NSRange(location: 26, length: 0))
        composer.bindChatDraft(to: "next", program: .droid)
        composer.didSend(sent, to: target)

        #expect(composer.draft == "draft for next")
        let drafts = kept.drafts()
        #expect(drafts["old"]?.text == "ship it now")
        #expect(drafts["next"]?.text == "draft for next")
    }

    @Test func firstBindWhileComposingWithNoOlderDraftStillSends() async {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.setEditorComposing(true)
        composer.applyEditorDraft("ni hao", selection: NSRange(location: 6, length: 0))

        composer.bindChatDraft(to: "current", program: .droid)

        #expect(composer.draftMatches("current"))
        #expect(composer.draft == "ni hao")

        let result = await composer.send()

        #expect(result == .submittedViaAttach)
        #expect(rig.projection.sent == ["ni hao"])
    }

    @Test func aReplyKeptForAReplacedServerSurvivesTypingInTheOldDetail() {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        rig.projection.keepsDetailsToInventory = true
        rig.projection.inventoryCore = "core-1"
        var host = rig.host
        host.name = "core-1"
        rig.store.setHosts([host])

        let oldSession = rig.store.composerSession(for: rig.agent)
        #expect(!rig.store.hasLeftCore(oldSession.corePin, on: rig.host.id))

        rig.projection.inventoryCore = "core-2"
        host.name = "core-2"
        rig.store.setHosts([host])
        #expect(rig.store.hasLeftCore(oldSession.corePin, on: rig.host.id))

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        oldSession.composer.applyEditorDraft("stale edit", selection: NSRange(location: 10, length: 0))

        #expect(unsent.text(of: rig.agent.id).drafts()[nil]?.text == "ship it")
        let newSession = rig.store.composerSession(for: rig.agent)
        #expect(newSession.composer.draft == "ship it")
    }

    @Test func sentTextLeavesTheDraftWhenFirstBindFollowsTheReply() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["current": UnsentTextStore.Kept(text: "private note for droid")])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.recipient = .agent(target)
        composer.replaceDraft(with: "please review")
        let sent = try #require(composer.draftForRecipient())

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.bindChatDraft(to: "current", program: .droid)
        composer.didSend(sent, to: target)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "private note for droid\n\nship it")
        #expect(kept.drafts()["current"]?.text == "private note for droid\n\nship it")
    }

    @Test func sentTextLeavesTheDraftWhenFirstBindFollowsAnEditedReply() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["current": UnsentTextStore.Kept(text: "private note for droid")])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.recipient = .agent(target)
        composer.replaceDraft(with: "please review")
        let sent = try #require(composer.draftForRecipient())

        rig.store.keepReplyDraft("ship it", for: rig.agent.id)
        composer.applyEditorDraft(
            "please review\n\nship it now",
            selection: NSRange(location: 26, length: 0))
        composer.bindChatDraft(to: "current", program: .droid)
        composer.didSend(sent, to: target)

        #expect(composer.recipient == nil)
        #expect(composer.draft == "private note for droid\n\nship it now")
        #expect(kept.drafts()["current"]?.text == "private note for droid\n\nship it now")
    }

    @Test func typedSendToTextIsStillKeptOnDiskAfterFirstBind() throws {
        let unsent = UnsentTextStore(file: nil)
        let rig = makeRig(offersSend: true, unsent: unsent)
        defer { rig.store.setHosts([]) }
        let other = ConsoleAgent(
            hostID: rig.host.id, hostName: rig.host.displayName,
            agent: Agent(.fixture(paneID: "w1:p2", kind: "claude")),
            workspaceLabel: "Other", repositoryCheckout: nil)
        rig.projection.agentsByPane[other.agent.paneID] = other
        var updated = rig.host
        updated.name = "with-other"
        rig.store.setHosts([updated])
        let target = try #require(rig.store.sendToTargets(for: rig.agent).first)
        let kept = unsent.text(of: rig.agent.id)
        kept.keepDrafts(["current": UnsentTextStore.Kept(text: "private note for droid")])
        let composer = rig.store.composerSession(for: rig.agent).composer
        composer.recipient = .agent(target)
        composer.replaceDraft(with: "please review")

        composer.bindChatDraft(to: "current", program: .droid)
        composer.applyEditorDraft("please review now", selection: NSRange(location: 17, length: 0))

        #expect(kept.drafts()["current"]?.text == "private note for droid")
        #expect(kept.drafts()[nil]?.text == "please review now")

        let relaunched = AgentComposerStore(target: rig.agent.agent.paneID, unsent: kept) { _ in
            throw TransportError.cancelled
        }
        #expect(relaunched.draft == "please review now")
        relaunched.bindChatDraft(to: "current", program: .droid)
        #expect(relaunched.draft == "private note for droid\n\nplease review now")
    }
}

// MARK: - Rig

@MainActor
private struct InputRig {
    let store: ConsoleStore
    let host: Host
    let agent: ConsoleAgent
    let projection: ScriptedInputProjection
    let installed: InstalledProjection
}

@MainActor
private final class InstalledProjection {
    var current: ScriptedInputProjection
    init(_ current: ScriptedInputProjection) { self.current = current }
}

@MainActor
private func makeRig(
    offersSend: Bool, kind: String = "shell", stop: ScriptedInputProjection.Stop = .none,
    offersChatTyping: Bool = false, unsent: UnsentTextStore? = nil
) -> InputRig {
    let host = Host.fixture()
    let projection = ScriptedInputProjection(
        host: host, offersSend: offersSend, stop: stop, offersChatTyping: offersChatTyping)
    let agent = ConsoleAgent(
        hostID: host.id, hostName: host.displayName,
        agent: Agent(.fixture(paneID: "w1:p1", kind: kind)),
        workspaceLabel: "Proj", repositoryCheckout: nil)
    projection.agentsByPane = [agent.agent.paneID: agent]
    let installed = InstalledProjection(projection)
    let defaults = InMemoryUserDefaults()
    let store = ConsoleStore(
        pins: PinnedAgentsStore(defaults: defaults),
        makeProjection: { host in
            installed.current.host = host
            return installed.current
        },
        unsentText: unsent ?? UnsentTextStore())
    store.setHosts([host])
    return InputRig(
        store: store, host: host, agent: agent, projection: projection, installed: installed)
}

/// A Host projection with no Server Kind of its own. It offers checked Send,
/// terminal Stop and Chat typing when asked, and records the plain paths.
@MainActor
private final class ScriptedInputProjection: ConsoleHostProjection {
    enum Stop {
        case none
        case keepSend
        case interrupt
    }

    var host: Host
    let offersSend: Bool
    let stop: Stop
    let offersChatTyping: Bool
    var sent: [String] = []
    var prompted: [String] = []
    var liveAtSend: (any ConsoleHostProjection)?
    var stopped = false
    var liveAtStop: (any ConsoleHostProjection)?
    var screenReads = 0
    var fileStagingError: TransportError = .cancelled
    var stagingSaysTransportFailures = false

    var status: EventsSessionStatus? = .connected
    var standingFailure: TransportError?
    var latency: Duration?
    var routeID: UUID?
    var syncError: String?
    var leakedEnvironmentNames: Set<String> = []
    var transportGeneration: UInt64 = 0
    var isAwaitingSnapshot = false
    var workspaces: [ConsoleWorkspace] = []
    var removedWorktreesByAgent: [ConsoleAgent.ID: WorktreeRemovalReceipt] = [:]
    var terminalsByPane: [String: ConsoleTerminal] = [:]
    var agentsByPane: [String: ConsoleAgent] = [:]
    var lastKnownAgentsByPane: [String: ConsoleAgent] = [:]
    var sidebarRevision: UInt64 = 0
    var terminalLabelKeys: [String] = []
    var inventoryCore: String? = nil
    var keepsDetailsToInventory = false
    let leftInventoryMessage = TerminalStatusPresentation.coreGoneMessage
    let leftInventoryError = TransportError.herdrCoreTerminalGone

    init(host: Host, offersSend: Bool, stop: Stop = .none, offersChatTyping: Bool = false) {
        self.host = host
        self.offersSend = offersSend
        self.stop = stop
        self.offersChatTyping = offersChatTyping
    }

    func checkedComposerSend(
        for _: String,
        keepingTo _: TerminalCorePin,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> (any CheckedComposerSend)? {
        guard offersSend else { return nil }
        return ScriptedCheckedSend { [weak self] text in
            guard let self else { return }
            self.sent.append(text)
            self.liveAtSend = live()
        }
    }

    func checkedTerminalStop(
        for _: String,
        keepingTo _: TerminalCorePin,
        live: @escaping @MainActor () -> (any ConsoleHostProjection)?
    ) -> TerminalStopOffer? {
        switch stop {
        case .none: return nil
        case .keepSend: return .keepSend
        case .interrupt:
            return .interrupt(
                AgentComposerInterrupt(
                    wait: .coreInterrupt, accessibilityHint: "Stops through the projection",
                    perform: { [weak self] in
                        guard let self else { return .failed("gone") }
                        self.stopped = true
                        self.liveAtStop = live()
                        return .sent
                    }))
        }
    }

    func checkedChatTyping(at _: String) -> (any CheckedChatTyping)? {
        guard offersChatTyping else { return nil }
        return ScriptedChatTyping(text: "offered")
    }

    func start(isActive _: Bool) {}
    func resume() async {}
    func revalidate() async {}
    func suspend() async {}
    func retry() async {}
    func cancelConnecting() async {}
    func end() {}
    func refreshTerminalInventory() async {}
    func refreshSidebarMetadata() async {}
    func setShownAgents(_: Set<String>) {}

    func promptAgent(_ params: AgentPromptParams) async throws -> Agent {
        prompted.append(params.text)
        return Agent(.fixture(paneID: params.target, kind: "shell"))
    }

    func availableAgentKinds() async throws -> [SupportedAgentKind] { throw TransportError.cancelled }
    func startAgent(_: AgentLaunchRequest) async throws -> Agent { throw TransportError.cancelled }
    func startAgentInNewWorktree(_: AgentLaunchRequest, worktree _: WorktreeSpec) async throws -> Agent {
        throw TransportError.cancelled
    }
    func startAgentInNewWorkspace(_: AgentLaunchRequest, workspace _: NewWorkspaceSpec) async throws -> Agent {
        throw TransportError.cancelled
    }
    func createShellTerminal(_: ShellTerminalCreationRequest) async throws -> ShellTerminalIdentity {
        throw TransportError.cancelled
    }
    func createShellWorkspace(_: NewWorkspaceSpec, tabLabel _: String?) async throws -> ShellTerminalIdentity {
        throw TransportError.cancelled
    }
    func paneExists(_: String) async throws -> Bool { throw TransportError.cancelled }
    func closePane(_: String) async throws {}
    func closeTab(_: String) async throws {}
    func listWorktrees(forWorkspaceID _: String) async throws -> WorktreeListResponse {
        throw TransportError.cancelled
    }
    func removeWorktree(_: WorktreeRemovalRequest) async throws -> WorktreeRemovalReceipt {
        throw TransportError.cancelled
    }
    func worktreeRemovalRisk(_: WorktreeRemovalRequest) async throws -> WorktreeRemovalRisk? {
        throw TransportError.cancelled
    }
    func focusAgent(_: String) async throws {}
    func renameAgent(_: String, name _: String?) async throws {}
    func renameWorkspace(_: String, label _: String) async throws {}
    func agentInfo(paneID _: String) async throws -> Agent { throw TransportError.cancelled }
    func processInfo(paneID _: String) async throws -> PaneProcessInfo { throw TransportError.cancelled }
    func readAgentScreen(_: String) async throws -> ANSIScreen {
        screenReads += 1
        return InputScreen.row("host")
    }
    func readTerminalScreen(_: String) async throws -> ANSIScreen {
        InputScreen.row("host")
    }
    func sendAgentKeys(_: [String], to _: String) async throws {}
    func pasteIntoAgent(_: String, paneID _: String) async throws {}

    func terminalRunner() -> TerminalSessionRunner { { _, _ in } }
    func imageStager(beside _: String, keepingTo _: TerminalCorePin) -> ImageStager {
        { _, _ in throw TransportError.cancelled }
    }
    func fileStager(beside _: String, keepingTo _: TerminalCorePin) -> FileStager {
        let error = fileStagingError
        return { _, _ in throw error }
    }
    func sessionFileReader() -> SessionFileReader { { _ in throw TransportError.cancelled } }
    func modelContextWindowResolver() -> ModelContextWindowResolver { { _ in throw TransportError.cancelled } }
    func chatHostFiles() -> ChatHostFiles {
        ChatHostFiles(
            status: { _ in throw TransportError.cancelled },
            list: { _ in throw TransportError.cancelled },
            read: { _ in throw TransportError.cancelled },
            home: { throw TransportError.cancelled })
    }
    func remoteHomeDirectory() async throws -> String { throw TransportError.cancelled }
    func listRemoteDirectories(at _: String) async throws -> RemoteDirectoryListing {
        throw TransportError.cancelled
    }
    func withHostServices<Value: Sendable>(
        _ operation: @escaping @Sendable (any HostServices) async throws -> Value
    ) async throws -> Value {
        try await operation(ScriptedCoreServices(home: "/home/dev"))
    }
    func withNotificationTransport<Value: Sendable>(
        _: @escaping @Sendable (any Transport) async throws -> Value
    ) async throws -> Value {
        throw TransportError.cancelled
    }
}

private enum InputScreen {
    static func row(_ text: String) -> ANSIScreen {
        ANSIScreen(rows: [
            ScreenRow(
                index: 0,
                runs: [ScreenRun(text: text, style: .plain, column: 0, width: text.count)])
        ])
    }
}

@MainActor
private final class ScriptedChatTyping: CheckedChatTyping {
    let blockedScreen: BlockedScreenIO

    init(text: String) {
        let screen = InputScreen.row(text)
        blockedScreen = BlockedScreenIO(
            readScreen: { screen },
            sendKeys: { _ in },
            paste: { _ in })
    }
}

@MainActor
private final class ScriptedCheckedSend: CheckedComposerSend {
    private let deliver: @MainActor (String) -> Void

    init(deliver: @escaping @MainActor (String) -> Void) {
        self.deliver = deliver
    }

    func send(
        _ text: String, route _: ComposerRoute, attach _: AgentAttachStore?, verifying _: ComposerWriteVerification?
    ) async -> CheckedSendOutcome {
        deliver(text)
        return .submitted
    }
}
