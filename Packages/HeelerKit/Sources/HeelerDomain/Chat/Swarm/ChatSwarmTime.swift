import Foundation

package enum ChatSwarmTime {
    package static func span(from start: Date, to end: Date) -> String {
        minutes(Int(end.timeIntervalSince(start) / 60))
    }

    package static func minutes(_ n: Int) -> String {
        let total = max(1, n)
        let hours = total / 60
        let rest = total % 60
        guard hours > 0 else {
            return String(localized: "\(total) min", comment: "A Swarm duration below one hour, in minutes")
        }
        guard rest > 0 else {
            return String(localized: "\(hours) hr", comment: "A Swarm duration of whole hours")
        }
        return String(
            localized: "\(hours) hr \(rest) min", comment: "A Swarm duration: hours, then the minutes left over")
    }

    package static func clock(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    package static func moment(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return clock(date) }
        if isYesterday(date, now: now, calendar: calendar) {
            return String(
                localized: "Yesterday \(clock(date))", comment: "When a Swarm round or message happened: a time yesterday")
        }
        return monthAndDay(date, now: now, calendar: calendar)
    }

    package static func day(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "Today") }
        if isYesterday(date, now: now, calendar: calendar) {
            return String(localized: "Yesterday", comment: "Date heading between Swarm messages")
        }
        return monthAndDay(date, now: now, calendar: calendar)
    }

    package static func reset(_ date: Date, now: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return clock(date) }
        if abs(date.timeIntervalSince(now)) < 6 * 24 * 3_600 {
            return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
        }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    private static func isYesterday(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now) else { return false }
        return calendar.isDate(date, inSameDayAs: yesterday)
    }

    private static func monthAndDay(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.year().month(.abbreviated).day())
    }
}
