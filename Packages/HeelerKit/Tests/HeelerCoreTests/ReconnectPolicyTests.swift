import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@Suite("Reconnect policy")
struct ReconnectPolicyTests {
    @Test func delaysGrowExponentiallyUntilTheCap() {
        let policy = ReconnectPolicy(
            initialDelay: .milliseconds(100), multiplier: 2, maxDelay: .milliseconds(450))

        #expect(policy.delay(beforeAttempt: 1) == .milliseconds(100))
        #expect(policy.delay(beforeAttempt: 2) == .milliseconds(200))
        #expect(policy.delay(beforeAttempt: 3) == .milliseconds(400))
        #expect(policy.delay(beforeAttempt: 4) == .milliseconds(450))
        #expect(policy.delay(beforeAttempt: 5) == .milliseconds(450))
    }

    @Test func hugeAttemptCountsStayAtTheCapWithoutOverflow() {
        let deterministic = ReconnectPolicy(
            initialDelay: .seconds(1), multiplier: 2, maxDelay: .seconds(30), jitterFraction: 0)
        #expect(deterministic.delay(beforeAttempt: 10_000) == deterministic.maxDelay)
        #expect(
            ReconnectPolicy.default.baseDelay(beforeAttempt: 10_000)
                == ReconnectPolicy.default.maxDelay)
        #expect(
            ReconnectPolicy.default.delay(beforeAttempt: 10_000)
                <= ReconnectPolicy.default.maxDelay)
    }

    @Test func jitteredDelaysStayWithinBoundsAndNeverExceedMaxDelay() {
        struct SplitMix64: RandomNumberGenerator {
            var state: UInt64

            mutating func next() -> UInt64 {
                state &+= 0x9E37_79B9_7F4A_7C15
                var z = state
                z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
                z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
                return z ^ (z >> 31)
            }
        }

        let policy = ReconnectPolicy.default
        var generator = SplitMix64(state: 0xC0FF_EE42_1337_BEEF)
        var sawBelowInitial = false
        var sawAboveInitial = false
        var sawClampedAtMax = false
        var sawBelowMax = false

        for _ in 0..<200 {
            let first = policy.delay(beforeAttempt: 1, using: &generator)
            #expect(first >= .milliseconds(750))
            #expect(first <= .milliseconds(1_250))
            if first < .seconds(1) { sawBelowInitial = true }
            if first > .seconds(1) { sawAboveInitial = true }

            let capped = policy.delay(beforeAttempt: 10_000, using: &generator)
            #expect(capped >= .milliseconds(22_500))
            #expect(capped <= policy.maxDelay)
            if capped == policy.maxDelay { sawClampedAtMax = true }
            if capped < policy.maxDelay { sawBelowMax = true }
        }

        #expect(sawBelowInitial)
        #expect(sawAboveInitial)
        #expect(sawClampedAtMax)
        #expect(sawBelowMax)
    }

    @Test func firstAttemptAlwaysWaitsTheInitialDelay() {
        // Attempt numbers below 1 are a caller bug; degrade to the initial
        // delay instead of misbehaving.
        let policy = ReconnectPolicy(
            initialDelay: .milliseconds(100), multiplier: 2, maxDelay: .seconds(1))

        #expect(policy.delay(beforeAttempt: 0) == .milliseconds(100))
    }

    @Test func nonPositiveMultiplierNeverShrinksOrLoopsForever() {
        let policy = ReconnectPolicy(
            initialDelay: .milliseconds(100), multiplier: 0, maxDelay: .seconds(1))

        #expect(policy.delay(beforeAttempt: 50) == .milliseconds(100))
    }
}
