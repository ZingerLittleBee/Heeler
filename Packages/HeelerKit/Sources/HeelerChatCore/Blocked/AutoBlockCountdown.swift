import Foundation

package struct AutoBlockCountdown: Sendable, Hashable {
    package let remaining: Duration
    package let isExact: Bool

    package init(remaining: Duration, isExact: Bool) {
        self.remaining = remaining
        self.isExact = isExact
    }
}

package struct AutoBlockDeadline: Sendable, Hashable {
    package let countdown: AutoBlockCountdown
    package let instant: ContinuousClock.Instant
    package let readAt: Date

    package init(_ countdown: AutoBlockCountdown, readAt now: ContinuousClock.Instant, on date: Date = .now) {
        self.countdown = countdown
        instant = now + countdown.remaining
        readAt = date
    }

    package func agrees(with other: AutoBlockDeadline) -> Bool {
        guard countdown.isExact, other.countdown.isExact else { return countdown == other.countdown }
        let drift = instant - other.instant
        return drift > .seconds(-2) && drift < .seconds(2)
    }

    package func secondsLeft(at date: Date) -> Int {
        let left = TimeInterval(countdown.remaining.components.seconds) - date.timeIntervalSince(readAt)
        return max(0, Int((left - 0.05).rounded(.up)))
    }
}
