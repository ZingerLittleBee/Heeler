import Foundation

/// An unknown host key awaiting the user's trust decision on first connect.
package struct HostKeyCandidate: Sendable, Equatable {
    package let host: String
    package let port: Int
    package let fingerprint: HostKeyFingerprint

    package init(host: String, port: Int, fingerprint: HostKeyFingerprint) {
        self.host = host
        self.port = port
        self.fingerprint = fingerprint
    }
}

package struct SecondFactorEndpoint: Hashable, Sendable {
    package let username: String
    package let host: String
    package let port: Int

    package init(username: String, host: String, port: Int) {
        self.username = username.trimmingCharacters(in: .whitespaces)
        self.host = host.trimmingCharacters(in: .whitespaces).lowercased()
        self.port = port
    }

    package var key: String { "\(username)@\(host):\(port)" }
}

package enum SecondFactorOutcome: Sendable, Equatable {
    case succeeded
    case failed
    case abandoned
}

package struct KeyboardInteractiveChallenge: Sendable, Equatable {
    package struct Prompt: Sendable, Equatable {
        package let text: String
        package let echo: Bool

        package init(text: String, echo: Bool) {
            self.text = text
            self.echo = echo
        }
    }

    package let name: String
    package let instruction: String
    package let prompts: [Prompt]
    package let jumpHost: String?
    package let endpoint: SecondFactorEndpoint?

    package init(
        name: String,
        instruction: String,
        prompts: [Prompt],
        jumpHost: String? = nil,
        endpoint: SecondFactorEndpoint? = nil
    ) {
        self.name = name
        self.instruction = instruction
        self.prompts = prompts
        self.jumpHost = jumpHost
        self.endpoint = endpoint
    }
}

/// Where a hop's trusted host-key fingerprints live in `KnownHostsStore`.
package enum HostKeyTrust: Sendable, Equatable {
    /// Keyed by the endpoint dialled, as OpenSSH's known_hosts is: Jump
    /// Hosts, and connections not made for a catalog Host.
    case endpoint
    /// Keyed by a catalog Host, so every Route reaching it must present the
    /// same key (ADR 0022). A Route's LAN address answered by some other
    /// machine elsewhere is then refused before authentication.
    case host(UUID)

    /// The store key (`host`, `port`) for this trust at `host:port`.
    package func storageKey(host: String, port: Int) -> (host: String, port: Int) {
        switch self {
        case .endpoint:
            (host, port)
        case .host(let id):
            Self.hostKey(id)
        }
    }

    /// The store key of a catalog Host's trust. Port 0 never names a real
    /// endpoint, so it cannot collide with an endpoint entry.
    package static func hostKey(_ id: UUID) -> (host: String, port: Int) {
        ("heeler-host:\(id.uuidString.lowercased())", 0)
    }
}

/// TOFU host key policy: trust the fingerprint the user confirmed on first
/// connect, hard-fail when a known Host's key changes. No SSH primitive
/// leaks through this surface — the UI implements the confirmation and injects
/// the store without seeing one.
package struct HostKeyPolicy: Sendable {
    /// Fingerprints of already-trusted Hosts.
    package var knownHosts: any KnownHostsStore

    /// First-connect confirmation, implemented by the UI: shown the
    /// candidate, returns whether the user trusts it. Returning false fails
    /// the connection with `.hostKeyRejected` and stores nothing.
    package var confirmFirstConnect: @Sendable (HostKeyCandidate) async -> Bool

    package var answerKeyboardInteractive:
        (@Sendable (KeyboardInteractiveChallenge) async -> [String]?)? = nil

    package var keyboardInteractiveDidFinish:
        (@Sendable (SecondFactorEndpoint, SecondFactorOutcome) async -> Void)? = nil

    package init(
        knownHosts: any KnownHostsStore,
        confirmFirstConnect: @escaping @Sendable (HostKeyCandidate) async -> Bool
    ) {
        self.knownHosts = knownHosts
        self.confirmFirstConnect = confirmFirstConnect
    }
}
