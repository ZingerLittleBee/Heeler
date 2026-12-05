import SwiftUI
import UIKit

/// One Host's tightest Usage Limits window for one program, or for one of
/// its Claude Code Accounts, as a chip.
struct AgentUsageLimitChip: Identifiable, Equatable {
    let hostID: Host.ID
    let hostName: String
    let program: String
    /// The Claude Code Account, named when its Host has several.
    var account: String? = nil
    /// nil while there is no live reading to fill the ring with.
    let percent: Double?
    /// The tightest window's name, or why there is none.
    let title: String
    /// When the live window resets.
    var resetsAt: Date? = nil
    /// The Usage Limits card the chip reads, unique on its Host.
    var cardID: String
    var isLoading: Bool = false
    var id: String { "\(hostID)\(cardID)" }

    /// The program, and the Account when its Host has several.
    var programTitle: String { AgentUsageProgramTitle.title(program: program, account: account) }

    /// The chip's two lines: the program over the window, or, when the
    /// scope has several Hosts, the Host over the program or Account and
    /// the window.
    func lines(showsHost: Bool) -> (top: String, bottom: String) {
        showsHost
            ? (hostName, "\(account ?? AgentUsageReport.Program.displayName(for: program)) · \(title)")
            : (programTitle, title)
    }

    /// Live readings first, fullest first; Usage Limits stay per Host. A
    /// Host with several Claude Code Accounts keeps its chips together in
    /// the Accounts' order, the ones without figures after the readable
    /// ones, then its other programs, placed by its fullest reading.
    static func chips(in scope: AgentUsageScope, now: Date = .now) -> [Self] {
        let groups = scope.included.flatMap { host -> [[Self]] in
            let chips = AgentUsageLimitsCard.readings(for: host.report).compactMap { card in
                chip(
                    card, hostID: host.id, hostName: host.name,
                    isRefreshing: host.isRefreshingLimits(for: card.program), now: now)
            }
            return chips.contains { $0.account != nil } ? [chips] : chips.map { [$0] }
        }
        return fullestFirst(groups) { $0.compactMap(\.percent).max() }.flatMap { $0 }
    }

    /// The chip closest to a limit, named by its Account when its Host has
    /// several; the first chip while none has a live reading.
    static func closest(in scope: AgentUsageScope, now: Date = .now) -> Self? {
        fullestFirst(chips(in: scope, now: now), by: \.percent).first
    }

    /// `items` with a live percentage first, fullest first, otherwise in
    /// their order.
    private static func fullestFirst<Item>(_ items: [Item], by percent: (Item) -> Double?) -> [Item] {
        items.enumerated().sorted { lhs, rhs in
            switch (percent(lhs.element), percent(rhs.element)) {
            case (let left?, let right?): left == right ? lhs.offset < rhs.offset : left > right
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): lhs.offset < rhs.offset
            }
        }
        .map(\.element)
    }

    /// A card's chip; turned-off limits read nothing.
    private static func chip(
        _ card: AgentUsageLimitsCard, hostID: Host.ID, hostName: String, isRefreshing: Bool, now: Date
    ) -> Self? {
        switch card {
        case .unread(_, let program, let account, let reason):
            return Self(hostID: hostID, hostName: hostName, program: program, account: account, percent: nil,
                title: reason, cardID: card.id)
        case .limits(_, let program, let account, let limits):
            guard limits.state != "disabled" else { return nil }
            let live = (limits.windows ?? []).filter { window in
                !window.expired && window.usedPercent != nil
                    && AgentUsageLimitsView.date(window.resetsAt).map { $0 > now } != false
            }
            let tightest = live.max { ($0.usedPercent ?? 0) < ($1.usedPercent ?? 0) }
            let isLive = limits.state == "ok" || limits.state == "throttled"
            let title: String
            let percent: Double?
            let resetsAt: Date?
            let isLoading: Bool
            if let tightest, isLive {
                percent = tightest.usedPercent
                title = AgentUsageLimitsView.windowName(tightest, program: program)
                resetsAt = AgentUsageLimitsView.date(tightest.resetsAt)
                isLoading = false
            } else if (limits.state == "unavailable" && limits.reason == "notReadYet")
                || (isRefreshing && !limits.isKnownUnavailable)
            {
                percent = nil
                title = String(localized: "Reading…")
                resetsAt = nil
                isLoading = true
            } else if isLive && !(limits.windows ?? []).isEmpty {
                percent = nil
                title = String(localized: "Expired")
                resetsAt = nil
                isLoading = false
            } else {
                percent = nil
                title = String(localized: "Unavailable")
                resetsAt = nil
                isLoading = false
            }
            return Self(
                hostID: hostID, hostName: hostName, program: program, account: account,
                percent: percent,
                title: title,
                resetsAt: resetsAt,
                cardID: card.id,
                isLoading: isLoading)
        }
    }
}

struct AgentUsageLimitChipView: View {
    let chip: AgentUsageLimitChip
    let showsHost: Bool
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 9) {
            ZStack {
                Circle().stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 3.5)
                if let percent = chip.percent {
                    Circle()
                        .trim(from: 0, to: min(max(percent / 100, 0), 1))
                        .stroke(ringColor(percent), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text((percent / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale)))
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .minimumScaleFactor(0.7)
                } else if chip.isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(width: 36, height: 36)
            let lines = chip.lines(showsHost: showsHost)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Circle().fill(AgentUsageStyle.color(for: chip.program)).frame(width: 7, height: 7)
                    Text(lines.top)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(lines.bottom)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(chip.percent == nil ? .secondary : .primary)
            }
            .lineLimit(1)
        }
        .padding(.leading, 10)
        .padding(.trailing, 14)
        .frame(height: 56)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
            in: .rect(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func ringColor(_ percent: Double) -> Color {
        if percent >= 90 { return .red }
        if percent >= 70 { return .orange }
        return AgentUsageStyle.color(for: chip.program)
    }
}

struct AgentUsageLimitChipPlaceholder: View {
    let title: String
    let window: String

    var body: some View {
        HStack(spacing: 9) {
            Circle()
                .stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 3.5)
                .frame(width: 36, height: 36)
                .agentUsageShimmer()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Circle().fill(Color.primary.opacity(0.18)).frame(width: 7, height: 7)
                    Text(verbatim: title)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(verbatim: window)
                    .font(.subheadline.weight(.semibold))
            }
            .lineLimit(1)
            .redacted(reason: .placeholder)
            .agentUsageShimmer()
        }
        .padding(.leading, 10)
        .padding(.trailing, 14)
        .frame(height: 56)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
            in: .rect(cornerRadius: 18, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct AgentUsageBreakdown: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scope == rhs.scope
            && lhs.kind == rhs.kind
            && lhs.metric == rhs.metric
            && lhs.period == rhs.period
            && lhs.limit == rhs.limit
            && lhs.directory == rhs.directory
    }

    enum Kind: String, CaseIterable, Identifiable, Sendable {
        case models, directories, days
        var id: Self { self }
        var title: String {
            switch self {
            case .models: String(localized: "Models")
            case .directories: String(localized: "Directories")
            case .days: String(localized: "Days")
            }
        }

        /// The link to every row of a breakdown cut short.
        func showAll(_ count: Int) -> String {
            switch self {
            case .models: String(localized: "Show All \(count.formatted()) Models")
            case .directories: String(localized: "Show All \(count.formatted()) Directories")
            case .days: String(localized: "Show All \(count.formatted()) Days")
            }
        }
    }

    struct Row: Identifiable, Equatable {
        let id: String
        let program: String?
        let title: String
        var location: [String] = []
        var host: String? = nil
        let summary: AgentUsageReport.Summary
        let priced: Bool
        var parts: [AgentUsageScope.ProgramPart]? = nil
        var hasChildren: Bool = false
    }

    @MainActor
    final class FormattedCache {
        private var localeID: String = ""
        private var entries: [String: FormattedRow] = [:]

        func entry(for rowID: String, localeID: String) -> FormattedRow? {
            guard self.localeID == localeID else { return nil }
            return entries[rowID]
        }

        func store(_ value: FormattedRow, for rowID: String, localeID: String) {
            if self.localeID != localeID {
                self.localeID = localeID
                entries.removeAll(keepingCapacity: true)
            }
            entries[rowID] = value
        }
    }

    struct FormattedRow: Equatable {
        let valueText: String
        let detailText: String
        let accessibilityParts: String
        let barShare: Double
    }

    @MainActor
    struct RowSummary {
        let rows: [Row]
        let total: Double
        let largest: Double
        let metric: AgentUsageMetric
        private let formattedCache = FormattedCache()

        init(rows: [Row], total: Double, largest: Double, metric: AgentUsageMetric) {
            self.rows = rows
            self.total = total
            self.largest = largest
            self.metric = metric
        }

        func formatted(for row: Row, locale: Locale) -> FormattedRow {
            let localeID = locale.identifier
            if let cached = formattedCache.entry(for: row.id, localeID: localeID) {
                return cached
            }
            let value = metric.value(of: row.summary)
            let share = AgentUsageStyle.share(value, of: total, locale: locale)
            let other = metric == .cost
                ? String(localized: "\(AgentUsageStyle.tokens(row.summary.tokens.total, locale: locale)) tokens")
                : AgentUsageStyle.cost(row.summary.estimatedCostUSD, locale: locale)
            let built = FormattedRow(
                valueText: AgentUsageStyle.value(row.summary, metric: metric, locale: locale),
                detailText: "\(share) · \(other)",
                accessibilityParts: AgentUsageBreakdown.partsDescription(row.parts, metric: metric, locale: locale),
                barShare: largest > 0 ? value / largest : 0)
            formattedCache.store(built, for: row.id, localeID: localeID)
            return built
        }
    }

    let scope: AgentUsageScope
    let kind: Kind
    let metric: AgentUsageMetric
    let period: AgentUsagePeriod
    var limit: Int?
    var directory: String? = nil
    var open: ((Row) -> Void)? = nil
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        let summary = Self.rowSummary(
            kind, in: scope, period: period, metric: metric, directory: directory,
            locale: locale, calendar: calendar)
        let rows = summary.rows
        let shown = limit.map { Array(rows.prefix($0)) } ?? rows
        VStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider().padding(.leading, row.parts == nil ? 18 : 0) }
                rowView(row, summary: summary)
            }
            if shown.isEmpty {
                Text(period.emptyText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            }
            if let limit, rows.count > limit {
                Divider()
                NavigationLink {
                    AgentUsageBreakdownPage(
                        scope: scope, kind: kind, metric: metric, period: period,
                        title: Self.title(kind, period: period, locale: locale, calendar: calendar))
                } label: {
                    HStack {
                        Text(kind.showAll(rows.count))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .foregroundStyle(Color.accentColor)
                    .frame(minHeight: 44)
                }
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: Row, summary: RowSummary) -> some View {
        let content = AgentUsageBreakdownRowContent(
            row: row, formatted: summary.formatted(for: row, locale: locale),
            metric: metric, disclosure: row.hasChildren
        ).equatable()
        if !row.hasChildren {
            content
        } else if let open {
            Button {
                open(row)
            } label: {
                content
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink {
                AgentUsageBreakdownPage(
                    scope: scope, kind: kind, metric: metric, period: period, directory: row.id,
                    title: Self.directoryTitle(row.title, period: period, locale: locale, calendar: calendar))
            } label: {
                content
            }
            .buttonStyle(.plain)
        }
    }

    static func partsDescription(
        _ parts: [AgentUsageScope.ProgramPart]?, metric: AgentUsageMetric, locale: Locale
    ) -> String {
        guard let parts, parts.count > 1 else { return "" }
        return parts.map { part in
            let name = AgentUsageReport.Program.displayName(for: part.program)
            let value = AgentUsageStyle.value(part.summary, metric: metric, locale: locale)
            return String(
                localized: "Usage program part", defaultValue: "\(name): \(value)",
                comment: "One program's part of a directory's usage, read by VoiceOver: the program, then its figure")
        }
        .formatted(.list(type: .and).locale(locale))
    }

    static func title(_ kind: Kind, period: AgentUsagePeriod, locale: Locale, calendar: Calendar) -> String {
        let place = period.name(locale: locale, calendar: calendar)
        return String(
            localized: "Usage breakdown title", defaultValue: "\(kind.title) · \(place)",
            comment: "A Usage breakdown's title: Models, Directories or Days, then the day or range it covers")
    }

    static func directoryTitle(_ name: String, period: AgentUsagePeriod, locale: Locale, calendar: Calendar) -> String {
        let place = period.name(locale: locale, calendar: calendar)
        return String(
            localized: "Usage directory breakdown title", defaultValue: "\(name) · \(place)",
            comment: "The title over the folders one directory's usage came from: the directory's name, then the day or range it covers")
    }

    static func directoryLocation(_ path: String) -> [String] {
        let separator: Character = path.hasPrefix("/") || !path.contains("\\") ? "/" : "\\"
        var components = path.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
        while components.count > 1, components.last?.isEmpty == true { components.removeLast() }
        guard components.count > 1 else { return [] }
        components.removeLast()
        if let home = homeComponentCount(components) {
            components.replaceSubrange(0..<home, with: ["~"])
        }
        let joiner = String(separator)
        if components == [""] { return [joiner] }
        var forms = [components.joined(separator: joiner)]
        for index in components.indices.dropLast() {
            let part = components[index]
            guard !part.isEmpty, part != "~", !part.hasSuffix(":") else { continue }
            components[index] = String(part.prefix(part.hasPrefix(".") ? 2 : 1))
            let form = components.joined(separator: joiner)
            if form.count < forms[forms.count - 1].count { forms.append(form) }
        }
        return forms
    }

    private static func homeComponentCount(_ components: [String]) -> Int? {
        guard let first = components.first else { return nil }
        if first.isEmpty, components.count > 1, components[1] == "root" { return 2 }
        guard components.count > 2, !components[2].isEmpty else { return nil }
        let isPosixHome = first.isEmpty && (components[1] == "home" || components[1] == "Users")
        let isWindowsHome = first.count == 2 && first.hasSuffix(":") && components[1].lowercased() == "users"
        guard isPosixHome || isWindowsHome, !["Shared", "Public"].contains(components[2]) else { return nil }
        return 3
    }

    static func rows(
        _ kind: Kind, in scope: AgentUsageScope, period: AgentUsagePeriod, metric: AgentUsageMetric,
        directory: String? = nil, locale: Locale, calendar: Calendar
    ) -> [Row] {
        rowSummary(
            kind, in: scope, period: period, metric: metric, directory: directory,
            locale: locale, calendar: calendar
        ).rows
    }

    @MainActor
    static func rowSummary(
        _ kind: Kind, in scope: AgentUsageScope, period: AgentUsagePeriod, metric: AgentUsageMetric,
        directory: String? = nil, locale: Locale, calendar: Calendar
    ) -> RowSummary {
        BreakdownRowsMemo.summary(
            kind: kind, scope: scope, period: period, metric: metric, directory: directory,
            locale: locale, calendar: calendar)
    }

    static func computeRows(
        _ kind: Kind, in scope: AgentUsageScope, period: AgentUsagePeriod, metric: AgentUsageMetric,
        directory: String? = nil, locale: Locale, calendar: Calendar
    ) -> [Row] {
        let rows: [Row]
        switch kind {
        case .models:
            rows = scope.models(in: period).map { model in
                Row(id: model.id, program: model.program, title: model.model,
                    summary: model.summary, priced: model.priced)
            }
        case .directories:
            if let directory {
                let paths = scope.directory(id: directory, in: period)?.paths ?? []
                rows = paths.map { directoryRow($0, host: nil, hasChildren: false) }
            } else {
                let showsHost = scope.included.count > 1
                rows = scope.directories(in: period).map { entry in
                    directoryRow(entry, host: showsHost ? entry.hostName : nil, hasChildren: !entry.paths.isEmpty)
                }
            }
        case .days:
            let days: [String] = switch period {
            case .range(let range): scope.dates.suffix(range.dayCount).reversed()
            case .day(let day): [day]
            }
            return days.map { day in
                Row(id: day, program: nil,
                    title: AgentUsageCalendarDay.text(day, locale: locale, calendar: calendar, includesYear: false),
                    summary: scope.day(day), priced: true)
            }
        }
        return sorted(rows, metric: metric)
    }

    static func lastPathComponent(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        let separator: Character = path.hasPrefix("/") || !path.contains("\\") ? "/" : "\\"
        var trimmed = path[...]
        while trimmed.count > 1 && trimmed.last == separator {
            if separator == "\\" && trimmed.count == 3 && trimmed.dropFirst().first == ":" {
                break
            }
            trimmed = trimmed.dropLast()
        }
        if let slash = trimmed.lastIndex(of: separator) {
            let after = trimmed[trimmed.index(after: slash)...]
            return after.isEmpty ? String(trimmed) : String(after)
        }
        return String(trimmed)
    }

    private static func directoryRow(
        _ entry: AgentUsageScope.DirectoryUsage, host: String?, hasChildren: Bool
    ) -> Row {
        let parsed = DirectoryPathCache.components(for: entry.path)
        let summary = entry.summary
        return Row(id: entry.id, program: nil, title: parsed.title,
            location: parsed.location, host: host,
            summary: summary, priced: (summary.unpricedTokens ?? 0) == 0, parts: entry.parts, hasChildren: hasChildren)
    }

    private static func sorted(_ rows: [Row], metric: AgentUsageMetric) -> [Row] {
        rows.sorted { left, right in
            let leftValue = metric.value(of: left.summary)
            let rightValue = metric.value(of: right.summary)
            if leftValue != rightValue { return leftValue > rightValue }
            if left.summary.tokens.total != right.summary.tokens.total {
                return left.summary.tokens.total > right.summary.tokens.total
            }
            return left.id < right.id
        }
    }
}

@MainActor
private enum DirectoryPathCache {
    private static var entries: [String: (title: String, location: [String])] = [:]

    static func components(for path: String) -> (title: String, location: [String]) {
        if let cached = entries[path] {
            return cached
        }
        let name = AgentUsageBreakdown.lastPathComponent(path)
        let built = (
            title: name.isEmpty ? path : name,
            location: AgentUsageBreakdown.directoryLocation(path)
        )
        if entries.count >= 1024 {
            entries.removeAll(keepingCapacity: true)
        }
        entries[path] = built
        return built
    }
}

@MainActor
private enum BreakdownRowsMemo {
    private struct Key: Equatable {
        let kind: AgentUsageBreakdown.Kind
        let metric: AgentUsageMetric
        let period: AgentUsagePeriod
        let directory: String?
        let localeID: String
        let calendarID: String
        let scope: AgentUsageScope
    }

    private static var entries: [(key: Key, summary: AgentUsageBreakdown.RowSummary)] = []

    static func summary(
        kind: AgentUsageBreakdown.Kind,
        scope: AgentUsageScope,
        period: AgentUsagePeriod,
        metric: AgentUsageMetric,
        directory: String?,
        locale: Locale,
        calendar: Calendar
    ) -> AgentUsageBreakdown.RowSummary {
        let key = Key(
            kind: kind,
            metric: metric,
            period: period,
            directory: directory,
            localeID: kind == .days ? locale.identifier : "",
            calendarID: kind == .days ? "\(calendar.identifier)|\(calendar.timeZone.identifier)" : "",
            scope: scope)
        for index in stride(from: entries.count - 1, through: 0, by: -1) {
            if entries[index].key == key {
                let matched = entries[index]
                if index != entries.count - 1 {
                    entries.remove(at: index)
                    entries.append(matched)
                }
                return matched.summary
            }
        }
        let rows = AgentUsageBreakdown.computeRows(
            kind, in: scope, period: period, metric: metric, directory: directory,
            locale: locale, calendar: calendar)
        var total: Double = 0
        var largest: Double = 0
        for row in rows {
            let value = metric.value(of: row.summary)
            total += value
            if value > largest { largest = value }
        }
        let built = AgentUsageBreakdown.RowSummary(rows: rows, total: total, largest: largest, metric: metric)
        if entries.count >= 16 {
            entries.removeFirst()
        }
        entries.append((key, built))
        return built
    }
}

private struct AgentUsageBreakdownRowContent: View, Equatable {
    let row: AgentUsageBreakdown.Row
    let formatted: AgentUsageBreakdown.FormattedRow
    let metric: AgentUsageMetric
    let disclosure: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                if row.parts == nil {
                    Circle()
                        .fill(row.program.map(AgentUsageStyle.color(for:)) ?? Color.secondary)
                        .frame(width: 8, height: 8)
                        .opacity(row.program == nil ? 0 : 1)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    if !row.location.isEmpty {
                        AgentUsageLocationText(candidates: row.location, host: row.host)
                            .equatable()
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(formatted.valueText)
                        .font(.subheadline.weight(.semibold))
                    Text(formatted.detailText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !row.priced {
                        Text("Includes unpriced tokens").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
                .layoutPriority(1)
                if disclosure {
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            if let parts = row.parts {
                AgentUsagePartsBar(parts: parts, metric: metric, share: formatted.barShare)
                    .equatable()
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(formatted.accessibilityParts)
    }
}

private struct AgentUsageLocationText: View, Equatable {
    let candidates: [String]
    let host: String?

    private var displayCandidates: [String] {
        guard let host else { return candidates }
        return candidates.map { "\(host) · \($0)" }
    }

    var body: some View {
        let items = displayCandidates
        if items.count <= 1 {
            Text(items.first ?? "")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        } else {
            FittingLocationView(candidates: items)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(items.first ?? "")
        }
    }
}

@MainActor
private enum LocationWidthCache {
    private struct SizeKey: Hashable {
        let text: String
        let fontSize: CGFloat
        let fontName: String
        let symbolicTraits: UInt32
    }

    private static var sizes: [SizeKey: CGSize] = [:]

    static func size(of text: String, font: UIFont) -> CGSize {
        let key = SizeKey(
            text: text,
            fontSize: font.pointSize,
            fontName: font.fontName,
            symbolicTraits: font.fontDescriptor.symbolicTraits.rawValue)
        if let cached = sizes[key] {
            return cached
        }
        let raw = (text as NSString).size(withAttributes: [.font: font])
        let measured = CGSize(width: ceil(raw.width), height: ceil(max(raw.height, font.lineHeight)))
        if sizes.count >= 512 {
            sizes.removeAll(keepingCapacity: true)
        }
        sizes[key] = measured
        return measured
    }

    static func bestCandidate(in candidates: [String], maxWidth: CGFloat, font: UIFont) -> (text: String, size: CGSize) {
        guard let first = candidates.first else {
            return ("", CGSize(width: 0, height: ceil(font.lineHeight)))
        }
        let tolerance: CGFloat = 0.01
        let firstSize = size(of: first, font: font)
        if firstSize.width <= maxWidth + tolerance {
            return (first, firstSize)
        }
        for candidate in candidates.dropFirst() {
            let measured = size(of: candidate, font: font)
            if measured.width <= maxWidth + tolerance {
                return (candidate, measured)
            }
        }
        let last = candidates[candidates.count - 1]
        return (last, size(of: last, font: font))
    }
}

private final class FittingLocationLabel: UILabel {
    var candidates: [String] = []
    private var lastLayoutWidth: CGFloat = -1
    private var lastFont: UIFont?
    var needsRefit = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self, UITraitLegibilityWeight.self]) { (label: FittingLocationLabel, _) in
            label.font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: label.traitCollection)
            label.needsRefit = true
            label.invalidateIntrinsicContentSize()
            label.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !candidates.isEmpty else { return }
        let currentWidth = bounds.width
        let resolvedFont = font ?? UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        guard needsRefit || abs(currentWidth - lastLayoutWidth) > 0.01 || lastFont != resolvedFont else { return }
        lastLayoutWidth = currentWidth
        lastFont = resolvedFont
        needsRefit = false
        guard currentWidth > 0 else { return }
        let chosen = LocationWidthCache.bestCandidate(in: candidates, maxWidth: currentWidth, font: resolvedFont)
        if text != chosen.text {
            text = chosen.text
        }
    }

    func updateFittedTextIfNeeded() {
        let currentWidth = bounds.width
        let resolvedFont = font ?? UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traitCollection)
        if currentWidth > 0 {
            lastLayoutWidth = currentWidth
            lastFont = resolvedFont
            needsRefit = false
            let chosen = LocationWidthCache.bestCandidate(in: candidates, maxWidth: currentWidth, font: resolvedFont)
            if text != chosen.text {
                text = chosen.text
            }
        } else {
            needsRefit = true
            if text != candidates.first {
                text = candidates.first
            }
        }
    }
}

private struct FittingLocationView: UIViewRepresentable {
    let candidates: [String]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.legibilityWeight) private var legibilityWeight

    func makeUIView(context: Context) -> FittingLocationLabel {
        let label = FittingLocationLabel()
        label.numberOfLines = 1
        label.lineBreakMode = .byTruncatingMiddle
        label.textColor = .secondaryLabel
        label.backgroundColor = .clear
        label.adjustsFontForContentSizeCategory = true
        label.isUserInteractionEnabled = false
        label.isAccessibilityElement = false
        label.font = UIFont.preferredFont(forTextStyle: .caption1)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setContentHuggingPriority(.defaultHigh, for: .vertical)
        return label
    }

    func updateUIView(_ uiView: FittingLocationLabel, context: Context) {
        let _ = dynamicTypeSize
        let _ = legibilityWeight
        let targetFont = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: uiView.traitCollection)
        let changed = uiView.candidates != candidates || uiView.font != targetFont || uiView.needsRefit
        guard changed else { return }
        uiView.candidates = candidates
        uiView.font = targetFont
        uiView.invalidateIntrinsicContentSize()
        uiView.updateFittedTextIfNeeded()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: FittingLocationLabel, context: Context) -> CGSize {
        let font = uiView.font ?? UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: uiView.traitCollection)
        guard let first = candidates.first else {
            return CGSize(width: 0, height: ceil(font.lineHeight))
        }
        let firstSize = LocationWidthCache.size(of: first, font: font)
        guard let proposed = proposal.width, proposed.isFinite else {
            return firstSize
        }
        if proposed <= 0 {
            return CGSize(width: 0, height: firstSize.height)
        }
        if firstSize.width <= proposed + 0.01 {
            return firstSize
        }
        let chosen = LocationWidthCache.bestCandidate(in: candidates, maxWidth: proposed, font: font)
        return CGSize(width: min(proposed, chosen.size.width), height: chosen.size.height)
    }
}

private struct AgentUsageBreakdownList: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scope == rhs.scope
            && lhs.kind == rhs.kind
            && lhs.metric == rhs.metric
            && lhs.period == rhs.period
            && lhs.directory == rhs.directory
    }

    let scope: AgentUsageScope
    let kind: AgentUsageBreakdown.Kind
    let metric: AgentUsageMetric
    let period: AgentUsagePeriod
    let directory: String?
    let open: (AgentUsageBreakdown.Row) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        let summary = AgentUsageBreakdown.rowSummary(
            kind, in: scope, period: period, metric: metric, directory: directory,
            locale: locale, calendar: calendar)
        List {
            Section {
                if summary.rows.isEmpty {
                    Text(period.emptyText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                } else {
                    ForEach(summary.rows) { row in
                        rowView(row, summary: summary)
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                            .alignmentGuide(.listRowSeparatorLeading) { dimensions in
                                dimensions[.leading] + (row.parts == nil ? 18 : 0)
                            }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: AgentUsageBreakdown.Row, summary: AgentUsageBreakdown.RowSummary) -> some View {
        let content = AgentUsageBreakdownRowContent(
            row: row, formatted: summary.formatted(for: row, locale: locale),
            metric: metric, disclosure: row.hasChildren
        ).equatable()
        if row.hasChildren {
            Button {
                open(row)
            } label: {
                content
            }
            .buttonStyle(.plain)
        } else {
            content
        }
    }
}

struct AgentUsageBreakdownPage: View {
    private struct Opened: Hashable {
        let id: String
        let title: String
    }

    let scope: AgentUsageScope
    let kind: AgentUsageBreakdown.Kind
    let metric: AgentUsageMetric
    let period: AgentUsagePeriod
    var directory: String? = nil
    let title: String
    @State private var opened: Opened?
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        AgentUsageBreakdownList(
            scope: scope, kind: kind, metric: metric, period: period, directory: directory,
            open: { opened = Opened(id: $0.id, title: $0.title) })
            .equatable()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .navigationDestination(item: $opened) { opened in
            AgentUsageBreakdownPage(
                scope: scope, kind: kind, metric: metric, period: period, directory: opened.id,
                title: AgentUsageBreakdown.directoryTitle(
                    opened.title, period: period, locale: locale, calendar: calendar))
        }
    }
}

struct AgentUsageBreakdownPlaceholder: View {
    var rowCount = 4

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<rowCount, id: \.self) { index in
                if index > 0 { Divider().padding(.leading, 18) }
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(Color.primary.opacity(0.18))
                            .frame(width: 8, height: 8)
                        Text(verbatim: "claude-sonnet-4-5")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(verbatim: "US$0,000.00")
                                .font(.subheadline.weight(.semibold))
                            Text(verbatim: "00% · 000M tokens")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .monospacedDigit()
                    }
                }
                .padding(.vertical, 8)
                .frame(minHeight: 56)
                .redacted(reason: .placeholder)
                .agentUsageShimmer()
            }
        }
        .accessibilityHidden(true)
    }
}

struct AgentUsagePartsBar: View, Equatable {
    let parts: [AgentUsageScope.ProgramPart]
    let metric: AgentUsageMetric
    let share: Double
    var height: CGFloat = 4

    var body: some View {
        let values = parts.compactMap { part -> (program: String, value: Double)? in
            let value = metric.value(of: part.summary)
            return value > 0 ? (part.program, value) : nil
        }
        let sum = values.reduce(0) { $0 + $1.value }
        Canvas { context, size in
            let width = size.width * min(max(share, 0.015), 1)
            guard width > 0, size.height > 0, sum > 0 else { return }
            let barRect = CGRect(x: 0, y: 0, width: width, height: size.height)
            let radius = min(height / 2, width / 2)
            if values.count == 1 {
                context.fill(
                    Path(roundedRect: barRect, cornerRadius: radius),
                    with: .color(AgentUsageStyle.color(for: values[0].program)))
                return
            }
            context.clip(to: Path(roundedRect: barRect, cornerRadius: radius))
            let gap: CGFloat = 1.5
            let gaps = CGFloat(values.count - 1) * gap
            let available = max(width - gaps, 0)
            var x: CGFloat = 0
            for entry in values {
                let segmentWidth = max(available * entry.value / sum, 0)
                if segmentWidth > 0 {
                    context.fill(
                        Path(CGRect(x: x, y: 0, width: segmentWidth, height: size.height)),
                        with: .color(AgentUsageStyle.color(for: entry.program)))
                }
                x += segmentWidth + gap
            }
        }
        .frame(height: height)
        .flipsForRightToLeftLayoutDirection(true)
        .accessibilityHidden(true)
    }
}

/// A calendar day: the scope's total, each Host's, and each program's
/// token-type split.
struct AgentUsageDaySheet: View {
    let scope: AgentUsageScope
    @State var selection: AgentUsageDaySelection
    @State private var kind = AgentUsageBreakdown.Kind.directories
    /// A regular-width page shows a form sheet: the sheet's own size class
    /// is compact, so the page decides.
    var isFormSheet = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    let summary = scope.day(selection.day)
                    Text(AgentUsageStyle.cost(summary.estimatedCostUSD, locale: locale))
                        .font(.system(size: 34, weight: .semibold))
                        .monospacedDigit()
                        .padding(.top, 10)
                    Text("Estimated API cost · \(AgentUsageStyle.tokens(summary.tokens.total, locale: locale)) tokens")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if scope.included.count > 1 { byHost }
                    byProgram
                    breakdown
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        // An iPhone keeps the page reachable above the sheet; a form sheet
        // floats over it at its full height.
        .presentationDetents(isFormSheet ? [.large] : [.fraction(0.65), .large])
        .presentationBackgroundInteraction(
            isFormSheet ? .disabled : .enabled(upThrough: .fraction(0.65)))
        // A partial-height sheet is glass on iOS 26, and the dashboard
        // behind it showed through the figures.
        .presentationBackground(Color(uiColor: .systemBackground))
    }

    private var header: some View {
        let index = selection.dates.firstIndex(of: selection.day)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                Text(AgentUsageCalendarDay.text(selection.day, locale: locale, calendar: calendar,
                    includesYear: false, includesWeekday: true))
                    .font(.title2.bold())
                Text(scope.included.count == 1
                    ? String(localized: "Token Usage on this Host") : String(localized: "Token Usage on these \(scope.included.count.formatted()) Hosts"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Previous Day", systemImage: "chevron.left") {
                if let index, index > 0 { selection.day = selection.dates[index - 1] }
            }
            .disabled(index.map { $0 == 0 } ?? true)
            Button("Next Day", systemImage: "chevron.right") {
                if let index, index < selection.dates.count - 1 { selection.day = selection.dates[index + 1] }
            }
            .disabled(index.map { $0 >= selection.dates.count - 1 } ?? true)
            Button("Close", systemImage: "xmark") { dismiss() }
                .foregroundStyle(.secondary)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .padding(.top, 20)
    }

    private var byHost: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("By Host").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(Array(scope.included.enumerated()), id: \.element.id) { index, host in
                    if index > 0 { Divider().padding(.leading, 30) }
                    let summary = AgentUsageScope.sum(host.programs.compactMap { program in
                        program.okTotals == nil ? nil
                            : program.tokenUsage.daily?.first { $0.date == selection.day }?.summary
                    })
                    HStack(spacing: 10) {
                        Image(systemName: "desktopcomputer").foregroundStyle(.secondary).frame(width: 20)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(host.name).font(.subheadline.weight(.medium))
                            Text([AgentUsageCalendarDay.text(selection.day, locale: locale, calendar: calendar,
                                includesYear: false), host.report.timeZone].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(AgentUsageStyle.cost(summary.estimatedCostUSD, locale: locale))
                                .font(.subheadline.weight(.semibold))
                            Text("\(AgentUsageStyle.tokens(summary.tokens.total, locale: locale)) tokens")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .monospacedDigit()
                    }
                    .frame(minHeight: 52)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 14)
            .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 16, style: .continuous))
        }
        .padding(.top, 18)
    }

    private var byProgram: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("By program").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(scope.programs) { program in
                let summary = program.dailyEntry(for: selection.day)?.summary
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Circle().fill(AgentUsageStyle.color(for: program.program)).frame(width: 8, height: 8)
                        Text(program.displayName).font(.subheadline.weight(.semibold))
                        Spacer(minLength: 8)
                        Text(summary.map { AgentUsageStyle.cost($0.estimatedCostUSD, locale: locale) } ?? "–")
                            .font(.subheadline.weight(.semibold))
                        Text(summary.map { String(localized: "\(AgentUsageStyle.tokens($0.tokens.total, locale: locale)) tokens") } ?? "")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 84, alignment: .trailing)
                    }
                    .monospacedDigit()
                    AgentUsageTokenSplit(tokens: summary?.tokens ?? .zero)
                }
                .padding(.top, 10)
                .accessibilityElement(children: .combine)
            }
            AgentUsageTokenLegend().padding(.top, 10)
        }
        .padding(.top, 16)
    }

    @ViewBuilder
    private var breakdown: some View {
        let period = AgentUsagePeriod.day(selection.day)
        let notes = scope.breakdownNotes(for: period)
        if scope.breakdownPeriod(for: period) == period {
            Picker("Breakdown", selection: $kind) {
                ForEach([AgentUsageBreakdown.Kind.directories, .models]) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.top, 20)
            AgentUsageBreakdown(scope: scope, kind: kind, metric: .cost, period: period, limit: 4)
                .equatable()
                .padding(.horizontal, 14)
                .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 16, style: .continuous))
                .padding(.top, 10)
            ForEach(notes, id: \.self) { note in
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
            }
        } else {
            links(notes: notes)
        }
    }

    private func links(notes: [String]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(notes, id: \.self) { note in
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 12)
                Divider()
            }
            ForEach([AgentUsageBreakdown.Kind.models, .directories]) { kind in
                let title = AgentUsageBreakdown.title(
                    kind, period: .range(.last30Days), locale: locale, calendar: calendar)
                if kind == .directories { Divider() }
                NavigationLink {
                    AgentUsageBreakdownPage(
                        scope: scope, kind: kind, metric: .cost, period: .range(.last30Days), title: title)
                } label: {
                    HStack {
                        Text(title)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.accentColor)
                    .frame(minHeight: 44)
                }
            }
        }
        .padding(.horizontal, 14)
        .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 16, style: .continuous))
        .padding(.top, 14)
    }
}

/// Usage Limits grouped by Host, never merged.
struct AgentUsageLimitsSheet: View {
    let entries: [AgentUsageHostEntry]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.usageConsole) private var usageConsole

    var body: some View {
        NavigationStack {
            List {
                Section {
                } header: {
                    Text("Usage Limits are shown per Host. Two Hosts signed in to the same account show the same windows.")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .textCase(nil)
                }
                ForEach(entries) { entry in
                    AgentUsageHostLimits(entry: entry, style: .rows)
                }
                if entries.isEmpty, usageConsole?.everyUsageHostIsOff == true {
                    Section {
                        Text("Usage is off for every Host.")
                            .foregroundStyle(.secondary)
                        NavigationLink("Usage Settings", value: AgentUsageSettingsRoute.usage)
                    }
                }
                Section {
                } footer: {
                    if entries.contains(where: \.store.limits.codex) {
                        CodexUsageLimitsNote()
                    }
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle("Usage Limits")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                if usageConsole != nil {
                    ToolbarItem(placement: .primaryAction) {
                        AgentUsageSettingsButton()
                    }
                }
            }
            .modifier(AgentUsageSettingsDestinations())
        }
    }
}


/// One Host's Usage Limits as list sections, one per card, the Host named
/// over the first.
struct AgentUsageHostLimits: View {
    let entry: AgentUsageHostEntry
    var style = AgentUsageLimitsView.Style.rows

    var body: some View {
        if case .available(let report) = entry.store.state, entry.isConnected,
            (!entry.store.isInitialLoading || report.hasReadyLimits)
        {
            let cards = AgentUsageLimitsCard.readings(for: report)
            ForEach(Array(cards.enumerated()), id: \.element.id) { @Sendable index, card in
                MainActorContent { section(card, isFirst: index == 0) }
            }
        } else {
            Section {
                AgentUsageContent(
                    state: !entry.isConnected
                        ? .failed(String(localized: "Not connected"))
                        : entry.store.isInitialLoading ? .loading : entry.store.state)
            } header: {
                header
            }
        }
    }

    private var header: some View {
        Label(entry.name, systemImage: "desktopcomputer")
            .font(.title3.bold())
            .foregroundStyle(.primary)
            .textCase(nil)
            .padding(.leading, -16)
    }

    private func section(_ card: AgentUsageLimitsCard, isFirst: Bool) -> some View {
        Section {
            switch card {
            case .limits(_, let program, _, _) where card.isOff:
                AgentUsageLimitsOffLink(program: program, hostID: entry.id)
                    .padding(.vertical, 4)
            case .limits(_, let program, let account, let limits):
                VStack(alignment: .leading, spacing: 6) {
                    AgentUsageProgramTitle(program: program, account: account, plan: limits.plan)
                    AgentUsageLimitsView(
                        program: program, limits: limits, showsTitle: false, style: style,
                        isRefreshing: entry.reading.isRefreshingLimits(for: program))
                }
                .padding(.vertical, 4)
            case .unread(_, let program, let account, let reason):
                AgentUsageUncountedAccount(program: program, account: account, reason: reason)
                    .padding(.vertical, 4)
            }
        } header: {
            if isFirst { header }
        }
    }
}

struct AgentUsageLimitsOffLink: View {
    let program: String
    let hostID: Host.ID
    var isCard = false
    @Environment(\.usageConsole) private var usageConsole

    var body: some View {
        if usageConsole == nil {
            label(isLink: false)
        } else if isCard {
            link.buttonStyle(.plain)
        } else {
            link
        }
    }

    private var link: some View {
        NavigationLink(value: AgentUsageSettingsRoute.host(hostID)) {
            label(isLink: true)
        }
    }

    @ViewBuilder
    private func label(isLink: Bool) -> some View {
        let content = HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 6) {
                AgentUsageProgramTitle(program: program)
                Text("Usage Limits are off.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text("Off").foregroundStyle(.secondary)
            if isLink && isCard {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        if isCard {
            content
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: .rect(cornerRadius: 24, style: .continuous))
        } else {
            content
        }
    }
}

/// An Account that adds nothing to Usage Limits, and why.
struct AgentUsageUncountedAccount: View {
    var program = "claude"
    let account: String
    let reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            AgentUsageProgramTitle(program: program, account: account)
            // Flush with the card's edge, like a readable card's source line.
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(reason).foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Under the Claude Code limits switch on an older plugin: the update
/// Claude Code Accounts need before Usage counts them. Accounts themselves
/// are managed in Settings › Agents & Accounts.
struct ClaudeAccountsRequirementNote: View {
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Claude Code Accounts")
            Text(note)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A program's name with its marker and, when the service reports one,
/// its plan.
struct AgentUsageProgramTitle: View {
    let program: String
    /// The Claude Code Account the card is for, named when the Host has
    /// several.
    var account: String?
    var plan: String?

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(AgentUsageStyle.color(for: program))
                .frame(width: 8, height: 8)
            Text(Self.title(program: program, account: account)).font(.headline)
            if let plan {
                Text(plan.capitalized)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Color(uiColor: .tertiarySystemFill), in: .rect(cornerRadius: 5))
            }
        }
    }

    /// "Claude Code", or "Claude Code · claude-2" for one of several
    /// Accounts.
    nonisolated static func title(program: String, account: String?) -> String {
        let name = AgentUsageReport.Program.displayName(for: program)
        return account.map { "\(name) · \($0)" } ?? name
    }
}
