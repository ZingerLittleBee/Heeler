import Foundation
import HeelerExtensionCore
import HeelerCore

extension AgentUsageMetric {
    package func value(of summary: AgentUsageReport.Summary) -> Double {
        switch self {
        case .cost: summary.estimatedCostUSD ?? 0
        case .tokens: Double(summary.tokens.total)
        }
    }
}

extension AgentUsageRange {
    package var name: String {
        switch self {
        case .today: String(localized: "Today")
        case .last7Days: String(localized: "Last 7 days")
        case .last30Days: String(localized: "Last 30 days")
        }
    }

    package func summary(in totals: AgentUsageReport.Totals) -> AgentUsageReport.Summary {
        switch self {
        case .today: totals.today
        case .last7Days: totals.last7Days
        case .last30Days: totals.last30Days
        }
    }
}

extension AgentUsageStyle {
    package static func value(
        _ summary: AgentUsageReport.Summary, metric: AgentUsageMetric, locale: Locale
    ) -> String {
        switch metric {
        case .cost: cost(summary.estimatedCostUSD, locale: locale)
        case .tokens: String(localized: "\(tokens(summary.tokens.total, locale: locale)) tokens")
        }
    }
}

extension AgentUsagePeriod {
    package func name(locale: Locale, calendar: Calendar) -> String {
        switch self {
        case .range(let range):
            range.name
        case .day(let day):
            AgentUsageCalendarDay.text(day, locale: locale, calendar: calendar, includesYear: false, includesWeekday: true)
        }
    }

    package var emptyText: String {
        switch self {
        case .range(.today): String(localized: "Nothing recorded today.")
        case .range(.last7Days): String(localized: "Nothing recorded in the last 7 days.")
        case .range(.last30Days): String(localized: "Nothing recorded in the last 30 days.")
        case .day: String(localized: "Nothing recorded on this day.")
        }
    }
}
