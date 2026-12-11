import Foundation
import os
import HeelerExtensionCore
import HeelerCore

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

    package struct ProgramPart: Equatable, Identifiable, Sendable {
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

    package struct DirectoryUsage: Equatable, Identifiable, Sendable {
        package let id: String
        package let hostID: Host.ID
        package let hostName: String
        package let path: String
        package let parts: [ProgramPart]
        package let paths: [DirectoryUsage]
        package let summary: AgentUsageReport.Summary

        package init(
            hostID: Host.ID,
            hostName: String,
            path: String,
            parts: [ProgramPart],
            paths: [DirectoryUsage] = []
        ) {
            self.id = "\(hostID)\u{0}\(path)"
            self.hostID = hostID
            self.hostName = hostName
            self.path = path
            self.parts = parts
            self.paths = paths
            var accumulator = SummaryAccumulator()
            for part in parts {
                accumulator.add(part.summary)
            }
            self.summary = accumulator.summary
        }

        fileprivate init(
            id: String,
            hostID: Host.ID,
            hostName: String,
            path: String,
            parts: [ProgramPart],
            paths: [DirectoryUsage],
            summary: AgentUsageReport.Summary
        ) {
            self.id = id
            self.hostID = hostID
            self.hostName = hostName
            self.path = path
            self.parts = parts
            self.paths = paths
            self.summary = summary
        }
    }

    package struct ModelUsage: Equatable, Identifiable, Sendable {
        package let id: String
        package let program: String
        package let model: String
        package let summary: AgentUsageReport.Summary
        package var priced: Bool { (summary.unpricedTokens ?? 0) == 0 }

        package init(
            program: String,
            model: String,
            summary: AgentUsageReport.Summary
        ) {
            self.id = "\(program)\u{0}\(model)"
            self.program = program
            self.model = model
            self.summary = summary
        }
    }

    package struct Program: Equatable, Identifiable {
        package let program: String
        private let customDisplayName: String?
        package let totals: AgentUsageReport.Totals
        package let daily: [AgentUsageReport.Daily]
        private let dailyByDate: [String: AgentUsageReport.Daily]

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.program == rhs.program
                && lhs.customDisplayName == rhs.customDisplayName
                && lhs.totals == rhs.totals
                && lhs.daily == rhs.daily
        }

        package init(
            program: String,
            displayName: String? = nil,
            totals: AgentUsageReport.Totals,
            daily: [AgentUsageReport.Daily]
        ) {
            self.program = program
            self.customDisplayName = displayName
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
        package var displayName: String { customDisplayName ?? AgentUsageReport.Program.displayName(for: program) }
    }

    package let included: [IncludedHost]
    package let excluded: [ExcludedHost]
    package let loading: [HostReading]
    package let programs: [Program]
    package let dates: [String]
    private let hostsWithoutDailyBreakdowns: [IncludedHost]
    private let dailyTotalsByDate: [String: AgentUsageReport.Summary]
    private let todayTotal: AgentUsageReport.Summary
    private let last7DaysTotal: AgentUsageReport.Summary
    private let last30DaysTotal: AgentUsageReport.Summary
    private let cache = Cache()

    private final class Cache: Sendable {
        struct Storage: Sendable {
            var directories: [AgentUsagePeriod: [DirectoryUsage]] = [:]
            var directoryByID: [AgentUsagePeriod: [String: DirectoryUsage]] = [:]
            var models: [AgentUsagePeriod: [ModelUsage]] = [:]
            var dailyIndexes: [[[String: AgentUsageReport.Daily]]]? = nil
            var dailyBreakdownNotes: [String]? = nil
        }

        let lock = OSAllocatedUnfairLock(initialState: Storage())
    }

    private struct SummaryAccumulator {
        var input: Int64 = 0
        var cacheRead: Int64 = 0
        var cacheWrite: Int64 = 0
        var output: Int64 = 0
        var reasoning: Int64 = 0
        var total: Int64 = 0
        var cost: Double = 0
        var hasPriced = false
        var unpricedTokens: Int64 = 0
        var isEmpty = true

        mutating func add(_ part: AgentUsageReport.Part) {
            isEmpty = false
            total += part.totalTokens
            if let estimated = part.estimatedCostUSD {
                cost += estimated
                hasPriced = true
            }
            unpricedTokens += part.unpricedTokens
        }

        mutating func add(_ summary: AgentUsageReport.Summary) {
            isEmpty = false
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

        mutating func add(_ daily: AgentUsageReport.Daily) {
            isEmpty = false
            input += daily.tokens.input
            cacheRead += daily.tokens.cacheRead
            cacheWrite += daily.tokens.cacheWrite
            output += daily.tokens.output
            reasoning += daily.tokens.reasoning
            total += daily.tokens.total
            if let estimated = daily.estimatedCostUSD {
                cost += estimated
                hasPriced = true
            }
            unpricedTokens += daily.unpricedTokens ?? 0
        }

        var summary: AgentUsageReport.Summary {
            guard !isEmpty else {
                return AgentUsageReport.Summary(tokens: .zero, estimatedCostUSD: 0, unpricedTokens: 0)
            }
            return AgentUsageReport.Summary(
                tokens: AgentUsageReport.Tokens(
                    input: input, cacheRead: cacheRead, cacheWrite: cacheWrite,
                    output: output, reasoning: reasoning, total: total),
                estimatedCostUSD: hasPriced ? cost : nil,
                unpricedTokens: unpricedTokens)
        }
    }

    private struct PartAccumulator {
        var total: Int64 = 0
        var cost: Double = 0
        var unpricedTokens: Int64 = 0
        var hasPriced = false
        var hasData = false

        mutating func add(_ part: AgentUsageReport.Part) {
            hasData = true
            total += part.totalTokens
            if let estimated = part.estimatedCostUSD {
                cost += estimated
                hasPriced = true
            }
            unpricedTokens += part.unpricedTokens
        }

        var summary: AgentUsageReport.Summary {
            guard hasData else {
                return AgentUsageReport.Summary(tokens: .zero, estimatedCostUSD: 0, unpricedTokens: 0)
            }
            return AgentUsageReport.Summary(
                tokens: AgentUsageReport.Tokens(
                    input: 0, cacheRead: 0, cacheWrite: 0,
                    output: 0, reasoning: 0, total: total),
                estimatedCostUSD: hasPriced ? cost : nil,
                unpricedTokens: unpricedTokens)
        }
    }

    private struct ProgramAccumulators {
        var slot0 = PartAccumulator()
        var slot1 = PartAccumulator()
        var slot2 = PartAccumulator()
        var slot3 = PartAccumulator()
        var overflow: [PartAccumulator]? = nil

        mutating func add(_ part: AgentUsageReport.Part, slot: Int) {
            switch slot {
            case 0: slot0.add(part)
            case 1: slot1.add(part)
            case 2: slot2.add(part)
            case 3: slot3.add(part)
            default:
                let index = slot - 4
                var extra = overflow ?? []
                overflow = nil
                if index >= extra.count {
                    extra.append(contentsOf: repeatElement(PartAccumulator(), count: index + 1 - extra.count))
                }
                extra[index].add(part)
                overflow = extra
            }
        }

        func build(order: [String]) -> (parts: [ProgramPart], summary: AgentUsageReport.Summary) {
            var parts: [ProgramPart] = []
            parts.reserveCapacity(min(order.count, 4))
            var total: Int64 = 0
            var cost: Double = 0
            var unpriced: Int64 = 0
            var hasPriced = false
            func appendSlot(_ acc: PartAccumulator, _ index: Int) {
                guard acc.hasData, index < order.count else { return }
                parts.append(ProgramPart(program: order[index], summary: acc.summary))
                total += acc.total
                if acc.hasPriced {
                    cost += acc.cost
                    hasPriced = true
                }
                unpriced += acc.unpricedTokens
            }
            appendSlot(slot0, 0)
            appendSlot(slot1, 1)
            appendSlot(slot2, 2)
            appendSlot(slot3, 3)
            if let overflow {
                for index in overflow.indices {
                    appendSlot(overflow[index], index + 4)
                }
            }
            let summary: AgentUsageReport.Summary = parts.isEmpty
                ? AgentUsageReport.Summary(tokens: .zero, estimatedCostUSD: 0, unpricedTokens: 0)
                : AgentUsageReport.Summary(
                    tokens: AgentUsageReport.Tokens(
                        input: 0, cacheRead: 0, cacheWrite: 0,
                        output: 0, reasoning: 0, total: total),
                    estimatedCostUSD: hasPriced ? cost : nil,
                    unpricedTokens: unpriced)
            return (parts, summary)
        }
    }

    private struct HostPathKey: Hashable {
        let hostID: Host.ID
        let path: String
    }

    private struct MemberTally {
        let path: String
        var accumulators = ProgramAccumulators()
    }

    private struct DirectoryTally {
        let hostIndex: Int
        let path: String
        var accumulators = ProgramAccumulators()
        var hasExplicitPaths = false
        var hadImplicitSelf = false
        var members: [MemberTally] = []
        var memberIndexByPath: [String: Int] = [:]

        mutating func add(_ part: AgentUsageReport.Part, slot: Int) {
            if let subpaths = part.paths {
                if !hasExplicitPaths {
                    hasExplicitPaths = true
                    if hadImplicitSelf {
                        memberIndexByPath[path] = 0
                        members.append(MemberTally(path: path, accumulators: accumulators))
                    }
                }
                accumulators.add(part, slot: slot)
                if members.isEmpty && !subpaths.isEmpty {
                    members.reserveCapacity(subpaths.count)
                    memberIndexByPath.reserveCapacity(subpaths.count)
                }
                for member in subpaths {
                    if let idx = memberIndexByPath[member.name] {
                        members[idx].accumulators.add(member, slot: slot)
                    } else {
                        memberIndexByPath[member.name] = members.count
                        var entry = MemberTally(path: member.name)
                        entry.accumulators.add(member, slot: slot)
                        members.append(entry)
                    }
                }
            } else if hasExplicitPaths {
                accumulators.add(part, slot: slot)
                if let idx = memberIndexByPath[part.name] {
                    members[idx].accumulators.add(part, slot: slot)
                } else {
                    memberIndexByPath[part.name] = members.count
                    var entry = MemberTally(path: part.name)
                    entry.accumulators.add(part, slot: slot)
                    members.append(entry)
                }
            } else {
                hadImplicitSelf = true
                accumulators.add(part, slot: slot)
            }
        }
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        if lhs.cache === rhs.cache { return true }
        return lhs.included == rhs.included
            && lhs.excluded == rhs.excluded
            && lhs.loading == rhs.loading
    }

    package init(readings: [HostReading]) {
        var included: [IncludedHost] = []
        var excluded: [ExcludedHost] = []
        var loading: [HostReading] = []
        var hostsWithoutDailyBreakdowns: [IncludedHost] = []
        for reading in readings {
            switch reading.state {
            case .available(let report):
                var last30 = SummaryAccumulator()
                var lacksDailyBreakdowns = false
                for program in report.programs ?? [] {
                    if let okTotals = program.okTotals {
                        last30.add(okTotals.last30Days)
                        if !program.tokenUsage.hasDailyBreakdowns {
                            lacksDailyBreakdowns = true
                        }
                    }
                }
                let host = IncludedHost(
                    id: reading.id, name: reading.name, report: report,
                    refreshFailure: reading.refreshFailure,
                    isRetryingRefresh: reading.isRetryingRefresh,
                    isConnected: reading.isConnected,
                    readsOverHostHelper: reading.readsOverHostHelper,
                    pluginVersion: reading.pluginVersion,
                    last30Days: last30.summary,
                    isLoading: reading.isLoading,
                    isShowingCachedData: reading.isShowingCachedData)
                included.append(host)
                if lacksDailyBreakdowns {
                    hostsWithoutDailyBreakdowns.append(host)
                }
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
        self.hostsWithoutDailyBreakdowns = hostsWithoutDailyBreakdowns
        let programs = Self.programs(in: included)
        self.programs = programs
        var accumulatorsByDate: [String: SummaryAccumulator] = [:]
        var todayAcc = SummaryAccumulator()
        var last7Acc = SummaryAccumulator()
        var last30Acc = SummaryAccumulator()
        for program in programs {
            todayAcc.add(program.totals.today)
            last7Acc.add(program.totals.last7Days)
            last30Acc.add(program.totals.last30Days)
            for entry in program.daily {
                accumulatorsByDate[entry.date, default: SummaryAccumulator()].add(entry)
            }
        }
        dates = accumulatorsByDate.keys.sorted()
        var totalsByDate: [String: AgentUsageReport.Summary] = [:]
        totalsByDate.reserveCapacity(accumulatorsByDate.count)
        for (date, accumulator) in accumulatorsByDate {
            totalsByDate[date] = accumulator.summary
        }
        dailyTotalsByDate = totalsByDate
        todayTotal = todayAcc.summary
        last7DaysTotal = last7Acc.summary
        last30DaysTotal = last30Acc.summary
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

    package var uncountedChatPrograms: [ChatProgram] {
        guard !included.isEmpty else { return [] }
        return ChatProgram.allCases
            .filter { candidate in
                !included.allSatisfy { host in
                    host.programs.contains { $0.program == candidate.rawValue }
                }
            }
            .sorted { $0.chatName.localizedCaseInsensitiveCompare($1.chatName) == .orderedAscending }
    }

    package func displayName(for program: String) -> String {
        if let found = programs.first(where: { $0.program == program }) {
            return found.displayName
        }
        for host in included {
            if let found = host.programs.first(where: { $0.program == program }) {
                return found.displayName
            }
        }
        return AgentUsageReport.Program.displayName(for: program)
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
        if let cached = cache.lock.withLock({ $0.directories[period] }) {
            return cached
        }
        let order = programs.map(\.program)
        var slotByProgram: [String: Int] = [:]
        slotByProgram.reserveCapacity(order.count)
        for (index, name) in order.enumerated() {
            slotByProgram[name] = index
        }
        let dayIndexes: [[[String: AgentUsageReport.Daily]]]? = if case .day = period {
            dailyIndexesByHostAndProgram()
        } else {
            nil
        }
        var hasDuplicateHostIDs = false
        if included.count > 1 {
            var seenHostIDs: Set<Host.ID> = []
            seenHostIDs.reserveCapacity(included.count)
            for host in included {
                if !seenHostIDs.insert(host.id).inserted {
                    hasDuplicateHostIDs = true
                    break
                }
            }
        }
        var built: [DirectoryUsage] = []
        var byID: [String: DirectoryUsage] = [:]
        func finalize(_ tallies: [DirectoryTally], idPrefixes: [String]) {
            built.reserveCapacity(built.count + tallies.count)
            byID.reserveCapacity(byID.count + tallies.count)
            for tally in tallies {
                let host = included[tally.hostIndex]
                let idPrefix = idPrefixes[tally.hostIndex]
                let (parts, summary) = tally.accumulators.build(order: order)
                let childPaths: [DirectoryUsage]
                if !tally.hasExplicitPaths
                    || tally.members.isEmpty
                    || (tally.members.count == 1 && tally.members[0].path == tally.path)
                {
                    childPaths = []
                } else {
                    var children: [DirectoryUsage] = []
                    children.reserveCapacity(tally.members.count)
                    for member in tally.members {
                        let (memberParts, memberSummary) = member.accumulators.build(order: order)
                        children.append(DirectoryUsage(
                            id: idPrefix + member.path,
                            hostID: host.id,
                            hostName: host.name,
                            path: member.path,
                            parts: memberParts,
                            paths: [],
                            summary: memberSummary))
                    }
                    childPaths = children
                }
                let id = idPrefix + tally.path
                let entry = DirectoryUsage(
                    id: id,
                    hostID: host.id,
                    hostName: host.name,
                    path: tally.path,
                    parts: parts,
                    paths: childPaths,
                    summary: summary)
                built.append(entry)
                byID[id] = entry
            }
        }
        let idPrefixes = included.map { "\($0.id)\u{0}" }
        if !hasDuplicateHostIDs {
            var tallies: [DirectoryTally] = []
            var indexByPath: [String: Int] = [:]
            for (hostIndex, host) in included.enumerated() {
                tallies.removeAll(keepingCapacity: true)
                indexByPath.removeAll(keepingCapacity: true)
                for (programIndex, program) in host.programs.enumerated() where program.okTotals != nil {
                    guard let slot = slotByProgram[program.program] else { continue }
                    let parts: [AgentUsageReport.Part]?
                    if case .day(let date) = period, let dayIndexes {
                        parts = program.tokenUsage.hasDailyBreakdowns
                            ? (dayIndexes[hostIndex][programIndex][date]?.directories ?? [])
                            : nil
                    } else {
                        parts = program.tokenUsage.directoryParts(in: period)
                    }
                    guard let parts, !parts.isEmpty else { continue }
                    if tallies.isEmpty {
                        tallies.reserveCapacity(parts.count)
                        indexByPath.reserveCapacity(parts.count)
                    }
                    for part in parts {
                        if let index = indexByPath[part.name] {
                            tallies[index].add(part, slot: slot)
                        } else {
                            indexByPath[part.name] = tallies.count
                            var tally = DirectoryTally(hostIndex: hostIndex, path: part.name)
                            tally.add(part, slot: slot)
                            tallies.append(tally)
                        }
                    }
                }
                if !tallies.isEmpty {
                    finalize(tallies, idPrefixes: idPrefixes)
                }
            }
        } else {
            var tallies: [DirectoryTally] = []
            var indexByKey: [HostPathKey: Int] = [:]
            for (hostIndex, host) in included.enumerated() {
                for (programIndex, program) in host.programs.enumerated() where program.okTotals != nil {
                    guard let slot = slotByProgram[program.program] else { continue }
                    let parts: [AgentUsageReport.Part]?
                    if case .day(let date) = period, let dayIndexes {
                        parts = program.tokenUsage.hasDailyBreakdowns
                            ? (dayIndexes[hostIndex][programIndex][date]?.directories ?? [])
                            : nil
                    } else {
                        parts = program.tokenUsage.directoryParts(in: period)
                    }
                    guard let parts, !parts.isEmpty else { continue }
                    for part in parts {
                        let key = HostPathKey(hostID: host.id, path: part.name)
                        if let index = indexByKey[key] {
                            tallies[index].add(part, slot: slot)
                        } else {
                            indexByKey[key] = tallies.count
                            var tally = DirectoryTally(hostIndex: hostIndex, path: part.name)
                            tally.add(part, slot: slot)
                            tallies.append(tally)
                        }
                    }
                }
            }
            finalize(tallies, idPrefixes: idPrefixes)
        }
        let result = built
        let lookup = byID
        cache.lock.withLock {
            if $0.directories[period] == nil {
                $0.directories[period] = result
                $0.directoryByID[period] = lookup
            }
        }
        return result
    }

    package func directory(id: String, in period: AgentUsagePeriod) -> DirectoryUsage? {
        if let entry = cache.lock.withLock({ $0.directoryByID[period]?[id] }) {
            return entry
        }
        _ = directories(in: period)
        return cache.lock.withLock { $0.directoryByID[period]?[id] }
    }

    private func dailyIndexesByHostAndProgram() -> [[[String: AgentUsageReport.Daily]]] {
        if let cached = cache.lock.withLock({ $0.dailyIndexes }) {
            return cached
        }
        let indexes: [[[String: AgentUsageReport.Daily]]] = included.map { host in
            host.programs.map { program in
                guard program.okTotals != nil, program.tokenUsage.hasDailyBreakdowns,
                    let daily = program.tokenUsage.daily
                else { return [:] }
                var byDate: [String: AgentUsageReport.Daily] = [:]
                byDate.reserveCapacity(daily.count)
                for entry in daily where byDate[entry.date] == nil {
                    byDate[entry.date] = entry
                }
                return byDate
            }
        }
        cache.lock.withLock {
            if $0.dailyIndexes == nil {
                $0.dailyIndexes = indexes
            }
        }
        return indexes
    }

    package func models(in period: AgentUsagePeriod) -> [ModelUsage] {
        if let cached = cache.lock.withLock({ $0.models[period] }) {
            return cached
        }
        let dayIndexes: [[[String: AgentUsageReport.Daily]]]? = if case .day = period {
            dailyIndexesByHostAndProgram()
        } else {
            nil
        }
        var built: [ModelUsage] = []
        for program in programs {
            var names: [String] = []
            var accumulators: [PartAccumulator] = []
            var indexByModel: [String: Int] = [:]
            for (hostIndex, host) in included.enumerated() {
                for (programIndex, usage) in host.programs.enumerated()
                    where usage.program == program.program && usage.okTotals != nil
                {
                    let parts: [AgentUsageReport.Part]?
                    if case .day(let date) = period, let dayIndexes {
                        parts = usage.tokenUsage.hasDailyBreakdowns
                            ? (dayIndexes[hostIndex][programIndex][date]?.models ?? [])
                            : nil
                    } else {
                        parts = usage.tokenUsage.modelParts(in: period)
                    }
                    guard let parts, !parts.isEmpty else { continue }
                    if names.isEmpty {
                        names.reserveCapacity(parts.count)
                        accumulators.reserveCapacity(parts.count)
                        indexByModel.reserveCapacity(parts.count)
                    }
                    for part in parts {
                        if let index = indexByModel[part.name] {
                            accumulators[index].add(part)
                        } else {
                            indexByModel[part.name] = names.count
                            names.append(part.name)
                            var acc = PartAccumulator()
                            acc.add(part)
                            accumulators.append(acc)
                        }
                    }
                }
            }
            built.reserveCapacity(built.count + names.count)
            for index in names.indices {
                built.append(ModelUsage(
                    program: program.program,
                    model: names[index],
                    summary: accumulators[index].summary))
            }
        }
        let result = built
        cache.lock.withLock {
            if $0.models[period] == nil {
                $0.models[period] = result
            }
        }
        return result
    }

    package func hostsWithoutBreakdowns(in period: AgentUsagePeriod) -> [IncludedHost] {
        if case .range(.last30Days) = period { return [] }
        return hostsWithoutDailyBreakdowns
    }

    package func breakdownPeriod(for period: AgentUsagePeriod) -> AgentUsagePeriod {
        if case .range(.last30Days) = period { return period }
        return !hostsWithoutDailyBreakdowns.isEmpty && hostsWithoutDailyBreakdowns.count == included.count
            ? .range(.last30Days)
            : period
    }

    package func breakdownNotes(for period: AgentUsagePeriod) -> [String] {
        let lacking = hostsWithoutBreakdowns(in: period)
        guard !lacking.isEmpty else { return [] }
        if let cached = cache.lock.withLock({ $0.dailyBreakdownNotes }) {
            return cached
        }
        let notes = lacking.map { host in
            let note = Self.breakdownsRequirement(
                readsOverHostHelper: host.readsOverHostHelper, pluginVersion: host.pluginVersion)
            return included.count == 1
                ? note
                : String(
                    localized: "Usage note about one Host", defaultValue: "\(host.name): \(note)",
                    comment: "A note about one of several Hosts: the Host's name, then the note")
        }
        cache.lock.withLock {
            if $0.dailyBreakdownNotes == nil {
                $0.dailyBreakdownNotes = notes
            }
        }
        return notes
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
        var byProgram: [String: [AgentUsageReport.Program.TokenUsage]] = [:]
        var namesByProgram: [String: String] = [:]
        for host in hosts {
            for program in host.programs where program.okTotals != nil {
                if byProgram[program.program] == nil {
                    order.append(program.program)
                    namesByProgram[program.program] = program.displayName
                }
                byProgram[program.program, default: []].append(program.tokenUsage)
            }
        }
        return order.compactMap { name in
            guard let usages = byProgram[name] else { return nil }
            var todayAcc = SummaryAccumulator()
            var last7Acc = SummaryAccumulator()
            var last30Acc = SummaryAccumulator()
            var days: [String: SummaryAccumulator] = [:]
            for usage in usages {
                if let totals = usage.totals {
                    todayAcc.add(totals.today)
                    last7Acc.add(totals.last7Days)
                    last30Acc.add(totals.last30Days)
                }
                for day in usage.daily ?? [] {
                    days[day.date, default: SummaryAccumulator()].add(day)
                }
            }
            return Program(
                program: name,
                displayName: namesByProgram[name],
                totals: AgentUsageReport.Totals(
                    today: todayAcc.summary,
                    last7Days: last7Acc.summary,
                    last30Days: last30Acc.summary),
                daily: days.keys.sorted().map { date in
                    let day = days[date]?.summary
                        ?? AgentUsageReport.Summary(tokens: .zero, estimatedCostUSD: 0, unpricedTokens: 0)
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
        for index in entries.indices.reversed() where entries[index].readings == readings {
            let hit = entries[index]
            if index != entries.count - 1 {
                entries.remove(at: index)
                entries.append(hit)
            }
            return hit.scope
        }
        let built = AgentUsageScope(readings: readings)
        if entries.count >= 16 {
            entries.removeFirst()
        }
        entries.append((readings, built))
        return built
    }
}
