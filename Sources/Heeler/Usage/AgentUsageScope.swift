import Foundation

/// What the Usage tab shows for All Hosts or one Host. Token Usage adds up
/// across Hosts, whose Transcripts are distinct. Usage Limits never do: two
/// Hosts may share an account and the report carries no account identity,
/// so they stay per Host.
struct AgentUsageScope: Equatable {
    /// One Host as the scope reads it.
    struct HostReading: Equatable, Identifiable {
        let id: Host.ID
        let name: String
        let state: AgentUsageStore.State
        var refreshFailure: String? = nil
        var isRetryingRefresh = false
        /// A Host's Usage has a connection to answer over: without one it
        /// cannot answer until it reconnects. See
        /// `ConsoleStore.agentUsageEntries(for:)`, which sets it per Server Kind.
        var isConnected = true
        var readsOverHostHelper = false
        var pluginVersion: PluginVersion? = nil
    }

    /// A Host whose report the scope adds up.
    struct IncludedHost: Equatable, Identifiable {
        let id: Host.ID
        let name: String
        let report: AgentUsageReport
        let refreshFailure: String?
        let isRetryingRefresh: Bool
        let isConnected: Bool
        let readsOverHostHelper: Bool
        let pluginVersion: PluginVersion?
        let last30Days: AgentUsageReport.Summary

        var programs: [AgentUsageReport.Program] { report.programs ?? [] }
    }

    /// A Host the scope leaves out, and why.
    struct ExcludedHost: Equatable, Identifiable {
        let id: Host.ID
        let name: String
        let exclusion: AgentUsageExclusion

        /// The short line the Host shows in place of its figures.
        var reason: String { exclusion.reason }
    }

    struct ProgramPart: Equatable, Identifiable {
        let program: String
        let summary: AgentUsageReport.Summary
        var id: String { program }
    }

    struct DirectoryUsage: Equatable, Identifiable {
        let hostID: Host.ID
        let hostName: String
        let path: String
        let parts: [ProgramPart]
        var summary: AgentUsageReport.Summary { AgentUsageScope.sum(parts.map(\.summary)) }
        var id: String { "\(hostID)\u{0}\(path)" }
    }

    struct ModelUsage: Equatable, Identifiable {
        let program: String
        let model: String
        let summary: AgentUsageReport.Summary
        var priced: Bool { (summary.unpricedTokens ?? 0) == 0 }
        var id: String { "\(program)\u{0}\(model)" }
    }

    /// One program's Token Usage across the scope's Hosts.
    struct Program: Equatable, Identifiable {
        let program: String
        let totals: AgentUsageReport.Totals
        /// Days by the date each Host reported, in its own time zone.
        let daily: [AgentUsageReport.Daily]
        var id: String { program }
        var displayName: String { AgentUsageReport.Program.displayName(for: program) }
    }

    let included: [IncludedHost]
    let excluded: [ExcludedHost]
    /// Hosts still answering their first read.
    let loading: [HostReading]
    let programs: [Program]

    init(readings: [HostReading]) {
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
                    last30Days: Self.sum((report.programs ?? []).compactMap(\.okTotals?.last30Days))))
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
        programs = Self.programs(in: included)
    }

    var isEmpty: Bool { included.isEmpty }

    var refreshing: Bool {
        included.contains { $0.isConnected && $0.report.refreshing == true && $0.refreshFailure == nil }
    }

    /// The days' time zones, in Host order.
    var timeZones: [String] {
        var zones: [String] = []
        for host in included {
            if let zone = host.report.timeZone, !zones.contains(zone) { zones.append(zone) }
        }
        return zones
    }

    var dayNote: String? {
        let zones = timeZones
        if zones.count > 1 {
            return String(localized: "Days follow each Host’s time zone (\(zones.joined(separator: ", "))).")
        }
        return zones.first.map { String(localized: "Days shown in \($0).") }
    }

    /// Every program's totals for a range.
    func total(_ range: AgentUsageRange) -> AgentUsageReport.Summary {
        Self.sum(programs.map { range.summary(in: $0.totals) })
    }

    /// Every program's day, by date.
    func day(_ date: String) -> AgentUsageReport.Summary {
        Self.sum(programs.compactMap { program in
            program.daily.first { $0.date == date }.map(\.summary)
        })
    }

    /// The dates any program reported, oldest first.
    var dates: [String] {
        Array(Set(programs.flatMap { $0.daily.map(\.date) })).sorted()
    }

    func directories(in period: AgentUsagePeriod) -> [DirectoryUsage] {
        let order = programs.map(\.program)
        var keys: [String] = []
        var rows: [String: (host: IncludedHost, path: String, parts: [String: [AgentUsageReport.Summary]])] = [:]
        for host in included {
            for program in host.programs where program.okTotals != nil {
                for part in program.tokenUsage.directoryParts(in: period) ?? [] {
                    let key = "\(host.id)\u{0}\(part.name)"
                    if rows[key] == nil {
                        keys.append(key)
                        rows[key] = (host, part.name, [:])
                    }
                    rows[key]?.parts[program.program, default: []].append(part.summary)
                }
            }
        }
        return keys.compactMap { key in
            guard let row = rows[key] else { return nil }
            return DirectoryUsage(
                hostID: row.host.id, hostName: row.host.name, path: row.path,
                parts: order.compactMap { program in
                    row.parts[program].map { ProgramPart(program: program, summary: Self.sum($0)) }
                })
        }
    }

    func models(in period: AgentUsagePeriod) -> [ModelUsage] {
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

    func hostsWithoutBreakdowns(in period: AgentUsagePeriod) -> [IncludedHost] {
        included.filter { host in
            host.programs.contains { $0.okTotals != nil && $0.tokenUsage.directoryParts(in: period) == nil }
        }
    }

    func breakdownPeriod(for period: AgentUsagePeriod) -> AgentUsagePeriod {
        let lacking = hostsWithoutBreakdowns(in: period)
        return !lacking.isEmpty && lacking.count == included.count ? .range(.last30Days) : period
    }

    func breakdownNotes(for period: AgentUsagePeriod) -> [String] {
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

    static func breakdownsRequirement(readsOverHostHelper: Bool, pluginVersion: PluginVersion?) -> String {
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
    struct AccountUsage: Equatable, Identifiable {
        let id: String
        let name: String
        /// nil when its Token Usage could not be read; zero when it has
        /// none recorded yet.
        let summary: AgentUsageReport.Summary?
    }

    /// The readable Accounts that make up `program` for a range, in Account
    /// order, when the scope is one Host with more than one. Accounts belong
    /// to their Host, so a scope of several Hosts keeps program totals only;
    /// the program's own figures already add its Accounts up.
    func accounts(of program: String, range: AgentUsageRange) -> [AccountUsage] {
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
    static func exclusion(for state: AgentUsageStore.State) -> AgentUsageExclusion {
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

    static func sum(_ summaries: [AgentUsageReport.Summary]) -> AgentUsageReport.Summary {
        let priced = summaries.compactMap(\.estimatedCostUSD)
        return AgentUsageReport.Summary(
            tokens: .sum(summaries.map(\.tokens)),
            // Unpriced throughout stays unpriced rather than becoming $0.
            estimatedCostUSD: priced.isEmpty && !summaries.isEmpty ? nil : priced.reduce(0, +),
            unpricedTokens: summaries.reduce(0) { $0 + ($1.unpricedTokens ?? 0) })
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
    static let zero = Self(input: 0, cacheRead: 0, cacheWrite: 0, output: 0, reasoning: 0, total: 0)

    static func sum(_ tokens: [Self]) -> Self {
        tokens.reduce(.zero) { sum, next in
            Self(input: sum.input + next.input, cacheRead: sum.cacheRead + next.cacheRead,
                cacheWrite: sum.cacheWrite + next.cacheWrite, output: sum.output + next.output,
                reasoning: sum.reasoning + next.reasoning, total: sum.total + next.total)
        }
    }
}

enum AgentUsagePeriod: Hashable, Sendable {
    case range(AgentUsageRange)
    case day(String)
}

extension AgentUsageReport.Program.TokenUsage {
    var hasDailyBreakdowns: Bool {
        totals?.today.directories != nil && totals?.today.models != nil
    }

    func directoryParts(in period: AgentUsagePeriod) -> [AgentUsageReport.Part]? {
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

    func modelParts(in period: AgentUsagePeriod) -> [AgentUsageReport.Part]? {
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
    var summary: AgentUsageReport.Summary {
        .init(
            tokens: .init(input: 0, cacheRead: 0, cacheWrite: 0, output: 0, reasoning: 0, total: totalTokens),
            estimatedCostUSD: estimatedCostUSD, unpricedTokens: unpricedTokens)
    }
}

extension AgentUsageReport.Program {
    /// The totals of Token Usage that read ok.
    var okTotals: AgentUsageReport.Totals? {
        tokenUsage.state == "ok" ? tokenUsage.totals : nil
    }
}

extension AgentUsageReport.Daily {
    var summary: AgentUsageReport.Summary {
        .init(tokens: tokens, estimatedCostUSD: estimatedCostUSD, unpricedTokens: unpricedTokens)
    }
}
