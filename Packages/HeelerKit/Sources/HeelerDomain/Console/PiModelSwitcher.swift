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

    @ObservationIgnored private let read: @Sendable () async throws -> PiModelSwitch.Read
    @ObservationIgnored private let send: @Sendable (PiModelSwitch.Request) async throws -> PiModelSwitch.Outcome

    package init(
        sessionID: String,
        read: @escaping @Sendable () async throws -> PiModelSwitch.Read,
        send: @escaping @Sendable (PiModelSwitch.Request) async throws -> PiModelSwitch.Outcome
    ) {
        self.sessionID = sessionID
        self.read = read
        self.send = send
    }

    package func refresh() async {
        do {
            switch try await read() {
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
        if !isApplying, state?.current == model {
            request.model = nil
            if request.thinking == state?.thinking {
                request.thinking = nil
            }
        } else {
            request.model = model
        }
        await submit(request, isIdle: isIdle)
    }

    package func choose(thinking: String, isIdle: Bool) async {
        var request = pending ?? PiModelSwitch.Request()
        if !isApplying, request.model == nil, state?.thinking == thinking {
            request.thinking = nil
        } else {
            request.thinking = thinking
        }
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
        guard request.model != nil || request.thinking != nil else {
            pending = nil
            return
        }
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
        var unresolvedFailure: (request: PiModelSwitch.Request, message: String)?
        while let request = current {
            current = nil
            do {
                switch try await send(request) {
                case .delivered:
                    await refresh()
                    if phase == .needsUpdate {
                        pending = nil
                        unresolvedFailure = nil
                    } else {
                        if let failure = unresolvedFailure,
                            (failure.request.model != nil && request.model == nil)
                                || (failure.request.thinking != nil && request.thinking == nil)
                        {
                            phase = .failed(failure.message)
                        } else {
                            unresolvedFailure = nil
                        }
                        if let queued = pending {
                            pending = nil
                            current = queued
                        }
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
                    await refresh()
                    if phase == .needsUpdate {
                        pending = nil
                    } else {
                        let message = Self.message(code: code, reason: reason)
                        phase = .failed(message)
                        if let queued = pending {
                            pending = nil
                            unresolvedFailure = (request, message)
                            current = queued
                        }
                    }
                case .unknown:
                    let message = String(localized: "The Agent did not confirm the change.")
                    phase = .failed(message)
                    if let queued = pending {
                        pending = nil
                        unresolvedFailure = (request, message)
                        current = queued
                    }
                }
            } catch {
                let message = Self.describe(error)
                phase = .failed(message)
                if let queued = pending {
                    pending = nil
                    unresolvedFailure = (request, message)
                    current = queued
                }
            }
        }
    }

    package static func describe(_ error: any Error) -> String {
        (error as? TransportError)?.presentation.message ?? error.localizedDescription
    }

    package static func message(code: String, reason: String?) -> String {
        switch code {
        case "no_credentials": String(localized: "That model has no API key on this Host.")
        case "not_found": String(localized: "That model is no longer available on this Host.")
        case "unsupported_level": String(localized: "That model doesn't support this thinking level.")
        case "unsupported_thinking": String(localized: "This version can't change the thinking level.")
        default: reason ?? String(localized: "The Agent refused the change.")
        }
    }

    package func dismissFailure() {
        if case .failed = phase { phase = state == nil ? .loading : .ready }
    }
}
