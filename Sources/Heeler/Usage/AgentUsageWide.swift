import SwiftUI

/// The breakdown as a table, for an iPad's wide layout: rank, name, Host,
/// estimated API cost and tokens.
struct AgentUsageBreakdownTable: View, Equatable {
    let scope: AgentUsageScope
    let kind: AgentUsageBreakdown.Kind
    let metric: AgentUsageMetric
    let period: AgentUsagePeriod
    var limit = 5
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scope == rhs.scope
            && lhs.kind == rhs.kind
            && lhs.metric == rhs.metric
            && lhs.period == rhs.period
            && lhs.limit == rhs.limit
    }

    private var showsHost: Bool { kind == .directories && scope.included.count > 1 }
    private var showsDisclosure: Bool { kind == .directories }

    var body: some View {
        let rows = AgentUsageBreakdown.rows(
            kind, in: scope, period: period, metric: metric, locale: locale, calendar: calendar)
        let largest = rows.map { metric.value(of: $0.summary) }.max() ?? 0
        VStack(spacing: 0) {
            line(rank: Text("#"), name: Text(kind == .models ? "Model" : kind == .directories ? "Directory" : "Day"),
                host: Text("Host"), cost: Text("Est. cost"), tokens: Text("Tokens"), disclosure: false)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.vertical, 8)
                .accessibilityHidden(true)
            ForEach(Array(rows.prefix(limit).enumerated()), id: \.element.id) { index, row in
                Divider()
                rowView(row, rank: index + 1, largest: largest)
            }
            if rows.isEmpty {
                Divider()
                Text(period.emptyText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            Divider()
            HStack {
                if rows.count > limit {
                    NavigationLink(kind.showAll(rows.count)) {
                        AgentUsageBreakdownPage(
                            scope: scope, kind: kind, metric: metric, period: period,
                            title: AgentUsageBreakdown.title(kind, period: period, locale: locale, calendar: calendar))
                    }
                }
                Spacer(minLength: 8)
                Text(period.name(locale: locale, calendar: calendar)).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
        }
    }

    @ViewBuilder
    private func rowView(_ row: AgentUsageBreakdown.Row, rank: Int, largest: Double) -> some View {
        if row.children.isEmpty {
            rowContent(row, rank: rank, largest: largest)
        } else {
            NavigationLink {
                AgentUsageBreakdownPage(
                    scope: scope, kind: kind, metric: metric, period: period, directory: row.id,
                    title: AgentUsageBreakdown.directoryTitle(row.title, period: period, locale: locale, calendar: calendar))
            } label: {
                rowContent(row, rank: rank, largest: largest)
            }
            .buttonStyle(.plain)
        }
    }

    private func rowContent(_ row: AgentUsageBreakdown.Row, rank: Int, largest: Double) -> some View {
        // The bar under a name is relative to the largest row's.
        let share = largest > 0 ? metric.value(of: row.summary) / largest : 0
        let color = row.program.map(AgentUsageStyle.color(for:)) ?? Color.secondary
        let name = HStack(spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8).opacity(row.program == nil ? 0 : 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                if let parts = row.parts {
                    AgentUsagePartsBar(parts: parts, metric: metric, share: max(share, 3 / 32), height: 2)
                        .frame(width: 32)
                } else {
                    color.frame(width: max(32 * share, 3), height: 2)
                        .clipShape(.capsule)
                        .accessibilityHidden(true)
                }
            }
        }
        return line(
            rank: Text(rank.formatted()).foregroundStyle(.secondary),
            name: name,
            host: Text(row.host ?? "").foregroundStyle(.secondary),
            cost: Text(AgentUsageStyle.cost(row.summary.estimatedCostUSD, locale: locale)).fontWeight(.semibold),
            tokens: Text(AgentUsageStyle.tokens(row.summary.tokens.total, locale: locale)).foregroundStyle(.secondary),
            disclosure: !row.children.isEmpty)
            .font(.body)
            .frame(minHeight: 44)
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
            .accessibilityValue(AgentUsageBreakdown.partsDescription(row.parts, metric: metric, locale: locale))
    }

    private func line(
        rank: some View, name: some View, host: some View, cost: some View, tokens: some View, disclosure: Bool
    ) -> some View {
        HStack(spacing: 12) {
            rank.frame(width: 18, alignment: .leading)
            name.frame(maxWidth: .infinity, alignment: .leading)
            if showsHost {
                host.lineLimit(1).frame(width: 120, alignment: .leading)
            }
            cost.lineLimit(1).fixedSize().frame(minWidth: 96, alignment: .trailing)
            tokens.lineLimit(1).frame(width: 56, alignment: .trailing)
            if showsDisclosure {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(disclosure ? 1 : 0)
                    .frame(width: 10)
                    .accessibilityHidden(true)
            }
        }
        .monospacedDigit()
    }
}

struct AgentUsageBreakdownTablePlaceholder: View {
    let kind: AgentUsageBreakdown.Kind
    let showsHost: Bool
    let periodName: String
    var limit = 5

    var body: some View {
        VStack(spacing: 0) {
            line(rank: Text("#"), name: Text(kind == .models ? "Model" : kind == .directories ? "Directory" : "Day"),
                host: Text("Host"), cost: Text("Est. cost"), tokens: Text("Tokens"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.vertical, 8)
            ForEach(0..<limit, id: \.self) { index in
                Divider()
                line(
                    rank: Text(verbatim: (index + 1).formatted()).foregroundStyle(.secondary),
                    name: HStack(spacing: 8) {
                        Circle().fill(Color.primary.opacity(0.18)).frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: "claude-sonnet-4-5").lineLimit(1)
                            Color.primary.opacity(0.16).frame(width: 24, height: 2).clipShape(.capsule)
                        }
                    },
                    host: Text(verbatim: "Mac Studio").foregroundStyle(.secondary),
                    cost: Text(verbatim: "US$0,000.00").fontWeight(.semibold),
                    tokens: Text(verbatim: "000M").foregroundStyle(.secondary))
                    .font(.body)
                    .frame(minHeight: 44)
                    .redacted(reason: .placeholder)
                    .agentUsageShimmer()
            }
            Divider()
            HStack {
                Spacer(minLength: 8)
                Text(periodName).font(.footnote).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44)
        }
        .accessibilityHidden(true)
    }

    private func line(
        rank: some View, name: some View, host: some View, cost: some View, tokens: some View
    ) -> some View {
        HStack(spacing: 12) {
            rank.frame(width: 18, alignment: .leading)
            name.frame(maxWidth: .infinity, alignment: .leading)
            if showsHost {
                host.lineLimit(1).frame(width: 120, alignment: .leading)
            }
            cost.lineLimit(1).frame(width: 96, alignment: .trailing)
            tokens.lineLimit(1).frame(width: 56, alignment: .trailing)
            if kind == .directories {
                Color.clear.frame(width: 10)
            }
        }
        .monospacedDigit()
    }
}

/// Each Host's Usage Limits side by side on an iPad's wide layout: a card
/// per Host with a row per program or Claude Code Account, or, for one
/// Host with several Accounts, a card per Account and per other program.
struct AgentUsageLimitsStrip: View {
    let entries: [AgentUsageHostEntry]
    var isLoading = false
    let showDetails: () -> Void

    var body: some View {
        let activeEntries = isLoading ? entries : Self.activeEntries(entries)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Usage Limits").font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Usage Limits are shown per Host. Two Hosts signed in to the same account show the same windows.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("Details", action: showDetails)
            }
            if !isLoading, let cards = Self.accountCards(activeEntries) {
                let firstEntry = activeEntries.first
                AgentUsageTwoColumns(items: cards) { card in
                    readingCard(
                        card,
                        isRefreshing: firstEntry?.reading.isRefreshingLimits(for: card.program) ?? false)
                }
            } else if activeEntries.isEmpty {
                Button(action: showDetails) {
                    Text("Usage Limits are off.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                        .background(cardBackground)
                }
                .buttonStyle(.plain)
            } else {
                AgentUsageTwoColumns(items: activeEntries) { entry in
                    card(entry)
                }
            }
        }
    }

    static func activeReadings(for report: AgentUsageReport) -> [AgentUsageLimitsCard] {
        AgentUsageLimitsCard.readings(for: report).filter { card in
            if case .limits(_, _, _, let limits) = card, limits.state == "disabled" { return false }
            return true
        }
    }

    static func activeEntries(_ entries: [AgentUsageHostEntry]) -> [AgentUsageHostEntry] {
        entries.filter { entry in
            guard case .available(let report) = entry.store.state else { return true }
            return !activeReadings(for: report).isEmpty
        }
    }

    /// One Host's readings as cards when it has several Claude Code
    /// Accounts; nil keeps a card per Host.
    static func accountCards(_ entries: [AgentUsageHostEntry]) -> [AgentUsageLimitsCard]? {
        guard entries.count == 1, let entry = entries.first, entry.isConnected,
            case .available(let report) = entry.store.state
        else { return nil }
        let cards = activeReadings(for: report)
        return cards.contains { $0.account != nil } ? cards : nil
    }

    private func card(_ entry: AgentUsageHostEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(entry.name, systemImage: "desktopcomputer")
                .font(.headline)
            if isLoading || (entry.isConnected && entry.store.isInitialLoading && !entry.store.hasReadyLimits) {
                ForEach(0..<2, id: \.self) { _ in
                    Divider()
                    placeholderRow
                }
            } else if case .available(let report) = entry.store.state {
                ForEach(Self.activeReadings(for: report)) { reading in
                    Divider()
                    HStack(alignment: .top, spacing: 12) {
                        name(reading)
                        readingContent(
                            reading,
                            isRefreshing: entry.reading.isRefreshingLimits(for: reading.program))
                    }
                }
            } else {
                Divider()
                AgentUsageContent(state: entry.store.state).font(.subheadline)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(cardBackground)
    }

    private var placeholderRow: some View {
        HStack(alignment: .top, spacing: 12) {
            HStack(spacing: 7) {
                Circle().fill(Color.primary.opacity(0.18)).frame(width: 8, height: 8)
                Text(verbatim: "Claude Code").font(.subheadline.weight(.semibold))
            }
            .frame(width: 130, alignment: .leading)
            HStack(alignment: .top, spacing: 12) {
                ForEach(0..<2, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: "Weekly").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: "00% 0d 0h").font(.subheadline.weight(.semibold))
                        Capsule().fill(Color.primary.opacity(0.14)).frame(height: 4)
                    }
                    .frame(maxWidth: 120, alignment: .leading)
                }
            }
        }
        .redacted(reason: .placeholder)
        .agentUsageShimmer()
        .accessibilityHidden(true)
    }

    /// A Host card row's program, with the Claude Code Account on its own
    /// line below.
    private func name(_ reading: AgentUsageLimitsCard) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                Circle().fill(AgentUsageStyle.color(for: reading.program)).frame(width: 8, height: 8)
                Text(AgentUsageReport.Program.displayName(for: reading.program))
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let account = reading.account {
                Text(account)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 15)
            }
        }
        .frame(width: 130, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AgentUsageProgramTitle.title(program: reading.program, account: reading.account))
    }

    /// One program's or one Account's card, for a Host with several
    /// Accounts; the cards in a row share its height.
    private func readingCard(_ reading: AgentUsageLimitsCard, isRefreshing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if case .limits(_, let program, let account, let limits) = reading {
                AgentUsageProgramTitle(program: program, account: account, plan: limits.plan)
            } else {
                AgentUsageProgramTitle(program: reading.program, account: reading.account)
            }
            Divider()
            readingContent(reading, isRefreshing: isRefreshing)
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(cardBackground)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func readingContent(_ reading: AgentUsageLimitsCard, isRefreshing: Bool) -> some View {
        switch reading {
        case .limits(_, let program, _, let limits):
            AgentUsageLimitsView(
                program: program, limits: limits, showsTitle: false, style: .columns,
                isRefreshing: isRefreshing)
        case .unread(_, _, _, let reason):
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(reason).foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
    }

    private var cardBackground: some View {
        Color(uiColor: .secondarySystemGroupedBackground).clipShape(.rect(cornerRadius: 24, style: .continuous))
    }
}

/// An iPad's Usage Limits view: each program's windows in full, per Host
/// and Claude Code Account.
struct AgentUsageLimitsPage: View {
    let entries: [AgentUsageHostEntry]
    /// Back to Token Usage.
    let showTokenUsage: () -> Void
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Usage Limits").font(.title.bold())
                Text("Account windows as each service reports them")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            ForEach(entries) { entry in
                if entries.count > 1 {
                    Label(entry.name, systemImage: "desktopcomputer")
                        .font(.title3.bold())
                        .padding(.top, 8)
                }
                hostLimits(entry)
            }
            if entries.count == 1, let entry = entries.first,
                !entry.store.isInitialLoading,
                case .available = entry.store.state {
                tokenUsageCard(entry)
            }
        }
        .padding(.top, 12)
    }

    @ViewBuilder
    private func hostLimits(_ entry: AgentUsageHostEntry) -> some View {
        if entry.isConnected && entry.store.isInitialLoading && !entry.store.hasReadyLimits {
            HStack(alignment: .top, spacing: 30) {
                VStack(alignment: .leading, spacing: 16) {
                    loadingLimitsCard
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 16) {
                    loadingLimitsCard
                    if entry.id == entries.first?.id { perHostCard }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else if case .available(let report) = entry.store.state {
            let cards = AgentUsageLimitsCard.readings(for: report)
            HStack(alignment: .top, spacing: 30) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(cards.indices.filter { $0.isMultiple(of: 2) }, id: \.self) { index in
                        card(cards[index], entry: entry)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(cards.indices.filter { !$0.isMultiple(of: 2) }, id: \.self) { index in
                        card(cards[index], entry: entry)
                    }
                    if entry.id == entries.first?.id { perHostCard }
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        } else {
            AgentUsageContent(
                state: entry.isConnected ? entry.store.state : .failed(String(localized: "Not connected")))
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
                .background(cardBackground)
        }
    }

    @ViewBuilder
    private func card(_ card: AgentUsageLimitsCard, entry: AgentUsageHostEntry) -> some View {
        if case .limits(_, let program, _, _) = card, card.isOff {
            AgentUsageLimitsOffLink(program: program, hostID: entry.id, isCard: true)
        } else {
            readingCard(card, isRefreshing: entry.reading.isRefreshingLimits(for: card.program))
        }
    }

    private func readingCard(_ card: AgentUsageLimitsCard, isRefreshing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 12) {
                switch card {
                case .limits(_, let program, let account, let limits):
                    AgentUsageProgramTitle(program: program, account: account, plan: limits.plan)
                    AgentUsageLimitsView(
                        program: program, limits: limits, showsTitle: false, isRefreshing: isRefreshing)
                case .unread(_, let program, let account, let reason):
                    AgentUsageUncountedAccount(program: program, account: account, reason: reason)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
            .background(cardBackground)
            if case .limits(_, "codex", _, _) = card {
                CodexUsageLimitsNote()
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 18)
            }
        }
    }

    private var loadingLimitsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 7) {
                Circle().fill(Color.primary.opacity(0.18)).frame(width: 8, height: 8)
                Text(verbatim: "Claude Code").font(.headline)
            }
            Text(verbatim: "From Claude Code · updated 1 minute ago")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(verbatim: "Weekly")
                        Spacer()
                        Text(verbatim: "00%").font(.title3.weight(.semibold))
                    }
                    Capsule().fill(Color.primary.opacity(0.14)).frame(height: 6)
                    Text(verbatim: "Resets Dec 10, 12:00 PM")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .redacted(reason: .placeholder)
        .agentUsageShimmer()
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(cardBackground)
        .accessibilityHidden(true)
    }

    private var perHostCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "desktopcomputer").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text("Shown per Host").font(.headline)
                Text("Usage Limits are shown per Host. Two Hosts signed in to the same account show the same windows.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .accessibilityElement(children: .combine)
    }

    private func tokenUsageCard(_ entry: AgentUsageHostEntry) -> some View {
        let scope = AgentUsageScope.cached(for: [entry.reading])
        let total = scope.total(.last30Days)
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: "chart.bar.xaxis").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Token Usage on this Host").font(.headline)
                        Text("\(AgentUsageStyle.tokens(total.tokens.total, locale: locale)) tokens recorded in this Host’s Transcripts. Separate from Usage Limits.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(AgentUsageStyle.cost(total.estimatedCostUSD, locale: locale))
                            .font(.title2.weight(.semibold))
                            .monospacedDigit()
                        Text("Estimated API cost · Last 30 days")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                if !scope.dates.isEmpty { AgentUsageDayStrip(scope: scope) }
                Button(action: showTokenUsage) {
                    HStack(spacing: 4) {
                        Text("Show Estimated API Cost")
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    }
                }
            }
        }
        .padding(20)
        .background(cardBackground)
    }

    private var cardBackground: some View {
        Color(uiColor: .secondarySystemGroupedBackground).clipShape(.rect(cornerRadius: 24, style: .continuous))
    }
}

/// Items in two equal columns, filled left to right.
struct AgentUsageTwoColumns<Item: Identifiable, Content: View>: View {
    let items: [Item]
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        Grid(horizontalSpacing: 30, verticalSpacing: 16) {
            ForEach(Array(stride(from: 0, to: items.count, by: 2)), id: \.self) { start in
                GridRow(alignment: .top) {
                    content(items[start])
                    if start + 1 < items.count {
                        content(items[start + 1])
                    } else {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    }
                }
            }
        }
    }
}
