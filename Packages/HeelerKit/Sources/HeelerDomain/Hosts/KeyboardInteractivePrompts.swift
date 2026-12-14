import Foundation
import Observation
import HeelerCore

@MainActor
@Observable
package final class KeyboardInteractivePrompts {
    package static let shared = KeyboardInteractivePrompts()

    package struct Request: Identifiable {
        package let id: UUID
        package let hostName: String
        package let challenge: KeyboardInteractiveChallenge
        fileprivate let signIn: SignIn?
        fileprivate let continuation: CheckedContinuation<[String]?, Never>

        package var canRemember: Bool {
            signIn != nil && !challenge.prompts.isEmpty && challenge.prompts.allSatisfy(\.echo)
        }
    }

    fileprivate struct SignIn: Hashable {
        let id: UUID
        let endpoint: SecondFactorEndpoint
    }

    package private(set) var requests: [Request] = []
    private var saved: [String: [String: [String]]]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var signInsUnderWay: Set<SignIn> = []
    @ObservationIgnored private var answeredFromSaved: [SignIn: Set<String>] = [:]
    @ObservationIgnored private var answersToSave: [SignIn: [String: [String]]] = [:]
    @ObservationIgnored private var waiters: [UUID: (endpoints: Set<SecondFactorEndpoint>, continuation: CheckedContinuation<Void, Never>)] = [:]

    private static let savedAnswersKey = "keyboardInteractive.savedAnswers"

    package var current: Request? { requests.first }

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        saved =
            defaults.data(forKey: Self.savedAnswersKey)
            .flatMap { try? JSONDecoder().decode([String: [String: [String]]].self, from: $0) } ?? [:]
    }

    package func ask(
        _ challenge: KeyboardInteractiveChallenge, hostName: String, signInID: UUID? = nil
    ) async -> [String]? {
        let signIn = signInID.flatMap { id in challenge.endpoint.map { SignIn(id: id, endpoint: $0) } }
        if let signIn {
            if signInsUnderWay.insert(signIn).inserted {
                answeredFromSaved[signIn] = []
            }
            let question = Self.question(challenge)
            if let saved = saved[signIn.endpoint.key]?[question], saved.count == challenge.prompts.count {
                if answeredFromSaved[signIn, default: []].insert(question).inserted {
                    return saved
                }
                forget(question, at: signIn.endpoint)
            }
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: nil) }
                requests.append(
                    Request(
                        id: id, hostName: hostName, challenge: challenge, signIn: signIn,
                        continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor in self.answer(id, with: nil) }
        }
    }

    package func answer(_ id: Request.ID, with answers: [String]?, remembering: Bool = false) {
        guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
        let request = requests.remove(at: index)
        if let answers, remembering, request.canRemember, let signIn = request.signIn,
            signInsUnderWay.contains(signIn)
        {
            answersToSave[signIn, default: [:]][Self.question(request.challenge)] = answers
        }
        request.continuation.resume(returning: answers)
    }

    package func signInDidFinish(_ signInID: UUID, at endpoint: SecondFactorEndpoint, _ outcome: SecondFactorOutcome) {
        let signIn = SignIn(id: signInID, endpoint: endpoint)
        guard signInsUnderWay.remove(signIn) != nil else { return }
        let fromSaved = answeredFromSaved.removeValue(forKey: signIn) ?? []
        let toSave = answersToSave.removeValue(forKey: signIn) ?? [:]
        switch outcome {
        case .succeeded:
            if !toSave.isEmpty {
                saved[endpoint.key, default: [:]].merge(toSave) { _, new in new }
                persist()
            }
        case .failed:
            for question in fromSaved {
                forget(question, at: endpoint)
            }
        case .abandoned:
            break
        }
        releaseWaiters()
    }

    package func isSigningIn(to endpoints: Set<SecondFactorEndpoint>) -> Bool {
        signInsUnderWay.contains { endpoints.contains($0.endpoint) }
    }

    @discardableResult
    package func waitForSignIns(
        to endpoints: Set<SecondFactorEndpoint>, timeout: Duration = .seconds(130)
    ) async -> Bool {
        guard isSigningIn(to: endpoints) else { return false }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, isSigningIn(to: endpoints) else { return continuation.resume() }
                waiters[id] = (endpoints, continuation)
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: timeout)
                    self?.waiters.removeValue(forKey: id)?.continuation.resume()
                }
            }
        } onCancel: {
            Task { @MainActor in self.waiters.removeValue(forKey: id)?.continuation.resume() }
        }
        return true
    }

    package func savedAnswers(for endpoints: Set<SecondFactorEndpoint>) -> [[String]] {
        endpoints.sorted { $0.key < $1.key }.flatMap { endpoint in
            (saved[endpoint.key] ?? [:]).sorted { $0.key < $1.key }.map(\.value)
        }
    }

    package func forgetSavedAnswers(for endpoints: Set<SecondFactorEndpoint>) {
        var changed = false
        for endpoint in endpoints where saved.removeValue(forKey: endpoint.key) != nil {
            changed = true
        }
        if changed { persist() }
    }

    private func forget(_ question: String, at endpoint: SecondFactorEndpoint) {
        guard saved[endpoint.key]?.removeValue(forKey: question) != nil else { return }
        if saved[endpoint.key]?.isEmpty == true {
            saved.removeValue(forKey: endpoint.key)
        }
        persist()
    }

    private func persist() {
        if saved.isEmpty {
            defaults.removeObject(forKey: Self.savedAnswersKey)
        } else if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: Self.savedAnswersKey)
        }
    }

    private func releaseWaiters() {
        for (id, waiter) in waiters where !isSigningIn(to: waiter.endpoints) {
            waiters.removeValue(forKey: id)
            waiter.continuation.resume()
        }
    }

    private static func question(_ challenge: KeyboardInteractiveChallenge) -> String {
        ([challenge.name, challenge.instruction] + challenge.prompts.map { "\($0.echo ? 1 : 0)\($0.text)" })
            .joined(separator: "\u{1F}")
    }
}

extension HostKeyPolicy {
    package func answeringKeyboardInteractive(hostName: String) -> HostKeyPolicy {
        var policy = self
        let signInID = UUID()
        policy.answerKeyboardInteractive = { challenge in
            await KeyboardInteractivePrompts.shared.ask(challenge, hostName: hostName, signInID: signInID)
        }
        policy.keyboardInteractiveDidFinish = { endpoint, outcome in
            await KeyboardInteractivePrompts.shared.signInDidFinish(signInID, at: endpoint, outcome)
        }
        return policy
    }
}

extension Host {
    package var secondFactorEndpoints: Set<SecondFactorEndpoint> {
        Set(
            routes.flatMap { route -> [SecondFactorEndpoint] in
                var endpoints = [SecondFactorEndpoint(username: username, host: route.address, port: route.port)]
                if route.usesJumpHost {
                    endpoints.append(
                        SecondFactorEndpoint(
                            username: jumpUsername(on: route), host: route.jumpAddress, port: route.jumpPort))
                }
                return endpoints
            })
    }
}
