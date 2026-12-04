import CryptoKit
import Foundation
import HeelerCore
import HeelerChatCore
import HeelerTransport
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif
import HeelerSSH
import Testing

/// Shared policy for the disposable real-sshd fixtures.
///
/// `scripts/run-ci-ios-tests.sh` exports `HEELER_SSH_E2E_REQUIRED=1` into the
/// Simulator before the mandatory real-SSH suites run. Under that flag a
/// missing, undecodable, or partially configured fixture must fail the suite
/// rather than skip it: a merge gate that turns an unavailable fixture into a
/// green skip proves nothing. Without the variable — a developer laptop with
/// no fixture running — the same suites still skip cleanly.
///
/// The variable's *presence* is the separate, coarser signal that the gate is
/// driving the run at all; see `isUnderMergeGate`.
package enum RealSSHFixture {
    /// True when the caller demands real SSH coverage rather than tolerating it.
    package static var isRequired: Bool {
        Self.requirement == "1"
    }

    /// True while the merge gate drives the run, whether or not it currently
    /// has a fixture configured. The gate keeps `HEELER_SSH_E2E_REQUIRED` set
    /// for its whole run: `1` while the disposable fixture is up, `0` for the
    /// final full lane, where every fixture-backed suite is meant to skip.
    ///
    /// A suite that can otherwise fall back onto machine-owned resources — the
    /// developer's own sshd on port 22 and their real
    /// `~/.ssh/authorized_keys` — must refuse that fallback here. The gate
    /// promises to leave no machine state to undo, and a suite that proves one
    /// thing on CI and a different one on a laptop proves neither.
    package static var isUnderMergeGate: Bool {
        Self.requirement?.isEmpty == false
    }

    /// The scheme forwards its whole test-environment allow-list
    /// unconditionally, substituting an empty string for anything the invoking
    /// shell has not exported — so "set" here means non-empty, not non-nil.
    private static var requirement: String? {
        ProcessInfo.processInfo.environment["HEELER_SSH_E2E_REQUIRED"]
    }

    /// Suite condition for a fixture-backed suite.
    ///
    /// Enables the suite when its fixture is configured, and also when the
    /// fixture is required but absent, so the per-test `#require` reports the
    /// missing fixture as a failure instead of a skip.
    package static func gate(_ isConfigured: Bool) -> Bool {
        _ = diagnosticsSink
        return isConfigured || isRequired
    }

    /// Installed once per test process, from the gate every fixture-backed
    /// suite passes through, so a fixture failure prints its SSH phase and
    /// libssh2 code into the xcodebuild log beside the test (#343).
    private static let diagnosticsSink = SSHDiagnostics.addSink(SSHDiagnostics.printingSink())

    /// Deadline for connecting and authenticating against a fixture sshd when
    /// setup is not what a test measures. sshd execs a fresh `sshd-session`
    /// and `sshd-auth` for every connection, and on a loaded CI runner that
    /// alone has taken ten seconds before the server's KEXINIT went out,
    /// failing healthy connections at a 5s bound.
    package static let setupTimeout: Duration = .seconds(30)

    /// The Ed25519 Device Key the fixture authorizes.
    ///
    /// The fixture script generates a fresh seed per run and passes it in the
    /// fixture configuration, so no long-lived key in this repository ever
    /// authorizes a login on a developer machine.
    package static func deviceKey(seed base64Seed: String) throws -> Curve25519.Signing.PrivateKey {
        guard let seed = Data(base64Encoded: base64Seed) else {
            throw RealSSHFixtureError.malformedDeviceKeySeed
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    }
}

package enum RealSSHFixtureError: Error {
    case malformedDeviceKeySeed
}

extension RealSSHFixture {
    package static let processGate = E2EConcurrencyGate(maxShared: 6)
    package static let staleSocketGate = E2EConcurrencyGate(maxShared: 1)
    package static let notificationGate = E2EConcurrencyGate(maxShared: 1)
    package static let openCodeGate = E2EConcurrencyGate(maxShared: 1)
}

package struct E2EProcessExclusiveTrait: TestTrait { package init() {} }
package struct E2EStaleSocketTrait: TestTrait { package init() {} }
package struct E2ENotificationFilesTrait: TestTrait { package init() {} }
package struct E2EOpenCodeStoreTrait: TestTrait { package init() {} }
package struct E2ESuiteScope: SuiteTrait, TestTrait, TestScoping {
    package var isRecursive: Bool { true }

    package func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        guard testCase != nil else {
            try await function()
            return
        }
        if test.traits.contains(where: { $0 is E2EProcessExclusiveTrait }) {
            try await RealSSHFixture.processGate.withExclusive {
                try await function()
            }
            return
        }
        try await RealSSHFixture.processGate.withShared {
            if test.traits.contains(where: { $0 is E2EStaleSocketTrait }) {
                try await RealSSHFixture.staleSocketGate.withExclusive {
                    try await function()
                }
            } else if test.traits.contains(where: { $0 is E2ENotificationFilesTrait }) {
                try await RealSSHFixture.notificationGate.withExclusive {
                    try await function()
                }
            } else if test.traits.contains(where: { $0 is E2EOpenCodeStoreTrait }) {
                try await RealSSHFixture.openCodeGate.withExclusive {
                    try await function()
                }
            } else {
                try await function()
            }
        }
    }
    package init() {}
}

package actor E2EConcurrencyGate {
    private let maxShared: Int
    private var activeShared = 0
    private var activeExclusive = false
    private var sharedWaiters: [CheckedContinuation<Void, Never>] = []
    private var exclusiveWaiters: [CheckedContinuation<Void, Never>] = []

    package init(maxShared: Int = 4) {
        self.maxShared = max(1, maxShared)
    }

    package func acquireShared() async {
        if !activeExclusive && exclusiveWaiters.isEmpty && activeShared < maxShared {
            activeShared += 1
            return
        }
        await withCheckedContinuation { continuation in
            sharedWaiters.append(continuation)
        }
    }

    package func releaseShared() {
        activeShared -= 1
        drainWaiters()
    }

    package func acquireExclusive() async {
        if !activeExclusive && activeShared == 0 {
            activeExclusive = true
            return
        }
        await withCheckedContinuation { continuation in
            exclusiveWaiters.append(continuation)
        }
    }

    package func releaseExclusive() {
        activeExclusive = false
        drainWaiters()
    }

    package func withShared<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> T
    ) async throws -> T {
        await acquireShared()
        do {
            let value = try await operation()
            await releaseShared()
            return value
        } catch {
            await releaseShared()
            throw error
        }
    }

    package func withExclusive<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ operation: () async throws -> T
    ) async throws -> T {
        await acquireExclusive()
        do {
            let value = try await operation()
            await releaseExclusive()
            return value
        } catch {
            await releaseExclusive()
            throw error
        }
    }

    private func drainWaiters() {
        if !activeExclusive && activeShared == 0 && !exclusiveWaiters.isEmpty {
            activeExclusive = true
            let next = exclusiveWaiters.removeFirst()
            next.resume()
            return
        }
        if !activeExclusive && exclusiveWaiters.isEmpty {
            while activeShared < maxShared && !sharedWaiters.isEmpty {
                activeShared += 1
                let next = sharedWaiters.removeFirst()
                next.resume()
            }
        }
    }
}
