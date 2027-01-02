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

@MainActor
@Suite("Voice Input session")
struct VoiceInputSessionTests {
    @MainActor
    private struct Fixture {
        let session: VoiceInputSession
        let recorder: FakeVoiceRecorder
        let transcriber: ScriptedTranscriber
        let live: FakeLiveTranscriber
        let settings: VoiceInputSettings

        func makeStore(holdGate: ScriptedTransportCallGate? = nil) -> AgentComposerStore {
            let voice = ComposerVoiceInput(sleep: { _ in await holdGate?.waitUntilOpen() })
            return AgentComposerStore(target: "w1:p1", voice: voice) { _ in
                throw TransportError.cancelled
            }
        }
    }

    private func makeFixture(
        ready: Bool = true,
        results: [Result<String, VoiceTranscriptionError>] = [],
        sockets: FakeVoiceWebSocketConnector = FakeVoiceWebSocketConnector([])
    ) throws -> Fixture {
        let settings = VoiceInputSettings(defaults: InMemoryUserDefaults(), secrets: InMemorySecretStore())
        if ready {
            try settings.save(service: .preset(.openAI), custom: .init(), apiKey: "sk-test", consented: true,
                              options: .init(languages: ["zh", "en"]))
        }
        let recorder = FakeVoiceRecorder()
        let transcriber = ScriptedTranscriber(results: results)
        let live = FakeLiveTranscriber()
        let session = VoiceInputSession(
            settings: settings, recorder: recorder,
            recognizers: VoiceRecognizers(
                upload: { try await transcriber.transcribe($0) },
                connect: { try await sockets.connect($0) },
                onDevice: { language, keywords in
                    live.listen(language: language, keywords: keywords)
                    return live
                },
                installOnDeviceModel: { language, progress in
                    try await live.downloadModel(language: language, progress: progress)
                }),
            sleep: { _ in try await Task.sleep(for: .milliseconds(1)) })
        return Fixture(
            session: session, recorder: recorder, transcriber: transcriber, live: live,
            settings: settings)
    }

    private func makeVolcengineFixture(
        _ sockets: [FakeVoiceWebSocket], mode: VoiceRecognitionMode? = nil
    ) throws -> (Fixture, FakeVoiceWebSocketConnector) {
        let connector = FakeVoiceWebSocketConnector(sockets)
        let fixture = try makeFixture(ready: false, sockets: connector)
        try fixture.settings.save(
            service: .preset(.volcengine), custom: .init(), apiKey: "volc-key", consented: true,
            options: .init(mode: mode))
        return (fixture, connector)
    }

    private func makeOnDeviceFixture() throws -> Fixture {
        let fixture = try makeFixture(ready: false)
        fixture.settings.saveOnDevice(language: "zh-CN")
        fixture.settings.setKeywords(from: "useEffect, README")
        return fixture
    }

    @Test func onDeviceTextShowsInTheRecorderAndLandsOnceOnStop() async throws {
        let fixture = try makeOnDeviceFixture()
        let hold = ScriptedTransportCallGate()
        let store = fixture.makeStore(holdGate: hold)
        store.applyEditorDraft("fix. Then commit", selection: NSRange(location: 4, length: 0))

        fixture.session.toggle(store.voice)
        #expect(store.voice.showsRecorder)
        #expect(store.voice.isInRecordingMode)
        try await waitUntil("recording") { store.voice.isRecording }
        #expect(fixture.live.started.map(\.locale) == ["zh-CN"])
        #expect(fixture.live.started.first?.keywords == ["useEffect", "README"])
        #expect(fixture.recorder.hasAudioSink)

        fixture.live.hear(VoiceHeard(settled: "the ", revising: "use"))
        fixture.live.hear(VoiceHeard(settled: "the useEffect ", revising: "hook"))
        #expect(store.voice.heard.text == "the useEffect hook")
        #expect(store.draft == "fix. Then commit", "the draft waits for the text to settle")
        #expect(!store.canSend)

        fixture.live.finalText = "Look at the useEffect hook."
        fixture.session.stop(store.voice)
        try await waitUntil("settled") { store.voice.phase == .idle }
        #expect(store.draft == "fix. Look at the useEffect hook. Then commit", "the text lands at the caret, as the recorder showed")
        #expect(
            store.draftSelection == NSRange(location: 32, length: 0),
            "the caret goes after the dictated text, not the draft's end")
        #expect(store.voiceFocusRequests == 1)
        #expect(!store.voice.showsRecorder)
        #expect(store.messages.isEmpty, "Stop sends nothing")
        #expect(await fixture.transcriber.requests.isEmpty, "nothing is uploaded")
        await hold.open()
        try await waitUntil("hold over") { store.canSend }
    }

    @Test func sendLandsTheTextThenSendsTheDraftThroughTheSurfaceItWasTappedOn() async throws {
        let fixture = try makeOnDeviceFixture()
        let store = fixture.makeStore()
        let chat = ComposerDeliveryPolicy(
            route: .chat, insertsIntoAttachWhenBlocked: false, outgoingText: { $0 },
            validate: { _ in nil }, preflight: nil, verify: nil)

        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        fixture.live.hear(VoiceHeard(settled: "run the tests", revising: ""))
        fixture.live.finalText = "run the tests"
        store.sendVoice(using: fixture.session, policy: chat)
        #expect(store.voice.sendsWhenSettled)
        try await waitUntil("sent") { !store.messages.isEmpty }
        #expect(store.messages.map(\.text) == ["run the tests"])
        #expect(store.messages.map(\.route) == [.chat], "the Send that was tapped, whatever other view shows this Composer")
        #expect(store.voiceFocusRequests == 0, "Send leaves the keyboard down")
        #expect(store.draft.isEmpty)
        #expect(store.voice.phase == .idle)
    }

    @Test func aReplyKeptWhileVoiceSendSettlesIsNotSent() async throws {
        let fixture = try makeOnDeviceFixture()
        let store = fixture.makeStore()
        let chat = ComposerDeliveryPolicy(
            route: .chat, insertsIntoAttachWhenBlocked: false, outgoingText: { $0 },
            validate: { _ in nil }, preflight: nil, verify: nil)

        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        fixture.live.hear(VoiceHeard(settled: "run the tests", revising: ""))
        fixture.live.finalText = "run the tests"
        store.sendVoice(using: fixture.session, policy: chat)
        #expect(store.voice.sendsWhenSettled)

        store.keepReplyDraft("ship it")
        #expect(!store.voice.sendsWhenSettled)

        try await waitUntil("settled") { store.voice.phase == .idle }
        #expect(store.messages.isEmpty)
        #expect(store.draft == "ship it run the tests")
        #expect(store.voiceFocusRequests == 1)
    }

    @Test func volcengineStreamsThenSendsTheWholeRecordingWhenTheStreamFails() async throws {
        let stream = FakeVoiceWebSocket(
            answering: [
                VolcengineServerFrame.acknowledgement,
                VolcengineServerFrame.result("先把", utterances: [("先把", false)], sequence: 1),
            ],
            answerLast: .failure(VoiceTranscriptionError.network("lost")))
        let batch = FakeVoiceWebSocket(answering: [
            VolcengineServerFrame.result("先把分支同步一下。", sequence: 2, isLast: true)
        ])
        let (fixture, connector) = try makeVolcengineFixture([stream, batch])
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        #expect(store.voice.showsRecorder, "Volcengine streams by default")
        try await waitUntil("recording") { store.voice.isRecording }
        #expect(fixture.recorder.hasAudioSink)
        try await waitUntil("heard") { store.voice.heard.text == "先把" }

        fixture.session.stop(store.voice)
        try await waitUntil("landed") { store.draft == "先把分支同步一下。" }
        #expect(store.voice.phase == .idle)
        #expect(
            connector.requests.compactMap { $0.url?.lastPathComponent } == ["bigmodel_async", "bigmodel_nostream"],
            "the kept recording goes to the batch route")
        let recording = fixture.recorder.nextRecording.audio
        #expect(batch.sent.last?.suffix(recording.count) == recording)
        #expect(await fixture.transcriber.requests.isEmpty, "nothing goes to an upload service")
    }

    @Test func aFailedStreamFallsBackToTheServiceItStartedWithEvenAfterSettingsChange() async throws {
        let stream = FakeVoiceWebSocket(
            answering: [VolcengineServerFrame.acknowledgement],
            answerLast: .failure(VoiceTranscriptionError.network("lost")))
        let batch = FakeVoiceWebSocket(answering: [
            VolcengineServerFrame.result("同步分支。", sequence: 2, isLast: true)
        ])
        let (fixture, connector) = try makeVolcengineFixture([stream, batch])
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        try fixture.settings.save(service: .preset(.openAI), custom: .init(), apiKey: "sk-other", consented: true)
        fixture.session.stop(store.voice)
        try await waitUntil("landed") { store.draft == "同步分支。" }
        #expect(connector.requests.compactMap { $0.url?.lastPathComponent } == ["bigmodel_async", "bigmodel_nostream"])
        #expect(await fixture.transcriber.requests.isEmpty, "the recording never goes to the service chosen meanwhile")
    }

    @Test func aStreamStoppedBeforeAnyAudioEndsWithoutTheWholeRecording() async throws {
        let stream = FakeVoiceWebSocket(
            answering: [VolcengineServerFrame.acknowledgement],
            answerLast: .failure(VoiceTranscriptionError.network("lost")))
        let (fixture, connector) = try makeVolcengineFixture([stream])
        fixture.recorder.nextRecording = VoiceRecording(audio: VoicePCM.wav(Data()), duration: 0)
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        fixture.session.stop(store.voice)
        try await waitUntil("ended") { store.voice.phase == .idle }
        #expect(store.voice.failure == nil)
        #expect(connector.requests.count == 1, "nothing worth sending again")
    }

    @Test func anEmptySettledTextWithdrawsWhatWasStillBeingRevised() async throws {
        let fixture = try makeOnDeviceFixture()
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        fixture.live.hear(VoiceHeard(settled: "", revising: "嗯"))
        fixture.live.finalText = ""
        fixture.session.stop(store.voice)
        try await waitUntil("ended") { store.voice.phase == .idle }
        #expect(store.draft.isEmpty)
        #expect(store.voice.failure == nil)
    }

    @Test func volcengineAfterRecordingSendsTheFinishedRecordingWithoutTheRecorder() async throws {
        let batch = FakeVoiceWebSocket(answering: [
            VolcengineServerFrame.result("运行测试。", sequence: 2, isLast: true)
        ])
        let (fixture, connector) = try makeVolcengineFixture([batch], mode: .batch)
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        #expect(!store.voice.showsRecorder)
        try await waitUntil("recording") { store.voice.isRecording }
        #expect(!fixture.recorder.hasAudioSink)
        fixture.session.stop(store.voice)
        try await waitUntil("landed") { store.draft == "运行测试。" }
        #expect(connector.requests.compactMap { $0.url?.lastPathComponent } == ["bigmodel_nostream"])
    }

    @Test func aStreamThatCannotConnectFailsBeforeRecording() async throws {
        let (fixture, _) = try makeVolcengineFixture([])
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        try await waitUntil("failed") { store.voice.failure != nil }
        #expect(fixture.recorder.cancels == 1, "the microphone opened alongside the connection is closed")
        #expect(store.voice.failure?.canRetry == false, "nothing was recorded")
        #expect(store.voice.failure?.restarts == true)
    }

    @Test func stopBeforeRecordingBeginsDropsTheStart() async throws {
        let fixture = try makeOnDeviceFixture()
        let gate = ScriptedTransportCallGate()
        fixture.recorder.permissionGate = gate
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        #expect(store.voice.phase == .starting)
        fixture.session.stop(store.voice)
        #expect(store.voice.phase == .idle)
        #expect(!store.voice.showsRecorder)
        await gate.open()
        try await Task.sleep(for: .milliseconds(20))
        #expect(fixture.recorder.starts == 0)
    }

    @Test func aMissingModelDownloadsInPlaceThenRecords() async throws {
        let fixture = try makeOnDeviceFixture()
        fixture.live.startError = .modelNotInstalled
        let download = ScriptedTransportCallGate()
        fixture.live.downloadGate = download
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        try await waitUntil("failed") { store.voice.failure != nil }
        #expect(store.voice.failure == DeviceVoiceTranscriberError.modelNotInstalled.failure)
        #expect(store.voice.failure?.downloadsModel == true)
        #expect(store.voice.showsRecorder, "the failure shows in the recorder")
        #expect(!store.voice.isInRecordingMode)
        #expect(fixture.recorder.cancels == 1, "the microphone opened alongside the recognizer is closed")

        fixture.live.startError = nil
        fixture.session.downloadModel(store.voice)
        try await waitUntil("downloading") { store.voice.phase == .downloadingModel(progress: 0.5) }
        await download.open()
        try await waitUntil("recording") { store.voice.isRecording }
        #expect(fixture.live.downloads == ["zh-CN"])
    }

    @Test func stoppingBeforeAnythingIsHeardEndsWithoutANotice() async throws {
        let fixture = try makeOnDeviceFixture()
        let store = fixture.makeStore()
        store.applyEditorDraft("keep", selection: NSRange(location: 4, length: 0))

        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        fixture.session.stop(store.voice)
        try await waitUntil("ended") { store.voice.phase == .idle }
        #expect(store.voice.failure == nil)
        #expect(!store.voice.showsRecorder)
        #expect(store.draft == "keep")
        #expect(store.voiceFocusRequests == 0)

        fixture.session.start(store.voice)
        try await waitUntil("recording again") { store.voice.isRecording }
    }

    @Test func settlingThatFailsKeepsWhatWasHeard() async throws {
        let fixture = try makeOnDeviceFixture()
        fixture.live.finishError = DeviceVoiceTranscriberError.failed
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        fixture.live.hear(VoiceHeard(settled: "run the ", revising: "tests"))
        fixture.session.stop(store.voice)
        try await waitUntil("settled") { store.voice.phase == .idle }
        #expect(store.draft == "run the tests")
    }

    @Test func theMicOpensSetupBeforeAServiceIsSavedAndRecordsNothing() throws {
        let fixture = try makeFixture(ready: false)
        let store = fixture.makeStore()

        #expect(fixture.session.toggle(store.voice) == .needsSetup)
        #expect(store.voice.phase == .idle)
        #expect(fixture.recorder.starts == 0)
    }

    @Test func aRecordingLandsOnceAtTheCaretWhileSendWaitsForIt() async throws {
        let fixture = try makeFixture(results: [.success("and add a test")])
        let upload = ScriptedTransportCallGate()
        await fixture.transcriber.gate(using: upload)
        let hold = ScriptedTransportCallGate()
        let store = fixture.makeStore(holdGate: hold)
        store.replaceDraft(with: "fix the bug")

        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        #expect(!store.canSend)
        #expect(store.sendAccessibilityHint == "Waiting for Voice Input…")

        fixture.session.toggle(store.voice)
        #expect(store.voice.phase == .transcribing)
        await upload.waitForEntry()
        #expect(await store.send() == .ignored, "Send waits for the text")
        #expect(store.draft == "fix the bug")

        await upload.open()
        try await waitUntil("inserted") { store.draft == "fix the bug and add a test" }
        #expect(store.voice.phase == .idle)
        #expect(store.draftSelection == NSRange(location: 26, length: 0))
        #expect(!store.canSend, "Send waits a moment after the text lands")
        await hold.open()
        try await waitUntil("hold over") { store.canSend }

        let requests = await fixture.transcriber.requests
        #expect(requests.count == 1)
        #expect(requests.first?.endpoint == VoiceInputEndpoint.preset(.openAI))
        #expect(requests.first?.apiKey == "sk-test")
        #expect(requests.first?.audio == fixture.recorder.nextRecording.audio)
        #expect(requests.first?.options.languages == ["zh", "en"])
    }

    @Test func shellDictationLandsAtTheCaretAndSendRunsTheShellComposersSend() async throws {
        let fixture = try makeOnDeviceFixture()
        let draft = ShellComposerDraft()
        draft.applyEditorDraft("ls", selection: NSRange(location: 2, length: 0))

        fixture.session.toggle(draft.voice)
        try await waitUntil("recording") { draft.voice.isRecording }
        fixture.live.finalText = "docs"
        fixture.session.stop(draft.voice)
        try await waitUntil("settled") { draft.voice.phase == .idle }
        #expect(draft.text == "ls docs")
        #expect(draft.selection == NSRange(location: 7, length: 0))
        #expect(draft.voiceFocusRequests == 1)

        var delivered: String?
        fixture.session.toggle(draft.voice)
        try await waitUntil("recording again") { draft.voice.isRecording }
        fixture.live.finalText = "now"
        draft.sendVoice(using: fixture.session) { delivered = draft.text }
        try await waitUntil("delivered") { delivered != nil }
        #expect(delivered == "ls docs now", "Send runs once the text is in the draft")
    }

    @Test func shellDictationWaitsForCompositionAndStopsAtAPasswordLock() async throws {
        let fixture = try makeOnDeviceFixture()
        let draft = ShellComposerDraft()
        draft.applyEditorDraft("ab", selection: NSRange(location: 2, length: 0))
        draft.setEditorComposing(true)

        fixture.session.toggle(draft.voice)
        try await waitUntil("recording") { draft.voice.isRecording }
        fixture.live.finalText = "cd"
        fixture.session.stop(draft.voice)
        try await waitUntil("transcribing") { draft.voice.phase == .transcribing }
        try await Task.sleep(for: .milliseconds(30))
        #expect(draft.text == "ab", "marked text is left alone")
        draft.setEditorComposing(false)
        try await waitUntil("inserted") { draft.text == "ab cd" }
        try await waitUntil("settled") { draft.voice.phase == .idle }

        fixture.session.toggle(draft.voice)
        try await waitUntil("recording") { draft.voice.isRecording }
        draft.setPasswordLock(true)
        #expect(draft.voice.phase == .idle, "a password prompt drops the recording")
        #expect(draft.text == "ab cd")
        fixture.live.finalText = "secret"
        fixture.session.stop(draft.voice)
        try await Task.sleep(for: .milliseconds(30))
        #expect(draft.text == "ab cd", "nothing dictated lands while the Composer is locked")
    }

    @Test func textWaitsUntilTheInputMethodFinishesComposing() async throws {
        let fixture = try makeFixture(results: [.success("把测试跑一下")])
        let store = fixture.makeStore()
        store.applyEditorDraft("请ce", selection: NSRange(location: 3, length: 0))
        store.setEditorComposing(true)

        try await record(store, with: fixture)
        try await waitUntil("text arrived") { await fixture.transcriber.requests.count == 1 }
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.draft == "请ce", "marked text is left alone")
        #expect(store.voice.phase == .transcribing)
        #expect(!store.canSend)

        store.applyEditorDraft("请测", selection: NSRange(location: 2, length: 0))
        store.setEditorComposing(false)
        #expect(store.draft == "请测把测试跑一下")
        #expect(store.voice.phase == .idle)
    }

    @Test func aFailedUploadKeepsTheRecordingForRetry() async throws {
        let fixture = try makeFixture(results: [.failure(.network("offline")), .success("retry worked")])
        let store = fixture.makeStore()

        try await record(store, with: fixture)
        try await waitUntil("failed") { store.voice.failure != nil }
        let failure = try #require(store.voice.failure)
        #expect(failure.canRetry)
        #expect(failure.message == "Couldn't reach the speech service. offline")
        #expect(store.draft.isEmpty)
        #expect(store.canSend == false, "an empty draft still cannot send")

        fixture.session.retry(store.voice)
        try await waitUntil("inserted") { store.draft == "retry worked" }
        let requests = await fixture.transcriber.requests
        #expect(requests.map(\.audio) == [fixture.recorder.nextRecording.audio, fixture.recorder.nextRecording.audio])
    }

    @Test func aRejectedKeyPointsToVoiceInputSettings() async throws {
        let fixture = try makeFixture(results: [.failure(.unauthorized("Incorrect API key provided."))])
        let store = fixture.makeStore()

        try await record(store, with: fixture)
        try await waitUntil("failed") { store.voice.failure != nil }
        #expect(store.voice.failure?.opensVoiceInputSettings == true)
        store.replaceDraft(with: "typed instead")
        #expect(store.canSend, "a failure does not hold Send")
        store.voice.dismissFailure()
        #expect(store.voice.phase == .idle)
    }

    @Test func aDeniedMicrophoneSaysWhereToTurnItOn() async throws {
        let fixture = try makeFixture()
        fixture.recorder.permission = false
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        try await waitUntil("failed") { store.voice.failure != nil }
        #expect(store.voice.failure == .microphoneDenied)
        #expect(fixture.recorder.starts == 0)
    }

    @Test func aRecordingStoppedAtOnceIsNotSentAndEndsWithoutANotice() async throws {
        let fixture = try makeFixture(results: [.success("never")])
        fixture.recorder.nextRecording = VoiceRecording(audio: Data("tap".utf8), duration: 0.2)
        let store = fixture.makeStore()

        try await record(store, with: fixture)
        #expect(store.voice.phase == .idle)
        #expect(store.voice.failure == nil)
        #expect(await fixture.transcriber.requests.isEmpty)
    }

    @Test func aRecordingTheServiceHearsNothingInEndsWithoutANotice() async throws {
        let fixture = try makeFixture(results: [.failure(.emptyTranscript)])
        let store = fixture.makeStore()

        try await record(store, with: fixture)
        try await waitUntil("ended") { store.voice.phase == .idle }
        #expect(store.voice.failure == nil)
        #expect(store.draft.isEmpty)
        #expect(await fixture.transcriber.requests.count == 1)
    }

    @Test func theLastDetailLeavingDropsTextStillOnItsWay() async throws {
        let fixture = try makeFixture(results: [.success("too late")])
        let upload = ScriptedTransportCallGate()
        await fixture.transcriber.gate(using: upload)
        let store = fixture.makeStore()
        let composerSession = AgentComposerSession(composer: store)
        let detail = UUID()
        composerSession.detailDidAppear(detail)

        try await record(store, with: fixture)
        await upload.waitForEntry()
        await composerSession.detailDidDisappear(detail)?.value
        #expect(store.voice.phase == .idle)
        await upload.open()
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.draft.isEmpty)
        #expect(store.voice.phase == .idle)
    }

    @Test func aCancelDuringTheMicrophoneRequestNeverStartsRecording() async throws {
        let fixture = try makeFixture()
        let permission = ScriptedTransportCallGate()
        fixture.recorder.permissionGate = permission
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        await permission.waitForEntry()
        #expect(store.voice.phase == .starting)
        fixture.session.toggle(store.voice)
        #expect(store.voice.phase == .starting, "the mic waits; only the bar's Cancel ends it")
        store.voice.cancel()
        #expect(store.voice.phase == .idle)
        await permission.open()
        try await Task.sleep(for: .milliseconds(20))
        #expect(fixture.recorder.starts == 0)
        #expect(store.voice.phase == .idle)
    }

    @Test func aSecondTapWhileTheTextIsOnItsWayKeepsIt() async throws {
        let fixture = try makeFixture(results: [.success("keep this")])
        let upload = ScriptedTransportCallGate()
        await fixture.transcriber.gate(using: upload)
        let store = fixture.makeStore()

        try await record(store, with: fixture)
        await upload.waitForEntry()
        fixture.session.toggle(store.voice)
        #expect(store.voice.phase == .transcribing)
        await upload.open()
        try await waitUntil("inserted") { store.draft == "keep this" }
    }

    @Test func theBarFollowsTheMicrophoneOnlyWhileRecording() async throws {
        let fixture = try makeFixture(results: [.success("done")])
        let upload = ScriptedTransportCallGate()
        await fixture.transcriber.gate(using: upload)
        let store = fixture.makeStore()
        fixture.recorder.currentLevel = 0.6

        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        try await waitUntil("sampled") { store.voice.levels.count >= 3 }
        #expect(store.voice.levels.allSatisfy { $0 == 0.6 })

        fixture.session.toggle(store.voice)
        let heard = store.voice.levels
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.voice.levels == heard, "transcribing keeps what was heard and samples no more")
        #expect(store.voice.recordedDuration == fixture.recorder.nextRecording.duration)
        await upload.open()
        try await waitUntil("inserted") { store.draft == "done" }

        fixture.session.toggle(store.voice)
        #expect(store.voice.levels.isEmpty, "the next recording starts with a flat bar")
    }

    @Test func theLevelScaleRunsFromAQuietRoomToNearbySpeech() {
        #expect(SystemVoiceRecorder.level(decibels: -160) == 0)
        #expect(SystemVoiceRecorder.level(decibels: -50) == 0)
        #expect(SystemVoiceRecorder.level(decibels: -30) == 0.5)
        #expect(SystemVoiceRecorder.level(decibels: -10) == 1)
        #expect(SystemVoiceRecorder.level(decibels: 0) == 1)
    }

    @Test func anotherComposersMicStopsTheFirstIntoItsOwnDraft() async throws {
        let fixture = try makeFixture(results: [.success("for the first Agent")])
        let first = fixture.makeStore()
        let second = fixture.makeStore()

        fixture.session.toggle(first.voice)
        try await waitUntil("first recording") { first.voice.isRecording }
        fixture.session.toggle(second.voice)
        #expect(first.voice.phase == .transcribing)
        try await waitUntil("second recording") { second.voice.isRecording }
        try await waitUntil("first inserted") { first.draft == "for the first Agent" }
        #expect(second.draft.isEmpty)
        #expect(fixture.recorder.stops == 1)
    }

    @Test func leavingTheScreenOrTheSystemEndingARecordingSendsWhatWasHeard() async throws {
        let fixture = try makeFixture(results: [.success("left"), .success("ended")])
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        store.voice.composerDidLeaveScreen()
        try await waitUntil("inserted") { store.draft == "left" }

        fixture.session.toggle(store.voice)
        try await waitUntil("recording again") { store.voice.isRecording }
        fixture.recorder.onEnded?()
        try await waitUntil("inserted again") { store.draft == "left ended" }
    }

    @Test func savedKeywordsAndPromptGoWithTheRecording() async throws {
        let fixture = try makeFixture(results: [.success("done")])
        fixture.settings.setKeywords(from: "herdr, Heeler")
        fixture.settings.setPrompt("Instructions to a coding agent")
        let store = fixture.makeStore()

        try await record(store, with: fixture)
        try await waitUntil("inserted") { store.draft == "done" }
        let requests = await fixture.transcriber.requests
        #expect(requests.map(\.keywords) == [["herdr", "Heeler"]])
        #expect(requests.map(\.prompt) == ["Instructions to a coding agent"])
    }

    @Test func eachRecordingTakesTheMicrophoneChoiceAtItsStart() async throws {
        let fixture = try makeFixture(results: [.success("one"), .success("two")])
        let store = fixture.makeStore()

        try await record(store, with: fixture)
        try await waitUntil("first text") { store.draft == "one" }
        fixture.settings.setAlwaysUsesBuiltInMicrophone(true)
        try await record(store, with: fixture)
        try await waitUntil("second text") { store.draft.hasSuffix("two") }
        #expect(fixture.recorder.builtInMicrophoneStarts == [false, true])
    }

    @Test func directInputCancelsTheRecording() async throws {
        let fixture = try makeFixture()
        let store = fixture.makeStore()

        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        store.voice.cancel()
        #expect(store.voice.phase == .idle)
        #expect(fixture.recorder.cancels == 1)
        #expect(fixture.recorder.stops == 0)
    }

    private func record(_ store: AgentComposerStore, with fixture: Fixture) async throws {
        fixture.session.toggle(store.voice)
        try await waitUntil("recording") { store.voice.isRecording }
        fixture.session.toggle(store.voice)
    }

    private func waitUntil(
        _ comment: Comment,
        timeout: Duration = .seconds(20),
        sourceLocation: SourceLocation = #_sourceLocation,
        condition: () async -> Bool
    ) async throws {
        var budget = PollBudget(timeout)
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        #expect(await condition(), comment, sourceLocation: sourceLocation)
    }
}

@Suite("Voice Input spacing")
struct VoiceInputSpacingTests {
    struct SpacingCase: CustomTestStringConvertible, Sendable {
        let before: Character?
        let text: String
        let after: Character?
        let expected: String
        var testDescription: String { "\(before.map(String.init) ?? "∅")|\(text)|\(after.map(String.init) ?? "∅")" }
    }

    @Test(
        "Dictated text gets spaces only between words",
        arguments: [
            SpacingCase(before: "g", text: "and more", after: nil, expected: " and more"),
            SpacingCase(before: " ", text: "and more", after: nil, expected: "and more"),
            SpacingCase(before: ".", text: "Next", after: "x", expected: " Next "),
            SpacingCase(before: "a", text: ", then", after: nil, expected: ", then"),
            SpacingCase(before: "请", text: "run tests", after: nil, expected: "run tests"),
            SpacingCase(before: "x", text: "跑一下", after: "y", expected: "跑一下"),
            SpacingCase(before: nil, text: "start", after: "e", expected: "start "),
            SpacingCase(before: nil, text: "start", after: nil, expected: "start"),
        ])
    func spacing(_ spacingCase: SpacingCase) {
        #expect(
            VoiceInputSpacing.fitted(spacingCase.text, after: spacingCase.before, before: spacingCase.after)
                == spacingCase.expected)
    }
}

@MainActor
private final class FakeVoiceRecorder: VoiceRecorder {
    var onEnded: (@MainActor () -> Void)?
    var permission = true
    var permissionGate: ScriptedTransportCallGate?
    var nextRecording = VoiceRecording(audio: Data("RIFF-voice".utf8), duration: 3)
    var currentLevel = 0.0
    private(set) var starts = 0
    private(set) var builtInMicrophoneStarts: [Bool] = []
    private(set) var stops = 0
    private(set) var cancels = 0
    private(set) var hasAudioSink = false
    private var isRecording = false

    func requestPermission() async -> Bool {
        await permissionGate?.waitUntilOpen()
        return permission
    }

    func start(maxDuration _: TimeInterval, builtInMicrophone: Bool, onAudio: VoiceAudioSink?) throws {
        starts += 1
        builtInMicrophoneStarts.append(builtInMicrophone)
        hasAudioSink = onAudio != nil
        isRecording = true
    }

    func stop() throws -> VoiceRecording {
        stops += 1
        isRecording = false
        return nextRecording
    }

    func cancel() {
        if isRecording { cancels += 1 }
        isRecording = false
    }

    func level() -> Double {
        isRecording ? currentLevel : 0
    }
}

@MainActor
private final class FakeLiveTranscriber: VoiceStreamRecognizer {
    var startError: DeviceVoiceTranscriberError?
    var finalText = ""
    var finishError: (any Error)?
    var downloadGate: ScriptedTransportCallGate?
    private(set) var started: [(locale: String, keywords: [String])] = []
    private(set) var downloads: [String] = []
    private var onText: (@MainActor (VoiceHeard) -> Void)?
    private var language = ""
    private var keywords: [String] = []

    /// What the factory built this recognizer for.
    func listen(language: String, keywords: [String]) {
        self.language = language
        self.keywords = keywords
    }

    func start(onText: @escaping @MainActor (VoiceHeard) -> Void) async throws -> VoiceAudioSink {
        started.append((language, keywords))
        if let startError { throw startError }
        self.onText = onText
        return { _ in }
    }

    /// What the device has heard so far.
    func hear(_ heard: VoiceHeard) {
        onText?(heard)
    }

    func finish() async throws -> String {
        if let finishError { throw finishError }
        return finalText
    }

    func cancel() {}

    func downloadModel(language: String, progress: @escaping @MainActor (Double) -> Void) async throws {
        downloads.append(language)
        progress(0.5)
        await downloadGate?.waitUntilOpen()
    }
}

private actor ScriptedTranscriber {
    private(set) var requests: [VoiceTranscriptionRequest] = []
    private var results: [Result<String, VoiceTranscriptionError>]
    private var gate: ScriptedTransportCallGate?

    init(results: [Result<String, VoiceTranscriptionError>]) {
        self.results = results
    }

    func gate(using gate: ScriptedTransportCallGate) {
        self.gate = gate
    }

    func transcribe(_ request: VoiceTranscriptionRequest) async throws -> String {
        requests.append(request)
        let gate = gate
        self.gate = nil
        await gate?.waitUntilOpen()
        guard !results.isEmpty else { throw VoiceTranscriptionError.unreadableResponse }
        return try results.removeFirst().get()
    }
}


@MainActor
@Suite("Voice Input in a question card's answer field")
struct CardAnswerVoiceTests {
    @MainActor
    private final class Field {
        var text = ""
        var sends = 0
    }

    private func makeSession() throws -> (VoiceInputSession, FakeLiveTranscriber) {
        let settings = VoiceInputSettings(defaults: InMemoryUserDefaults(), secrets: InMemorySecretStore())
        settings.saveOnDevice(language: "en-US")
        let live = FakeLiveTranscriber()
        let session = VoiceInputSession(
            settings: settings, recorder: FakeVoiceRecorder(),
            recognizers: VoiceRecognizers(
                upload: { _ in "" },
                connect: { _ in throw VoiceTranscriptionError.emptyTranscript },
                onDevice: { language, keywords in
                    live.listen(language: language, keywords: keywords)
                    return live
                },
                installOnDeviceModel: { _, _ in }),
            sleep: { _ in try await Task.sleep(for: .milliseconds(1)) })
        return (session, live)
    }

    private func bound(_ answer: CardAnswerVoice, to field: Field, sendable: Bool = true) {
        if sendable {
            answer.bind(read: { field.text }, write: { field.text = $0 }, send: { field.sends += 1 })
        } else {
            answer.bind(read: { field.text }, write: { field.text = $0 }, send: nil)
        }
    }

    @Test func stopPutsTheWordsAtTheEndOfTheField() async throws {
        let (session, live) = try makeSession()
        let answer = CardAnswerVoice()
        let field = Field()
        field.text = "Use the"
        bound(answer, to: field)

        session.toggle(answer.voice)
        try await waitUntil("recording") { answer.voice.isRecording }
        live.hear(VoiceHeard(settled: "second option", revising: ""))
        live.finalText = "second option"
        session.stop(answer.voice)
        try await waitUntil("landed") { answer.voice.phase == .idle }

        #expect(field.text == "Use the second option")
        #expect(field.sends == 0, "Stop sends nothing")
    }

    @Test func sendWaitsForTheLastWordsThenSendsTheFieldOnce() async throws {
        let (session, live) = try makeSession()
        let answer = CardAnswerVoice()
        let field = Field()
        bound(answer, to: field)

        session.toggle(answer.voice)
        try await waitUntil("recording") { answer.voice.isRecording }
        live.hear(VoiceHeard(settled: "go with A", revising: ""))
        live.finalText = "go with A"
        answer.sendVoice(using: session)
        #expect(answer.voice.sendsWhenSettled)
        try await waitUntil("sent") { field.sends == 1 }

        #expect(field.text == "go with A", "the text is in the field before Send acts")
        #expect(answer.voice.phase == .idle)
    }

    @Test func aFieldWithoutSendKeepsTheTextAndSendsNothing() async throws {
        let (session, live) = try makeSession()
        let answer = CardAnswerVoice()
        let field = Field()
        bound(answer, to: field, sendable: false)

        session.toggle(answer.voice)
        try await waitUntil("recording") { answer.voice.isRecording }
        live.hear(VoiceHeard(settled: "ten", revising: ""))
        live.finalText = "ten"
        answer.sendVoice(using: session)
        try await waitUntil("landed") { answer.voice.phase == .idle }

        #expect(field.text == "ten")
        #expect(field.sends == 0)
    }

    @Test func aCardThatLeavesDropsTheRecordingAndTouchesNoField() async throws {
        let (session, live) = try makeSession()
        let answer = CardAnswerVoice()
        let field = Field()
        field.text = "kept"
        bound(answer, to: field)

        session.toggle(answer.voice)
        try await waitUntil("recording") { answer.voice.isRecording }
        live.hear(VoiceHeard(settled: "lost", revising: ""))
        answer.cardDidLeave()

        #expect(answer.voice.phase == .idle)
        #expect(field.text == "kept")
        #expect(field.sends == 0)
    }

    @Test func eachFieldHasItsOwnRecordingState() {
        let first = CardAnswerVoice()
        let second = CardAnswerVoice()
        #expect(first.voice !== second.voice)
    }

    private func waitUntil(
        _ comment: Comment,
        timeout: Duration = .seconds(20),
        sourceLocation: SourceLocation = #_sourceLocation,
        condition: () async -> Bool
    ) async throws {
        var budget = PollBudget(timeout)
        while budget.hasTimeLeft {
            if await condition() { return }
            try await budget.nextPoll()
        }
        #expect(await condition(), comment, sourceLocation: sourceLocation)
    }
}
