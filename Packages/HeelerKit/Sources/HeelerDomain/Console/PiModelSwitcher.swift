import Foundation
import Observation
import HeelerCore
import HeelerChatCore

@MainActor
@Observable
package final class PiModelSwitcher {
    package enum Phase: Equatable, Sendable {
        case loading
        case ready
        case needsUpdate
        case failed(String)
    }

    package let sessionID: String
    package private(set) var phase = Phase.loading
    package private(set) var state: PiModelSwitch.State?
    package private(set) var pending: PiModelSwitch.Request?
    package private(set) var isApplying = false

    @ObservationIgnored private let run: @Sendable (Data) async throws -> String

    package init(sessionID: String, run: @escaping @Sendable (Data) async throws -> String) {
        self.sessionID = sessionID
        self.run = run
    }

    package func refresh() async {
        do {
            let output = try await run(PiModelSwitch.readScript(sessionID: sessionID))
            switch PiModelSwitch.read(stdout: output) {
            case .ready(let next):
                state = next
                phase = .ready
            case .absent:
                state = nil
                phase = .needsUpdate
            case .unknown:
                if state == nil { phase = .failed(String(localized: "The Host did not answer.")) }
            }
        } catch {
            if state == nil { phase = .failed(Self.describe(error)) }
        }
    }

    package func choose(model: PiModelSwitch.Model, isIdle: Bool) async {
        var request = pending ?? PiModelSwitch.Request()
        request.model = model
        await submit(request, isIdle: isIdle)
    }

    package func choose(thinking: String, isIdle: Bool) async {
        var request = pending ?? PiModelSwitch.Request()
        request.thinking = thinking
        await submit(request, isIdle: isIdle)
    }

    package func agentBecameIdle() async {
        guard !isApplying else { return }
        if let queued = pending {
            pending = nil
            await apply(queued)
        } else {
            await refresh()
        }
    }

    private func submit(_ request: PiModelSwitch.Request, isIdle: Bool) async {
        guard isIdle, !isApplying else {
            pending = request
            return
        }
        pending = nil
        await apply(request)
    }

    private func apply(_ initialRequest: PiModelSwitch.Request) async {
        guard !isApplying else { return }
        isApplying = true
        defer { isApplying = false }
        var current: PiModelSwitch.Request? = initialRequest
        while let request = current {
            current = nil
            do {
                let output = try await run(PiModelSwitch.switchScript(sessionID: sessionID, request: request))
                switch PiModelSwitch.outcome(stdout: output) {
                case .delivered:
                    await refresh()
                    if let queued = pending {
                        pending = nil
                        current = queued
                    }
                case .busy:
                    var merged = request
                    if let newerModel = pending?.model { merged.model = newerModel }
                    if let newerThinking = pending?.thinking { merged.thinking = newerThinking }
                    pending = merged
                case .absent:
                    pending = nil
                    state = nil
                    phase = .needsUpdate
                case .refused(let code, let reason):
                    pending = nil
                    await refresh()
                    if phase != .needsUpdate {
                        phase = .failed(Self.message(code: code, reason: reason))
                    }
                case .unknown:
                    pending = nil
                    phase = .failed(String(localized: "The Agent did not confirm the change."))
                }
            } catch {
                pending = nil
                phase = .failed(Self.describe(error))
            }
        }
    }

    package static func describe(_ error: any Error) -> String {
        (error as? TransportError)?.presentation.message ?? error.localizedDescription
    }

    package static func message(code: String, reason: String?) -> String {
        switch code {
        case "no_credentials": String(localized: "That model has no API key on this Host.")
        case "unsupported_thinking": String(localized: "This version can't change the thinking level.")
        default: reason ?? String(localized: "The Agent refused the change.")
        }
    }

    package func dismissFailure() {
        if case .failed = phase { phase = state == nil ? .loading : .ready }
    }
}
