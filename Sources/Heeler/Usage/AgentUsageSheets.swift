import SwiftUI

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
                chip(card, hostID: host.id, hostName: host.name, isRefreshing: host.isRefreshingLimits, now: now)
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
                || (isRefreshing && limits.reason != "singleSignIn")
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

    struct Row: Identifiable {
        let id: String
        let program: String?
        let title: String
        var location: [String] = []
        /// The Host a directory is on, when the scope has several.
        var host: String? = nil
        let summary: AgentUsageReport.Summary
        let priced: Bool
        var parts: [AgentUsageScope.ProgramPart]? = nil
    }

    let scope: AgentUsageScope
    let kind: Kind
    let metric: AgentUsageMetric
    let period: AgentUsagePeriod
    /// Rows before Show All; nil shows every row.
    var limit: Int?
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        let rows = Self.rows(kind, in: scope, period: period, metric: metric, locale: locale, calendar: calendar)
        let total = rows.reduce(0) { $0 + metric.value(of: $1.summary) }
        let largest = rows.map { metric.value(of: $0.summary) }.max() ?? 0
        let shown = limit.map { Array(rows.prefix($0)) } ?? rows
        VStack(spacing: 0) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, row in
                if index > 0 { Divider().padding(.leading, row.parts == nil ? 18 : 0) }
                rowView(row, total: total, largest: largest)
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
                    List {
                        AgentUsageBreakdown(scope: scope, kind: kind, metric: metric, period: period)
                    }
                    .navigationTitle(Self.title(kind, period: period, locale: locale, calendar: calendar))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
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

    private func rowView(_ row: Row, total: Double, largest: Double) -> some View {
        let value = metric.value(of: row.summary)
        return VStack(alignment: .leading, spacing: 7) {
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
                        ViewThatFits(in: .horizontal) {
                            ForEach(row.location, id: \.self) { location in
                                Text(row.host.map { "\($0) · \(location)" } ?? location)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(AgentUsageStyle.value(row.summary, metric: metric, locale: locale))
                        .font(.subheadline.weight(.semibold))
                    Text("\(AgentUsageStyle.share(value, of: total, locale: locale)) · \(metric == .cost ? String(localized: "\(AgentUsageStyle.tokens(row.summary.tokens.total, locale: locale)) tokens") : AgentUsageStyle.cost(row.summary.estimatedCostUSD, locale: locale))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !row.priced {
                        Text("Includes unpriced tokens").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
                .layoutPriority(1)
            }
            if let parts = row.parts {
                AgentUsagePartsBar(parts: parts, metric: metric, share: largest > 0 ? value / largest : 0)
            }
        }
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Self.partsDescription(row.parts, metric: metric, locale: locale))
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
        locale: Locale, calendar: Calendar
    ) -> [Row] {
        let rows: [Row]
        switch kind {
        case .models:
            rows = scope.models(in: period).map { model in
                Row(id: model.id, program: model.program, title: model.model,
                    summary: model.summary, priced: model.priced)
            }
        case .directories:
            let showsHost = scope.included.count > 1
            rows = scope.directories(in: period).map { entry in
                let name = (entry.path as NSString).lastPathComponent
                let summary = entry.summary
                return Row(id: entry.id, program: nil, title: name.isEmpty ? entry.path : name,
                    location: directoryLocation(entry.path), host: showsHost ? entry.hostName : nil,
                    summary: summary, priced: (summary.unpricedTokens ?? 0) == 0, parts: entry.parts)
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
        return rows.sorted { left, right in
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

struct AgentUsagePartsBar: View {
    let parts: [AgentUsageScope.ProgramPart]
    let metric: AgentUsageMetric
    let share: Double
    var height: CGFloat = 4

    var body: some View {
        let values = parts.map { (program: $0.program, value: metric.value(of: $0.summary)) }.filter { $0.value > 0 }
        let sum = values.reduce(0) { $0 + $1.value }
        GeometryReader { proxy in
            let width = proxy.size.width * min(max(share, 0.015), 1)
            let gaps = CGFloat(max(values.count - 1, 0)) * 1.5
            HStack(spacing: 1.5) {
                ForEach(values, id: \.program) { entry in
                    AgentUsageStyle.color(for: entry.program)
                        .frame(width: sum > 0 ? max((width - gaps) * entry.value / sum, 0) : 0)
                }
            }
            .frame(width: width, alignment: .leading)
            .clipShape(.rect(cornerRadius: height / 2))
        }
        .frame(height: height)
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
                    List {
                        AgentUsageBreakdown(scope: scope, kind: kind, metric: .cost, period: .range(.last30Days))
                    }
                    .navigationTitle(title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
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

/// One card of a Host's Usage Limits, in the order the Usage Limits sheet
/// and an iPad's Limits view show them: Claude Code's windows, then each
/// other program's.
enum AgentUsageLimitsCard: Identifiable, Equatable {
    /// A program's windows, or one of its Accounts', named and with its
    /// report id when the Host has several.
    case limits(accountID: String?, program: String, account: String?, limits: AgentUsageReport.Program.UsageLimits)
    /// An Account that adds nothing, and why.
    case unread(accountID: String, program: String, account: String, reason: String)

    /// The program, or the program and the Account's report id, which
    /// stays unique on a Host when names do not.
    var id: String {
        switch self {
        case .limits(let accountID, let program, _, _): accountID.map { "\(program).\($0)" } ?? program
        case .unread(let accountID, let program, _, _): "\(program).\(accountID)"
        }
    }

    var program: String {
        switch self {
        case .limits(_, let program, _, _), .unread(_, let program, _, _): program
        }
    }

    /// The Account a card is for, when its Host has several.
    var account: String? {
        switch self {
        case .limits(_, _, let account, _): account
        case .unread(_, _, let account, _): account
        }
    }

    var isOff: Bool {
        if case .limits(_, _, _, let limits) = self { limits.state == "disabled" } else { false }
    }

    /// The cards of a Host, in order: a program whose limits are turned off
    /// as one card saying so.
    static func readings(for report: AgentUsageReport) -> [Self] {
        (report.programs ?? []).flatMap { program -> [Self] in
            let whole = Self.limits(
                accountID: nil, program: program.program, account: nil, limits: program.usageLimits)
            if (program.program == "claude" || program.program == "codex" || program.program == "agy"),
                program.usageLimits.state == "disabled"
            {
                return [whole]
            }
            return accountCards(program)
        }
    }

    /// One card per Account while a program has several (Claude Code from
    /// plugin 0.8.0, Codex from 0.9.0); otherwise the program's own.
    private static func accountCards(_ program: AgentUsageReport.Program) -> [Self] {
        let accounts = program.accounts ?? []
        guard accounts.count > 1 else {
            return [.limits(accountID: nil, program: program.program, account: nil, limits: program.usageLimits)]
        }
        // An Account the plugin counts always reports limits; without them
        // it reads as a failed reading rather than borrowing another's.
        let unknown = AgentUsageReport.Program.UsageLimits(
            state: "error", reason: nil, source: nil, observedAt: nil, retryAt: nil, plan: nil, windows: nil)
        let counted = accounts.filter(\.isReadable).map { account in
            Self.limits(
                accountID: account.id, program: program.program, account: account.displayName,
                limits: account.usageLimits ?? (account.isDefault ? program.usageLimits : unknown))
        }
        let uncounted = accounts.filter { !$0.isReadable }.map { account in
            Self.unread(
                accountID: account.id, program: program.program, account: account.displayName,
                reason: AccountsListing.stateLine(account.state) ?? "")
        }
        return counted + uncounted
    }
}

/// One Host's Usage Limits as list sections, one per card, the Host named
/// over the first.
struct AgentUsageHostLimits: View {
    let entry: AgentUsageHostEntry
    var style = AgentUsageLimitsView.Style.rows

    var body: some View {
        if case .available(let report) = entry.store.state, entry.isConnected, !entry.store.isInitialLoading {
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
                        isRefreshing: entry.reading.isRefreshingLimits)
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
