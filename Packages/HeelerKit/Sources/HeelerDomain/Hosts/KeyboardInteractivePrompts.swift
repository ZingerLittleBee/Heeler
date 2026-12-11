import Foundation
import Observation
import HeelerCore

/// The second login steps waiting for the user (#1182): a Host whose server
/// asks for Duo or a one-time code after accepting the key. The app shows
/// the first request; the rest wait their turn.
@MainActor
@Observable
package final class KeyboardInteractivePrompts {
    package static let shared = KeyboardInteractivePrompts()

    package struct Request: Identifiable {
        package let id: UUID
        package let hostName: String
        package let challenge: KeyboardInteractiveChallenge
        fileprivate let continuation: CheckedContinuation<[String]?, Never>
    }

    package private(set) var requests: [Request] = []

    package var current: Request? { requests.first }

    package init() {}

    /// Waits for the user's answers to `challenge`; nil when they cancel or
    /// the asking task is cancelled, which also withdraws the request.
    package func ask(_ challenge: KeyboardInteractiveChallenge, hostName: String) async -> [String]? {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { return continuation.resume(returning: nil) }
                requests.append(
                    Request(id: id, hostName: hostName, challenge: challenge, continuation: continuation))
            }
        } onCancel: {
            Task { @MainActor in self.answer(id, with: nil) }
        }
    }

    /// Answers request `id`, or cancels it with nil.
    package func answer(_ id: Request.ID, with answers: [String]?) {
        guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
        requests.remove(at: index).continuation.resume(returning: answers)
    }
}

extension HostKeyPolicy {
    package func answeringKeyboardInteractive(hostName: String) -> HostKeyPolicy {
        var policy = self
        policy.answerKeyboardInteractive = { challenge in
            await KeyboardInteractivePrompts.shared.ask(challenge, hostName: hostName)
        }
        return policy
    }
}
