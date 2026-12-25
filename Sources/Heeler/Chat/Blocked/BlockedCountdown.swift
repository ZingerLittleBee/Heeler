import SwiftUI
import HeelerChatCore

struct BlockedCountdownRow: View {
    let deadline: AutoBlockDeadline

    var body: some View {
        BlockedCountdownTimeline(deadline: deadline) { secondsLeft in
            Label {
                message(secondsLeft: secondsLeft)
            } icon: {
                Image(systemName: "timer")
            }
            .labelStyle(BlockedCardLabelStyle())
            .font(.footnote)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityIdentifier("chat.blocked-card.countdown")
    }

    private func message(secondsLeft: Int) -> Text {
        let time = Text(verbatim: deadline.time(secondsLeft: secondsLeft, width: .wide))
            .fontWeight(.semibold)
            .monospacedDigit()
        return deadline.countdown.isExact
            ? Text("Blocks automatically in \(time)") : Text("Blocks automatically in about \(time)")
    }
}

struct BlockedCollapsedCountdown: View {
    let deadline: AutoBlockDeadline

    var body: some View {
        BlockedCountdownTimeline(deadline: deadline) { secondsLeft in
            HStack(spacing: 4) {
                Image(systemName: "timer")
                Text(verbatim: deadline.time(secondsLeft: secondsLeft, width: .abbreviated))
                    .monospacedDigit()
            }
            .font(.footnote.weight(.semibold))
        }
    }
}

private struct BlockedCountdownTimeline<Content: View>: View {
    let deadline: AutoBlockDeadline
    @ViewBuilder let content: (Int) -> Content

    var body: some View {
        if deadline.countdown.isExact {
            TimelineView(.periodic(from: deadline.readAt, by: 1)) { context in
                labeled(secondsLeft: deadline.secondsLeft(at: context.date))
            }
        } else {
            labeled(secondsLeft: Int(deadline.countdown.remaining.components.seconds))
        }
    }

    private func labeled(secondsLeft: Int) -> some View {
        content(secondsLeft)
            .foregroundStyle(BlockedCardStyle.caution)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                Text("Blocks automatically in about \(Text(verbatim: deadline.spokenTime(secondsLeft: secondsLeft)))"))
    }
}

private extension AutoBlockDeadline {
    func time(secondsLeft: Int, width: Duration.UnitsFormatStyle.UnitWidth) -> String {
        countdown.isExact
            ? Duration.seconds(secondsLeft).formatted(.time(pattern: .minuteSecond))
            : Self.units(secondsLeft, width: width)
    }

    func spokenTime(secondsLeft: Int) -> String {
        guard countdown.isExact else { return Self.units(secondsLeft, width: .wide) }
        let step = secondsLeft >= 60 ? 60 : 10
        return Self.units((secondsLeft + step / 2) / step * step, width: .wide)
    }

    private static func units(_ seconds: Int, width: Duration.UnitsFormatStyle.UnitWidth) -> String {
        let unit: Duration.UnitsFormatStyle.Unit = seconds >= 60 && seconds.isMultiple(of: 60) ? .minutes : .seconds
        return Duration.seconds(seconds).formatted(.units(allowed: [unit], width: width))
    }
}
