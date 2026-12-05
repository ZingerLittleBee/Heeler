import Foundation

package enum AgentUsageMetric: String, CaseIterable, Identifiable, Sendable {
    case cost
    case tokens

    package var id: Self { self }

    package var title: String {
        switch self {
        case .cost: String(localized: "Est. Cost")
        case .tokens: String(localized: "Tokens")
        }
    }
}

package enum AgentUsageRange: String, CaseIterable, Identifiable, Sendable {
    case today
    case last7Days
    case last30Days

    package var id: Self { self }

    package var title: String {
        switch self {
        case .today: String(localized: "Today")
        case .last7Days: String(localized: "7 Days")
        case .last30Days: String(localized: "30 Days")
        }
    }

    package var dayCount: Int {
        switch self {
        case .today: 1
        case .last7Days: 7
        case .last30Days: 30
        }
    }
}

package enum AgentUsageStyle {
    package static func cost(_ value: Double?, locale: Locale) -> String {
        guard let value else { return String(localized: "Unpriced") }
        let style = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(locale)
        if value > 0 && value < 0.01 { return "< \(0.01.formatted(style))" }
        return value.formatted(style)
    }

    package static func shortCost(_ value: Double?, locale: Locale) -> String {
        guard let value else { return String(localized: "Unpriced") }
        guard value >= 1_000 else { return cost(value, locale: locale) }
        return value.formatted(
            FloatingPointFormatStyle<Double>.Currency(code: "USD").precision(.fractionLength(0)).locale(locale))
    }

    package static func tokens(_ value: Int64, locale: Locale) -> String {
        value.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(locale))
    }

    package static func share(_ part: Double, of whole: Double, locale: Locale) -> String {
        guard whole > 0 else { return 0.0.formatted(.percent.locale(locale)) }
        return (part / whole).formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    package static func countdown(to reset: Date, now: Date, locale: Locale) -> String {
        var style = Duration.UnitsFormatStyle(
            allowedUnits: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 2,
            fractionalPart: .hide(rounded: .down))
        style.locale = locale
        return Duration.seconds(max(reset.timeIntervalSince(now), 60)).formatted(style)
    }
}
