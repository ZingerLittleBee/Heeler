import Foundation

/// What the Usage tab shows for All Hosts or one Host. Token Usage adds up
/// across Hosts, whose Transcripts are distinct. Usage Limits never do: two
/// Hosts may share an account and the report carries no account identity,
/// so they stay per Host.
package struct AgentUsageScope: Equatable {
    package struct HostReading: Equatable, Identifiable {
        package let id: Host.ID
        package let name: String
        package let state: AgentUsageStore.State
        package var refreshFailure: String? = nil
        package var isRetryingRefresh = false
        package var isConnected = true
        package var readsOverHostHelper = false
        package var pluginVersion: PluginVersion? = nil
        package var isLoading = false
        package var isShowingCachedData = false

        package var isRefreshingLimits: Bool {
            guard refreshFailure == nil else { return false }
            if case .available(let report) = state, report.limitsRefreshing != nil || report.refreshingProviders != nil {
                return isConnected && (report.isLimitsRefreshing || (isLoading && !report.hasReadyLimits))
            }
            if isLoading { return true }
            guard isConnected else { return false }
            if isShowingCachedData { return true }
            if case .available(let report) = state, report.isLimitsRefreshing { return true }
            return false
        }

        package func isRefreshingLimits(for program: String) -> Bool {
            guard refreshFailure == nil else { return false }
            if case .available(let report) = state, report.limitsRefreshing != nil || report.refreshingProviders != nil {
                return isConnected && (report.isProgramLimitsRefreshing(program) || (isLoading && !report.hasReadyLimits))
            }
            return isRefreshingLimits
        }

        package init(
            id: Host.ID,
            name: String,
            state: AgentUsageStore.State,
            refreshFailure: String? = nil,
            isRetryingRefresh: Bool = false,
            isConnected: Bool = true,
            readsOverHostHelper: Bool = false,
            pluginVersion: PluginVersion? = nil,
            isLoading: Bool = false,
            isShowingCachedData: Bool = false
        ) {
            self.id = id
            self.name = name
            self.state = state
            self.refreshFailure = refreshFailure
            self.isRetryingRefresh = isRetryingRefresh
            self.isConnected = isConnected
            self.readsOverHostHelper = readsOverHostHelper
            self.pluginVersion = pluginVersion
            self.isLoading = isLoading
            self.isShowingCachedData = isShowingCachedData
        }
    }

    package struct IncludedHost: Equatable, Identifiable {
        package let id: Host.ID
        package let name: String
        package let report: AgentUsageReport
        package let refreshFailure: String?
        package let isRetryingRefresh: Bool
        package let isConnected: Bool
        package let readsOverHostHelper: Bool
        package let pluginVersion: PluginVersion?
        package let last30Days: AgentUsageReport.Summary
        package let isLoading: Bool
        package let isShowingCachedData: Bool

        package var programs: [AgentUsageReport.Program] { report.programs ?? [] }

        package var isRefreshingLimits: Bool {
            guard refreshFailure == nil else { return false }
            if report.limitsRefreshing != nil || report.refreshingProviders != nil {
                return isConnected && (report.isLimitsRefreshing || (isLoading && !report.hasReadyLimits))
            }
            if isLoading { return true }
            return isConnected && (report.isLimitsRefreshing || isShowingCachedData)
        }

        package func isRefreshingLimits(for program: String) -> Bool {
            guard refreshFailure == nil else { return false }
            if report.limitsRefreshing != nil || report.refreshingProviders != nil {
                return isConnected && (report.isProgramLimitsRefreshing(program) || (isLoading && !report.hasReadyLimits))
            }
            return isRefreshingLimits
        }

        package init(
            id: Host.ID,
            name: String,
            report: AgentUsageReport,
            refreshFailure: String?,
            isRetryingRefresh: Bool,
            isConnected: Bool,
            readsOverHostHelper: Bool,
            pluginVersion: PluginVersion?,
            last30Days: AgentUsageReport.Summary,
            isLoading: Bool,
            isShowingCachedData: Bool
        ) {
            self.id = id
            self.name = name
            self.report = report
            self.refreshFailure = refreshFailure
            self.isRetryingRefresh = isRetryingRefresh
            self.isConnected = isConnected
            self.readsOverHostHelper = readsOverHostHelper
            self.pluginVersion = pluginVersion
            self.last30Days = last30Days
            self.isLoading = isLoading
            self.isShowingCachedData = isShowingCachedData
        }
    }

    /// A Host the scope leaves out, and why.
    package struct ExcludedHost: Equatable, Identifiable {
        package let id: Host.ID
        package let name: String
        package let exclusion: AgentUsageExclusion

        /// The short line the Host shows in place of its figures.
        package var reason: String { exclusion.reason }

        package init(
            id: Host.ID,
            name: String,
            exclusion: AgentUsageExclusion
        ) {
            self.id = id
            self.name = name
            self.exclusion = exclusion
        }
    }

    package struct ProgramPart: Equatable, Identifiable {
        package let program: String
        package let summary: AgentUsageReport.Summary
        package var id: String { program }

        package init(
            program: String,
            summary: AgentUsageReport.Summary
        ) {
            self.program = program
            self.summary = summary
        }
    }

    package struct DirectoryUsage: Equatable, Identifiable {
        package let hostID: Host.ID
        package let hostName: String
        package let path: String
        package let parts: [ProgramPart]
        package let paths: [DirectoryUsage]
        package var summary: AgentUsageReport.Summary { AgentUsageScope.sum(parts.map(\.summary)) }
        package var id: String { "\(hostID)\u{0}\(path)" }

        package init(
            hostID: Host.ID,
            hostName: String,
            path: String,
            parts: [ProgramPart],
            paths: [DirectoryUsage] = []
        ) {
            self.hostID = hostID
            self.hostName = hostName
            self.path = path
            self.parts = parts
            self.paths = paths
        }
    }

    package struct ModelUsage: Equatable, Identifiable {
        package let program: String
        package let model: String
        package let summary: AgentUsageReport.Summary
        package var priced: Bool { (summary.unpricedTokens ?? 0) == 0 }
        package var id: String { "\(program)\u{0}\(model)" }

        package init(
            program: String,
            model: String,
            summary: AgentUsageReport.Summary
        ) {
            self.program = program
            self.model = model
            self.summary = summary
        }
    }

    package struct Program: Equatable, Identifiable {
        package let program: String
        package let totals: AgentUsageReport.Totals
        package let daily: [AgentUsageReport.Daily]
        private let dailyByDate: [String: AgentUsageReport.Daily]

        package init(program: String, totals: AgentUsageReport.Totals, daily: [AgentUsageReport.Daily]) {
            self.program = program
            self.totals = totals
            self.daily = daily
            var index: [String: AgentUsageReport.Daily] = [:]
            index.reserveCapacity(daily.count)
            for entry in daily where index[entry.date] == nil {
                index[entry.date] = entry
            }
            dailyByDate = index
        }

        package func dailyEntry(for date: String) -> AgentUsageReport.Daily? {
            dailyByDate[date]
        }

        package var id: String { program }
        package var displayName: String { AgentUsageReport.Program.displayName(for: program) }
    }

    package let included: [IncludedHost]
    package let excluded: [ExcludedHost]
    package let loading: [HostReading]
    package let programs: [Program]
    package let dates: [String]
    private let dailyTotalsByDate: [String: AgentUsageReport.Summary]
    private let todayTotal: AgentUsageReport.Summary
    private let last7DaysTotal: AgentUsageReport.Summary
    private let last30DaysTotal: AgentUsageReport.Summary

    package init(readings: [HostReading]) {
        var included: [IncludedHost] = []
        var excluded: [ExcludedHost] = []
        var loading: [HostReading] = []
        for reading in readings {
            switch reading.state {
            case .available(let report):
                included.append(IncludedHost(
                    id: reading.id, name: reading.name, report: report,
                    refreshFailure: reading.refreshFailure,
                    isRetryingRefresh: reading.isRetryingRefresh,
                    isConnected: reading.isConnected,
                    readsOverHostHelper: reading.readsOverHostHelper,
                    pluginVersion: reading.pluginVersion,
                    last30Days: Self.sum((report.programs ?? []).compactMap(\.okTotals?.last30Days)),
                    isLoading: reading.isLoading,
                    isShowingCachedData: reading.isShowingCachedData))
            case _ where !reading.isConnected:
                excluded.append(ExcludedHost(id: reading.id, name: reading.name, exclusion: .notConnected))
            case .idle, .loading:
                loading.append(reading)
            default:
                excluded.append(ExcludedHost(
                    id: reading.id, name: reading.name, exclusion: Self.exclusion(for: reading.state)))
            }
        }
        self.included = included
        self.excluded = excluded
        self.loading = loading
        let programs = Self.programs(in: included)
        self.programs = programs
        var summariesByDate: [String: [AgentUsageReport.Summary]] = [:]
        for program in programs {
            for entry in program.daily {
                summariesByDate[entry.date, default: []].append(entry.summary)
            }
        }
        dates = summariesByDate.keys.sorted()
        var totalsByDate: [String: AgentUsageReport.Summary] = [:]
        totalsByDate.reserveCapacity(summariesByDate.count)
        for (date, entries) in summariesByDate {
            totalsByDate[date] = Self.sum(entries)
        }
        dailyTotalsByDate = totalsByDate
        todayTotal = Self.sum(programs.map(\.totals.today))
        last7DaysTotal = Self.sum(programs.map(\.totals.last7Days))
        last30DaysTotal = Self.sum(programs.map(\.totals.last30Days))
    }

    package var isEmpty: Bool { included.isEmpty }

    package var isInitialLoading: Bool {
        if included.isEmpty { return !loading.isEmpty }
        return included.allSatisfy { $0.isConnected && $0.report.isAwaitingInitialScan && $0.refreshFailure == nil }
    }

    package var hasReadyLimits: Bool {
        included.contains { $0.report.hasReadyLimits }
    }

    @MainActor
    package static func cached(for readings: [HostReading]) -> Self {
        AgentUsageScopeMemo.scope(for: readings)
    }

    package var refreshing: Bool {
        included.contains { $0.isConnected && $0.report.refreshing == true && $0.refreshFailure == nil }
    }

    package var isRefreshing: Bool {
        refreshing || included.contains { $0.isConnected && $0.isLoading && $0.refreshFailure == nil }
    }

    package var isShowingCachedData: Bool {
        !included.isEmpty && included.contains(where: \.isShowingCachedData)
    }

    package var timeZones: [String] {
        var zones: [String] = []
        for host in included {
            if let zone = host.report.timeZone, !zones.contains(zone) { zones.append(zone) }
        }
        return zones
    }

    package var dayNote: String? {
        let zones = timeZones
        if zones.count > 1 {
            return String(localized: "Days follow each Host’s time zone (\(zones.joined(separator: ", "))).")
        }
        return zones.first.map { String(localized: "Days shown in \($0).") }
    }

    package func total(_ range: AgentUsageRange) -> AgentUsageReport.Summary {
        switch range {
        case .today: todayTotal
        case .last7Days: last7DaysTotal
        case .last30Days: last30DaysTotal
        }
    }

    package func day(_ date: String) -> AgentUsageReport.Summary {
        dailyTotalsByDate[date] ?? AgentUsageReport.Summary(tokens: .zero, estimatedCostUSD: 0, unpricedTokens: 0)
    }

    package func directories(in period: AgentUsagePeriod) -> [DirectoryUsage] {
        let order = programs.map(\.program)
        let programParts = { (parts: [String: [AgentUsageReport.Summary]]) in
            order.compactMap { program in
                parts[program].map { ProgramPart(program: program, summary: Self.sum($0)) }
            }
        }
        var keys: [String] = []
        var rows: [String: DirectoryTally] = [:]
        for host in included {
            for program in host.programs where program.okTotals != nil {
                for part in program.tokenUsage.directoryParts(in: period) ?? [] {
                    let key = "\(host.id)\u{0}\(part.name)"
                    if rows[key] == nil {
                        keys.append(key)
                        rows[key] = DirectoryTally(host: host, path: part.name)
                    }
                    rows[key]?.add(part, program: program.program)
                }
            }
        }
        return keys.compactMap { key in
            guard let row = rows[key] else { return nil }
            let members = row.memberOrder.compactMap { path in
                row.members[path].map {
                    DirectoryUsage(hostID: row.host.id, hostName: row.host.name, path: path, parts: programParts($0))
                }
            }
            return DirectoryUsage(
                hostID: row.host.id, hostName: row.host.name, path: row.path, parts: programParts(row.parts),
                paths: members.count == 1 && members[0].path == row.path ? [] : members)
        }
    }

    private struct DirectoryTally {
        let host: IncludedHost
        let path: String
        var parts: [String: [AgentUsageReport.Summary]] = [:]
        var memberOrder: [String] = []
        var members: [String: [String: [AgentUsageReport.Summary]]] = [:]

        mutating func add(_ part: AgentUsageReport.Part, program: String) {
            parts[program, default: []].append(part.summary)
            for member in part.paths ?? [part] {
                if members[member.name] == nil { memberOrder.append(member.name) }
                members[member.name, default: [:]][program, default: []].append(member.summary)
            }
        }
    }

    package func models(in period: AgentUsagePeriod) -> [ModelUsage] {
        programs.flatMap { program in
            var order: [String] = []
            var entries: [String: [AgentUsageReport.Summary]] = [:]
            for host in included {
                for usage in host.programs where usage.program == program.program && usage.okTotals != nil {
                    for part in usage.tokenUsage.modelParts(in: period) ?? [] {
                        if entries[part.name] == nil { order.append(part.name) }
                        entries[part.name, default: []].append(part.summary)
                    }
                }
            }
            return order.map { model in
                ModelUsage(program: program.program, model: model, summary: Self.sum(entries[model] ?? []))
            }
        }
    }

    package func hostsWithoutBreakdowns(in period: AgentUsagePeriod) -> [IncludedHost] {
        included.filter { host in
            host.programs.contains { $0.okTotals != nil && $0.tokenUsage.directoryParts(in: period) == nil }
        }
    }

    package func breakdownPeriod(for period: AgentUsagePeriod) -> AgentUsagePeriod {
        let lacking = hostsWithoutBreakdowns(in: period)
        return !lacking.isEmpty && lacking.count == included.count ? .range(.last30Days) : period
    }

    package func breakdownNotes(for period: AgentUsagePeriod) -> [String] {
        hostsWithoutBreakdowns(in: period).map { host in
            let note = Self.breakdownsRequirement(
                readsOverHostHelper: host.readsOverHostHelper, pluginVersion: host.pluginVersion)
            return included.count == 1
                ? note
                : String(
                    localized: "Usage note about one Host", defaultValue: "\(host.name): \(note)",
                    comment: "A note about one of several Hosts: the Host's name, then the note")
        }
    }

    package static func breakdownsRequirement(readsOverHostHelper: Bool, pluginVersion: PluginVersion?) -> String {
        if readsOverHostHelper {
            let helper = String(describing: HostHelperCompatibility.firstWithDailyUsageBreakdowns)
            return String(localized: "Directories and models by day need Host Helper \(helper) or newer.")
        }
        if let pluginVersion {
            return HeelerPluginFeature.dailyUsageBreakdowns.requirementNote(installed: pluginVersion)
        }
        let plugin = String(describing: HeelerPluginFeature.dailyUsageBreakdowns.minimumVersion)
        return String(localized: "Directories and models by day need plugin \(plugin) or newer.")
    }

    /// One Claude Code Account's part of its program for a range.
    package struct AccountUsage: Equatable, Identifiable {
        package let id: String
        package let name: String
        /// nil when its Token Usage could not be read; zero when it has
        /// none recorded yet.
        package let summary: AgentUsageReport.Summary?

        package init(
            id: String,
            name: String,
            summary: AgentUsageReport.Summary?
        ) {
            self.id = id
            self.name = name
            self.summary = summary
        }
    }

    /// The readable Accounts that make up `program` for a range, in Account
    /// order, when the scope is one Host with more than one. Accounts belong
    /// to their Host, so a scope of several Hosts keeps program totals only;
    /// the program's own figures already add its Accounts up.
    package func accounts(of program: String, range: AgentUsageRange) -> [AccountUsage] {
        guard included.count == 1, let host = included.first,
            let accounts = host.programs.first(where: { $0.program == program })?.accounts
        else { return [] }
        let readable = accounts.filter(\.isReadable)
        guard readable.count > 1 else { return [] }
        return readable.map { account in
            let usage = account.tokenUsage
            let summary: AgentUsageReport.Summary? = switch usage?.state {
            case "ok"?: usage?.totals.map(range.summary(in:))
            case "noData"?: .init(tokens: .zero, estimatedCostUSD: 0, unpricedTokens: 0)
            default: nil
            }
            return AccountUsage(id: account.id, name: account.displayName, summary: summary)
        }
    }

    /// Why a Host that cannot be added up is left out. A Host still on its
    /// first read lists as loading and one that reports is added up, so
    /// neither is left out; both read as not read yet here.
    package static func exclusion(for state: AgentUsageStore.State) -> AgentUsageExclusion {
        switch state {
        case .idle, .loading, .available: .notReadYet
        case .requirement: .needsPlugin
        case .unsupportedPlatform: .unsupportedPlatform
        case .hostHelper(let need): need.exclusion
        case .runtimeMissing: .noAgentActivity
        case .updateRequired: .updateRequired
        case .failed: .readFailed
        }
    }

    package static func sum(_ summaries: [AgentUsageReport.Summary]) -> AgentUsageReport.Summary {
        guard !summaries.isEmpty else {
            return AgentUsageReport.Summary(tokens: .zero, estimatedCostUSD: 0, unpricedTokens: 0)
        }
        var input: Int64 = 0
        var cacheRead: Int64 = 0
        var cacheWrite: Int64 = 0
        var output: Int64 = 0
        var reasoning: Int64 = 0
        var total: Int64 = 0
        var cost: Double = 0
        var hasPriced = false
        var unpricedTokens: Int64 = 0
        for summary in summaries {
            input += summary.tokens.input
            cacheRead += summary.tokens.cacheRead
            cacheWrite += summary.tokens.cacheWrite
            output += summary.tokens.output
            reasoning += summary.tokens.reasoning
            total += summary.tokens.total
            if let estimated = summary.estimatedCostUSD {
                cost += estimated
                hasPriced = true
            }
            unpricedTokens += summary.unpricedTokens ?? 0
        }
        return AgentUsageReport.Summary(
            tokens: AgentUsageReport.Tokens(
                input: input, cacheRead: cacheRead, cacheWrite: cacheWrite,
                output: output, reasoning: reasoning, total: total),
            estimatedCostUSD: hasPriced ? cost : nil,
            unpricedTokens: unpricedTokens)
    }

    private static func programs(in hosts: [IncludedHost]) -> [Program] {
        var order: [String] = []
        var byProgram: [String: [(String, AgentUsageReport.Program.TokenUsage)]] = [:]
        for host in hosts {
            for program in host.programs where program.okTotals != nil {
                if byProgram[program.program] == nil { order.append(program.program) }
                byProgram[program.program, default: []].append((host.name, program.tokenUsage))
            }
        }
        return order.compactMap { name in
            guard let usages = byProgram[name] else { return nil }
            let totals = usages.compactMap(\.1.totals)
            var days: [String: [AgentUsageReport.Summary]] = [:]
            for (_, usage) in usages {
                for day in usage.daily ?? [] { days[day.date, default: []].append(day.summary) }
            }
            return Program(
                program: name,
                totals: AgentUsageReport.Totals(
                    today: sum(totals.map(\.today)),
                    last7Days: sum(totals.map(\.last7Days)),
                    last30Days: sum(totals.map(\.last30Days))),
                daily: days.keys.sorted().map { date in
                    let day = sum(days[date] ?? [])
                    return AgentUsageReport.Daily(
                        date: date, tokens: day.tokens, estimatedCostUSD: day.estimatedCostUSD,
                        unpricedTokens: day.unpricedTokens)
                })
        }
    }
}

extension AgentUsageReport.Tokens {
    package static let zero = Self(input: 0, cacheRead: 0, cacheWrite: 0, output: 0, reasoning: 0, total: 0)

    package static func sum(_ tokens: [Self]) -> Self {
        tokens.reduce(.zero) { sum, next in
            Self(input: sum.input + next.input, cacheRead: sum.cacheRead + next.cacheRead,
                cacheWrite: sum.cacheWrite + next.cacheWrite, output: sum.output + next.output,
                reasoning: sum.reasoning + next.reasoning, total: sum.total + next.total)
        }
    }
}

package enum AgentUsagePeriod: Hashable, Sendable {
    case range(AgentUsageRange)
    case day(String)
}

extension AgentUsageReport.Program.TokenUsage {
    package var hasDailyBreakdowns: Bool {
        totals?.today.directories != nil && totals?.today.models != nil
    }

    package func directoryParts(in period: AgentUsagePeriod) -> [AgentUsageReport.Part]? {
        switch period {
        case .range(.last30Days):
            totals?.last30Days.directories ?? (directories ?? []).map {
                AgentUsageReport.Part(
                    name: $0.path, totalTokens: $0.tokens.total, estimatedCostUSD: $0.estimatedCostUSD,
                    unpricedTokens: $0.unpricedTokens)
            }
        case .range(let range):
            hasDailyBreakdowns ? totals.flatMap { range.summary(in: $0).directories } ?? [] : nil
        case .day(let date):
            hasDailyBreakdowns ? daily?.first { $0.date == date }?.directories ?? [] : nil
        }
    }

    package func modelParts(in period: AgentUsagePeriod) -> [AgentUsageReport.Part]? {
        switch period {
        case .range(.last30Days):
            totals?.last30Days.models ?? (models ?? []).map {
                AgentUsageReport.Part(
                    name: $0.model, totalTokens: $0.tokens.total, estimatedCostUSD: $0.estimatedCostUSD,
                    unpricedTokens: $0.unpricedTokens)
            }
        case .range(let range):
            hasDailyBreakdowns ? totals.flatMap { range.summary(in: $0).models } ?? [] : nil
        case .day(let date):
            hasDailyBreakdowns ? daily?.first { $0.date == date }?.models ?? [] : nil
        }
    }
}

extension AgentUsageReport.Part {
    package var summary: AgentUsageReport.Summary {
        .init(
            tokens: .init(input: 0, cacheRead: 0, cacheWrite: 0, output: 0, reasoning: 0, total: totalTokens),
            estimatedCostUSD: estimatedCostUSD, unpricedTokens: unpricedTokens)
    }
}

extension AgentUsageReport.Program {
    /// The totals of Token Usage that read ok.
    package var okTotals: AgentUsageReport.Totals? {
        tokenUsage.state == "ok" ? tokenUsage.totals : nil
    }
}

extension AgentUsageReport.Daily {
    package var summary: AgentUsageReport.Summary {
        .init(tokens: tokens, estimatedCostUSD: estimatedCostUSD, unpricedTokens: unpricedTokens)
    }
}

@MainActor
private enum AgentUsageScopeMemo {
    private static var entries: [(readings: [AgentUsageScope.HostReading], scope: AgentUsageScope)] = []

    static func scope(for readings: [AgentUsageScope.HostReading]) -> AgentUsageScope {
        if let index = entries.firstIndex(where: { $0.readings == readings }) {
            return entries[index].scope
        }
        let built = AgentUsageScope(readings: readings)
        if entries.count >= 8 {
            entries.removeFirst()
        }
        entries.append((readings, built))
        return built
    }
}
