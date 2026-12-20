import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
@testable import HeelerDomain

@MainActor
struct PiModelSwitcherTests {
    private final class Host: @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [String]
        private(set) var scripts: [String] = []

        init(_ replies: [String]) { self.replies = replies }

        func run(_ script: Data) throws -> String {
            lock.lock()
            defer { lock.unlock() }
            scripts.append(String(decoding: script, as: UTF8.self))
            return replies.isEmpty ? "" : replies.removeFirst()
        }
    }

    private static let state =
        #"HEELER_PIM_STATE\#n{"models":[{"provider":"a","id":"x","name":"X"},{"provider":"b","id":"y","name":"Y"}],"current":{"provider":"a","id":"x"},"thinking":"low","levels":["low","high"],"canSetThinking":true}"# + "\n"
    private static let stateAfter =
        #"HEELER_PIM_STATE\#n{"models":[{"provider":"a","id":"x","name":"X"},{"provider":"b","id":"y","name":"Y"}],"current":{"provider":"b","id":"y"},"thinking":"low","levels":["low","high"],"canSetThinking":true}"# + "\n"
    private static let ok = "HEELER_PIM_RESULT\n{\"ok\":true}\n"
    private let y = PiModelSwitch.Model(provider: "b", id: "y", name: "Y")

    private func switcher(_ replies: [String]) -> (PiModelSwitcher, Host) {
        let host = Host(replies)
        return (PiModelSwitcher(sessionID: "s1") { try host.run($0) }, host)
    }

    @Test func refreshLoadsTheState() async {
        let (switcher, _) = switcher([Self.state])
        await switcher.refresh()
        #expect(switcher.phase == .ready)
        #expect(switcher.state?.current?.key == "a/x")
    }

    @Test func aMissingBridgeAsksForAnUpdate() async {
        let (switcher, _) = switcher(["HEELER_PIM_ABSENT\n"])
        await switcher.refresh()
        #expect(switcher.phase == .needsUpdate)
        #expect(switcher.state == nil)
    }

    @Test func aChoiceAtIdleSwitchesAndRereadsTheModel() async {
        let (switcher, host) = switcher([Self.state, Self.ok, Self.stateAfter])
        await switcher.refresh()
        await switcher.choose(model: y, isIdle: true)
        #expect(switcher.state?.current?.key == "b/y")
        #expect(switcher.pending == nil)
        #expect(host.scripts.count == 3)
        #expect(host.scripts[1].contains(#""modelId":"y""#))
    }

    @Test func aChoiceWhileWorkingWaitsForIdleAndSendsNothing() async {
        let (switcher, host) = switcher([Self.state, Self.ok, Self.stateAfter])
        await switcher.refresh()
        await switcher.choose(model: y, isIdle: false)
        #expect(switcher.pending?.model == y)
        #expect(host.scripts.count == 1)
        await switcher.agentBecameIdle()
        #expect(switcher.pending == nil)
        #expect(switcher.state?.current?.key == "b/y")
    }

    @Test func aModelAndAThinkingChoiceWhileWorkingGoTogether() async {
        let (switcher, host) = switcher([Self.state, Self.ok, Self.stateAfter])
        await switcher.refresh()
        await switcher.choose(model: y, isIdle: false)
        await switcher.choose(thinking: "high", isIdle: false)
        await switcher.agentBecameIdle()
        #expect(host.scripts[1].contains(#""thinking":"high""#))
        #expect(host.scripts[1].contains(#""modelId":"y""#))
    }

    @Test func aBusyAnswerKeepsTheChoicePending() async {
        let (switcher, _) = switcher([Self.state, "HEELER_PIM_RESULT\n{\"ok\":false,\"code\":\"busy\"}\n"])
        await switcher.refresh()
        await switcher.choose(model: y, isIdle: true)
        #expect(switcher.pending?.model == y)
        #expect(switcher.phase == .ready)
    }

    @Test func aRefusalIsShownAndClearsThePick() async {
        let refusal = "HEELER_PIM_RESULT\n{\"ok\":false,\"code\":\"no_credentials\"}\n"
        let (switcher, _) = switcher([Self.state, refusal])
        await switcher.refresh()
        await switcher.choose(model: y, isIdle: true)
        #expect(switcher.pending == nil)
        #expect(switcher.phase == .failed(PiModelSwitcher.message(code: "no_credentials", reason: nil)))
        switcher.dismissFailure()
        #expect(switcher.phase == .ready)
    }

    @Test func aRefusalRefreshesStateFromTheHost() async {
        let refusal = "HEELER_PIM_RESULT\n{\"ok\":false,\"code\":\"unsupported_level\"}\n"
        let hostState =
            #"HEELER_PIM_STATE\#n{"models":[{"provider":"a","id":"x","name":"X"},{"provider":"b","id":"y","name":"Y"}],"current":{"provider":"b","id":"y"},"thinking":"medium","levels":["off","low","medium","high"],"canSetThinking":true}"# + "\n"
        let (switcher, host) = switcher([Self.state, refusal, hostState])
        await switcher.refresh()
        await switcher.choose(thinking: "max", isIdle: true)
        #expect(switcher.pending == nil)
        #expect(switcher.state?.current?.key == "b/y")
        #expect(switcher.state?.thinking == "medium")
        #expect(switcher.state?.levels == ["off", "low", "medium", "high"])
        #expect(switcher.phase == .failed(PiModelSwitcher.message(code: "unsupported_level", reason: nil)))
        #expect(
            PiModelSwitcher.message(code: "unsupported_level", reason: nil)
                != PiModelSwitcher.message(code: "refused", reason: nil))
        #expect(host.scripts.count == 3)
        switcher.dismissFailure()
        #expect(switcher.phase == .ready)
    }

    @Test func aBridgeThatVanishedAsksForAnUpdate() async {
        let (switcher, _) = switcher([Self.state, "HEELER_PIM_ABSENT\n"])
        await switcher.refresh()
        await switcher.choose(model: y, isIdle: true)
        #expect(switcher.phase == .needsUpdate)
    }

    @Test func aHostThatCannotRunTheBridgeIsExplainedInPlainWords() async {
        let switcher = PiModelSwitcher(sessionID: "s1") { _ in
            throw TransportError.hostFeatureUnavailable(feature: "Chat")
        }
        await switcher.refresh()
        guard case .failed(let message) = switcher.phase else {
            Issue.record("not failed")
            return
        }
        #expect(message == TransportError.hostFeatureUnavailable(feature: "Chat").presentation.message)
    }

    @Test func aThinkingChoiceMadeWhileAModelSwitchIsInFlightIsNotLost() async {
        actor Gate {
            private var entered: CheckedContinuation<Void, Never>?
            private var hasEntered = false
            private var release: CheckedContinuation<Void, Never>?
            private var hasReleased = false

            func enterAndWait() async {
                hasEntered = true
                entered?.resume()
                entered = nil
                if hasReleased { return }
                await withCheckedContinuation { release = $0 }
            }

            func waitUntilEntered() async {
                if hasEntered { return }
                await withCheckedContinuation { entered = $0 }
            }

            func open() {
                hasReleased = true
                release?.resume()
                release = nil
            }
        }

        let stateFinal =
            #"HEELER_PIM_STATE\#n{"models":[{"provider":"a","id":"x","name":"X"},{"provider":"b","id":"y","name":"Y"}],"current":{"provider":"b","id":"y"},"thinking":"high","levels":["low","high"],"canSetThinking":true}"# + "\n"
        let gate = Gate()
        let host = Host([Self.state, Self.ok, Self.stateAfter, Self.ok, stateFinal])
        let switcher = PiModelSwitcher(sessionID: "s1") { script in
            let text = String(decoding: script, as: UTF8.self)
            if text.contains(#""modelId":"y""#) {
                await gate.enterAndWait()
            }
            return try host.run(script)
        }
        await switcher.refresh()

        let first = Task { await switcher.choose(model: y, isIdle: true) }
        await gate.waitUntilEntered()
        await switcher.choose(thinking: "high", isIdle: true)
        #expect(switcher.pending?.thinking == "high")

        await gate.open()
        await first.value

        #expect(switcher.pending == nil)
        #expect(switcher.state?.current?.key == "b/y")
        #expect(switcher.state?.thinking == "high")
        #expect(host.scripts.contains { $0.contains(#""thinking":"high""#) })
    }

    @Test func aModelChangedOnTheHostShowsAfterTheAgentBecomesIdle() async {
        let (switcher, host) = switcher([Self.state, Self.stateAfter])
        await switcher.refresh()
        #expect(switcher.state?.current?.key == "a/x")

        await switcher.agentBecameIdle()
        #expect(switcher.state?.current?.key == "b/y")
        #expect(host.scripts.count == 2)
    }

    @Test func anUnavailableModelRefreshesTheMenuInsteadOfAskingForAnUpdate() async {
        let refusal = "HEELER_PIM_RESULT\n{\"ok\":false,\"code\":\"not_found\"}\n"
        let refreshed =
            #"HEELER_PIM_STATE\#n{"models":[{"provider":"a","id":"x","name":"X"}],"current":{"provider":"a","id":"x"},"thinking":"low","levels":["low","high"],"canSetThinking":true}"# + "\n"
        let (switcher, host) = switcher([Self.state, refusal, refreshed])
        await switcher.refresh()
        await switcher.choose(model: y, isIdle: true)
        #expect(switcher.pending == nil)
        #expect(switcher.state?.models.map(\.key) == ["a/x"])
        #expect(switcher.phase == .failed(PiModelSwitcher.message(code: "not_found", reason: nil)))
        #expect(host.scripts.count == 3)
    }

    @Test func aChoiceQueuedDuringARefusedRequestIsStillSent() async {
        actor Gate {
            private var entered: CheckedContinuation<Void, Never>?
            private var hasEntered = false
            private var release: CheckedContinuation<Void, Never>?
            private var hasReleased = false

            func enterAndWait() async {
                hasEntered = true
                entered?.resume()
                entered = nil
                if hasReleased { return }
                await withCheckedContinuation { release = $0 }
            }

            func waitUntilEntered() async {
                if hasEntered { return }
                await withCheckedContinuation { entered = $0 }
            }

            func open() {
                hasReleased = true
                release?.resume()
                release = nil
            }
        }

        let refusal = "HEELER_PIM_RESULT\n{\"ok\":false,\"code\":\"no_credentials\"}\n"
        let stateHigh =
            #"HEELER_PIM_STATE\#n{"models":[{"provider":"a","id":"x","name":"X"},{"provider":"b","id":"y","name":"Y"}],"current":{"provider":"a","id":"x"},"thinking":"high","levels":["low","high"],"canSetThinking":true}"# + "\n"
        let gate = Gate()
        let host = Host([Self.state, refusal, Self.state, Self.ok, stateHigh])
        let switcher = PiModelSwitcher(sessionID: "s1") { script in
            let text = String(decoding: script, as: UTF8.self)
            if text.contains(#""modelId":"y""#) {
                await gate.enterAndWait()
            }
            return try host.run(script)
        }
        await switcher.refresh()

        let first = Task { await switcher.choose(model: y, isIdle: true) }
        await gate.waitUntilEntered()
        await switcher.choose(thinking: "high", isIdle: true)
        #expect(switcher.pending?.thinking == "high")

        await gate.open()
        await first.value

        #expect(switcher.pending == nil)
        #expect(switcher.state?.current?.key == "a/x")
        #expect(switcher.state?.thinking == "high")
        #expect(switcher.phase == .failed(PiModelSwitcher.message(code: "no_credentials", reason: nil)))
        #expect(host.scripts.contains { $0.contains(#""thinking":"high""#) })
    }

    @Test func aPendingChoiceDispatchesWhenLoadedIdle() async {
        let (switcher, host) = switcher([Self.ok, Self.stateAfter])
        await switcher.choose(model: y, isIdle: false)
        #expect(switcher.pending?.model == y)
        #expect(host.scripts.isEmpty)

        await switcher.agentBecameIdle()
        #expect(switcher.pending == nil)
        #expect(switcher.state?.current?.key == "b/y")
        #expect(host.scripts.count == 2)
        #expect(host.scripts[0].contains(#""modelId":"y""#))
    }

    @Test func pickingTheCurrentValueLeavesNoSpuriousPendingChoice() async {
        let (switcher, host) = switcher([Self.state])
        await switcher.refresh()
        let x = PiModelSwitch.Model(provider: "a", id: "x", name: "X")

        await switcher.choose(model: x, isIdle: false)
        #expect(switcher.pending == nil)
        await switcher.choose(thinking: "low", isIdle: false)
        #expect(switcher.pending == nil)

        await switcher.choose(model: y, isIdle: false)
        await switcher.choose(thinking: "high", isIdle: false)
        #expect(switcher.pending == PiModelSwitch.Request(model: y, thinking: "high"))

        await switcher.choose(model: x, isIdle: false)
        #expect(switcher.pending == PiModelSwitch.Request(model: nil, thinking: "high"))

        await switcher.choose(thinking: "low", isIdle: false)
        #expect(switcher.pending == nil)

        await switcher.choose(model: y, isIdle: false)
        await switcher.choose(thinking: "low", isIdle: false)
        #expect(switcher.pending == PiModelSwitch.Request(model: y, thinking: "low"))
        await switcher.choose(model: x, isIdle: false)
        #expect(switcher.pending == nil)
        #expect(host.scripts.count == 1)
    }
}
