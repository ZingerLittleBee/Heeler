import Foundation
import os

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
    private struct LocaleFormatters: Sendable {
        let costStyle: FloatingPointFormatStyle<Double>.Currency
        let shortCostStyle: FloatingPointFormatStyle<Double>.Currency
        let tokensStyle: IntegerFormatStyle<Int64>
        let shareStyle: FloatingPointFormatStyle<Double>.Percent
        let countdownStyle: Duration.UnitsFormatStyle
        let zeroCostText: String
        let subCentText: String
        let zeroTokensText: String
        let zeroShareText: String
        let zeroShareRoundedText: String
        let fullShareText: String

        init(locale: Locale) {
            let costStyle = AgentUsageStyle.usd(locale: locale)
            self.costStyle = costStyle
            self.shortCostStyle = AgentUsageStyle.usd(locale: locale).precision(.fractionLength(0))
            let tokensStyle = IntegerFormatStyle<Int64>.number
                .notation(.compactName)
                .precision(.significantDigits(1...3))
                .locale(locale)
            self.tokensStyle = tokensStyle
            let shareStyle = FloatingPointFormatStyle<Double>.Percent.percent
                .precision(.fractionLength(0))
                .locale(locale)
            self.shareStyle = shareStyle
            var countdownStyle = Duration.UnitsFormatStyle(
                allowedUnits: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 2,
                fractionalPart: .hide(rounded: .down))
            countdownStyle.locale = locale
            self.countdownStyle = countdownStyle
            self.zeroCostText = 0.0.formatted(costStyle)
            self.subCentText = "< \(0.01.formatted(costStyle))"
            self.zeroTokensText = Int64(0).formatted(tokensStyle)
            self.zeroShareText = 0.0.formatted(FloatingPointFormatStyle<Double>.Percent.percent.locale(locale))
            self.zeroShareRoundedText = 0.0.formatted(shareStyle)
            self.fullShareText = 1.0.formatted(shareStyle)
        }
    }

    private struct CacheState: Sendable {
        var lastKey: String?
        var lastFormatters: LocaleFormatters?
        var byIdentifier: [String: LocaleFormatters] = [:]
    }

    private static let formatterCache = OSAllocatedUnfairLock(initialState: CacheState())

    private static func formatters(for locale: Locale) -> LocaleFormatters {
        let key = locale.identifier
        let hit: LocaleFormatters? = formatterCache.withLock { state in
            if state.lastKey == key, let last = state.lastFormatters {
                return last
            }
            if let existing = state.byIdentifier[key] {
                state.lastKey = key
                state.lastFormatters = existing
                return existing
            }
            return nil
        }
        if let hit {
            return hit
        }
        let created = LocaleFormatters(locale: locale)
        return formatterCache.withLock { state in
            if let existing = state.byIdentifier[key] {
                state.lastKey = key
                state.lastFormatters = existing
                return existing
            }
            if state.byIdentifier.count >= 8 {
                state.byIdentifier.removeAll(keepingCapacity: true)
            }
            state.byIdentifier[key] = created
            state.lastKey = key
            state.lastFormatters = created
            return created
        }
    }

    package static func usd(locale: Locale) -> FloatingPointFormatStyle<Double>.Currency {
        FloatingPointFormatStyle<Double>.Currency(code: "USD").presentation(.narrow).locale(locale)
    }

    package static func cost(_ value: Double?, locale: Locale) -> String {
        guard let value else { return String(localized: "Unpriced") }
        let fmt = formatters(for: locale)
        if value == 0 && value.sign == .plus { return fmt.zeroCostText }
        if value > 0 && value < 0.01 { return fmt.subCentText }
        return value.formatted(fmt.costStyle)
    }

    package static func shortCost(_ value: Double?, locale: Locale) -> String {
        guard let value else { return String(localized: "Unpriced") }
        let fmt = formatters(for: locale)
        if value >= 1_000 { return value.formatted(fmt.shortCostStyle) }
        if value == 0 && value.sign == .plus { return fmt.zeroCostText }
        if value > 0 && value < 0.01 { return fmt.subCentText }
        return value.formatted(fmt.costStyle)
    }

    package static func tokens(_ value: Int64, locale: Locale) -> String {
        let fmt = formatters(for: locale)
        if value == 0 { return fmt.zeroTokensText }
        return value.formatted(fmt.tokensStyle)
    }

    package static func share(_ part: Double, of whole: Double, locale: Locale) -> String {
        let fmt = formatters(for: locale)
        guard whole > 0 else { return fmt.zeroShareText }
        if part == 0 && part.sign == .plus { return fmt.zeroShareRoundedText }
        if part == whole { return fmt.fullShareText }
        return (part / whole).formatted(fmt.shareStyle)
    }

    package static func countdown(to reset: Date, now: Date, locale: Locale) -> String {
        Duration.seconds(max(reset.timeIntervalSince(now), 60))
            .formatted(formatters(for: locale).countdownStyle)
    }
}
