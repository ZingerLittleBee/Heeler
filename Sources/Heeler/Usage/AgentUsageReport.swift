import Foundation
import os

struct AgentUsageReport: Codable, Equatable, Sendable {
    struct Scan: Codable, Equatable, Sendable {
        let state: String
        let coveredFrom: String?
        let coveredThrough: String?
        let skippedArchives: Int
        let unreadableFiles: Int?
    }

    struct Tokens: Codable, Equatable, Sendable {
        let input: Int64
        let cacheRead: Int64
        let cacheWrite: Int64
        let output: Int64
        let reasoning: Int64
        let total: Int64
    }

    struct Summary: Codable, Equatable, Sendable {
        let tokens: Tokens
        let estimatedCostUSD: Double?
        let unpricedTokens: Int64?
        var models: [Part]? = nil
        var directories: [Part]? = nil
    }

    struct Part: Codable, Equatable, Sendable {
        let name: String
        let totalTokens: Int64
        let estimatedCostUSD: Double?
        let unpricedTokens: Int64

        private enum CodingKeys: String, CodingKey {
            case path, model, totalTokens, estimatedCostUSD, unpricedTokens
        }

        init(name: String, totalTokens: Int64, estimatedCostUSD: Double?, unpricedTokens: Int64) {
            self.name = name
            self.totalTokens = totalTokens
            self.estimatedCostUSD = estimatedCostUSD
            self.unpricedTokens = unpricedTokens
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decodeIfPresent(String.self, forKey: .path)
                ?? container.decode(String.self, forKey: .model)
            totalTokens = try container.decode(Int64.self, forKey: .totalTokens)
            estimatedCostUSD = try container.decodeIfPresent(Double.self, forKey: .estimatedCostUSD)
            unpricedTokens = try container.decodeIfPresent(Int64.self, forKey: .unpricedTokens) ?? 0
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(name, forKey: .path)
            try container.encode(totalTokens, forKey: .totalTokens)
            try container.encodeIfPresent(estimatedCostUSD, forKey: .estimatedCostUSD)
            try container.encode(unpricedTokens, forKey: .unpricedTokens)
        }
    }

    struct Totals: Codable, Equatable, Sendable {
        let today: Summary
        let last7Days: Summary
        let last30Days: Summary
    }

    struct Daily: Codable, Equatable, Sendable {
        let date: String
        let tokens: Tokens
        let estimatedCostUSD: Double?
        let unpricedTokens: Int64?
        var models: [Part]? = nil
        var directories: [Part]? = nil
    }

    struct Model: Codable, Equatable, Sendable {
        let model: String
        let priced: Bool
        let tokens: Tokens
        let estimatedCostUSD: Double?
        let unpricedTokens: Int64
    }

    struct Directory: Codable, Equatable, Sendable {
        let path: String
        let tokens: Tokens
        let estimatedCostUSD: Double?
        let unpricedTokens: Int64
    }

    struct Program: Codable, Equatable, Sendable {
        struct TokenUsage: Codable, Equatable, Sendable {
            let state: String
            let reason: String?
            let totals: Totals?
            let daily: [Daily]?
            let models: [Model]?
            let directories: [Directory]?
        }
        struct UsageLimits: Codable, Equatable, Sendable {
            struct Window: Codable, Equatable, Sendable, Identifiable {
                let id: String
                let label: String?
                let durationMinutes: Int?
                let usedPercent: Double?
                let resetsAt: String?
                let expired: Bool
            }

            let state: String
            let reason: String?
            let source: String?
            let observedAt: String?
            let retryAt: String?
            let plan: String?
            let windows: [Window]?

            static let keychainNeedsUserLogin = "keychainNeedsUserLogin"

            var isReadableState: Bool {
                state == "ok" || state == "throttled"
            }

            var isKnownUnavailable: Bool {
                guard state == "unavailable" else { return false }
                switch reason {
                case "programMissing", "programTooOld", "notSignedIn", "noPlanLimits",
                     "singleSignIn", "keychainUnavailable", Self.keychainNeedsUserLogin:
                    return true
                default:
                    return false
                }
            }

            var isReadyForDisplay: Bool {
                state != "disabled" && !(state == "unavailable" && reason == "notReadYet")
            }

            func hasLiveWindows(now: Date) -> Bool {
                guard isReadableState else { return false }
                return (windows ?? []).contains { window in
                    !window.expired && window.usedPercent != nil
                        && AgentUsageISO8601.date(window.resetsAt).map { $0 > now } != false
                }
            }
        }
        let program: String
        let tokenUsage: TokenUsage
        var usageLimits: UsageLimits
        /// Claude Code's Accounts, the Default Account first and the rest in
        /// the Account file's order (plugin 0.8.0 and later). The program's
        /// own `tokenUsage` already adds up the `ok` ones, and its
        /// `usageLimits` are the Default Account's. nil from older plugins
        /// and for other programs.
        var accounts: [Account]?
        /// Directories that look like a Claude Code Account, none counted
        /// until the user adds it. nil where `accounts` is.
        let accountSuggestions: [AccountSuggestion]?

        var displayName: String { Self.displayName(for: program) }

        /// A program a newer plugin adds keeps its own id rather than
        /// borrowing a known program's name.
        static func displayName(for program: String) -> String {
            switch program {
            case "claude": String(localized: "Claude Code")
            case "codex": String(localized: "Codex")
            case "agy": String(localized: "Antigravity")
            default: program
            }
        }
    }

    struct Account: Codable, Equatable, Sendable, Identifiable {
        enum State: Equatable, Sendable {
            case ok
            case missing
            case duplicate
            case overLimit
            case other(String)

            init(_ value: String) {
                switch value {
                case "ok": self = .ok
                case "missing": self = .missing
                case "duplicate": self = .duplicate
                case "overLimit": self = .overLimit
                default: self = .other(value)
                }
            }

            var rawValue: String {
                switch self {
                case .ok: "ok"
                case .missing: "missing"
                case .duplicate: "duplicate"
                case .overLimit: "overLimit"
                case .other(let value): value
                }
            }
        }

        let id: String
        let isDefault: Bool
        let name: String?
        let directory: String
        let state: State
        let tokenUsage: Program.TokenUsage?
        var usageLimits: Program.UsageLimits?

        static let defaultDisplayName = "Default"

        var displayName: String { name ?? Self.defaultDisplayName }

        var isReadable: Bool { state == .ok }

        init(
            id: String, isDefault: Bool, name: String?, directory: String, state: State,
            tokenUsage: Program.TokenUsage?, usageLimits: Program.UsageLimits?
        ) {
            self.id = id
            self.isDefault = isDefault
            self.name = name
            self.directory = directory
            self.state = state
            self.tokenUsage = tokenUsage
            self.usageLimits = usageLimits
        }

        private enum CodingKeys: String, CodingKey {
            case id, isDefault, name, directory, state, tokenUsage, usageLimits
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            isDefault = try container.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
            name = try container.decodeIfPresent(String.self, forKey: .name)
            directory = try container.decode(String.self, forKey: .directory)
            state = State(try container.decode(String.self, forKey: .state))
            tokenUsage = try container.decodeIfPresent(Program.TokenUsage.self, forKey: .tokenUsage)
            usageLimits = try container.decodeIfPresent(Program.UsageLimits.self, forKey: .usageLimits)
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(isDefault, forKey: .isDefault)
            try container.encodeIfPresent(name, forKey: .name)
            try container.encode(directory, forKey: .directory)
            try container.encode(state.rawValue, forKey: .state)
            try container.encodeIfPresent(tokenUsage, forKey: .tokenUsage)
            try container.encodeIfPresent(usageLimits, forKey: .usageLimits)
        }
    }

    struct AccountSuggestion: Codable, Equatable, Sendable, Identifiable {
        enum Source: Equatable, Sendable {
            case agent
            case home
            case other(String)

            init(_ value: String) {
                switch value {
                case "agent": self = .agent
                case "home": self = .home
                default: self = .other(value)
                }
            }

            var rawValue: String {
                switch self {
                case .agent: "agent"
                case .home: "home"
                case .other(let value): value
                }
            }
        }

        let directory: String
        let name: String
        let source: Source

        var id: String { directory }

        private enum CodingKeys: String, CodingKey {
            case directory, name, source
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            directory = try container.decode(String.self, forKey: .directory)
            name = try container.decode(String.self, forKey: .name)
            source = Source(try container.decodeIfPresent(String.self, forKey: .source) ?? "")
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(directory, forKey: .directory)
            try container.encode(name, forKey: .name)
            try container.encode(source.rawValue, forKey: .source)
        }

        init(directory: String, name: String, source: Source) {
            self.directory = directory
            self.name = name
            self.source = source
        }
    }

    let version: Int
    let runtime: String
    let generatedAt: String?
    let timeZone: String?
    let refreshing: Bool?
    let limitsRefreshing: Bool?
    let refreshingProviders: [String]?
    let pricingVersion: String?
    let scan: Scan?
    var programs: [Program]?

    private enum CodingKeys: String, CodingKey {
        case version, runtime, generatedAt, timeZone, refreshing, limitsRefreshing, refreshingProviders, pricingVersion, scan, programs
    }

    init(
        version: Int, runtime: String, generatedAt: String?, timeZone: String?,
        refreshing: Bool?, pricingVersion: String?, scan: Scan?, programs: [Program]?,
        limitsRefreshing: Bool? = nil, refreshingProviders: [String]? = nil
    ) {
        self.version = version
        self.runtime = runtime
        self.generatedAt = generatedAt
        self.timeZone = timeZone
        self.refreshing = refreshing
        self.limitsRefreshing = limitsRefreshing
        self.refreshingProviders = refreshingProviders
        self.pricingVersion = pricingVersion
        self.scan = scan
        self.programs = programs
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard version == 1 else {
            throw AgentUsageError.unsupportedVersion
        }
        self.version = version
        runtime = try container.decode(String.self, forKey: .runtime)
        generatedAt = try container.decodeIfPresent(String.self, forKey: .generatedAt)
        timeZone = try container.decodeIfPresent(String.self, forKey: .timeZone)
        refreshing = try container.decodeIfPresent(Bool.self, forKey: .refreshing)
        limitsRefreshing = try container.decodeIfPresent(Bool.self, forKey: .limitsRefreshing)
        refreshingProviders = try container.decodeIfPresent([String].self, forKey: .refreshingProviders)
        pricingVersion = try container.decodeIfPresent(String.self, forKey: .pricingVersion)
        scan = try container.decodeIfPresent(Scan.self, forKey: .scan)
        programs = try container.decodeIfPresent([Program].self, forKey: .programs)
    }

    var claudeProgram: Program? { programs?.first { $0.program == "claude" } }

    var codexProgram: Program? { programs?.first { $0.program == "codex" } }

    var agyProgram: Program? { programs?.first { $0.program == "agy" } }

    var hasRecordedUsage: Bool {
        (programs ?? []).contains { $0.tokenUsage.state == "ok" }
    }

    var isAwaitingInitialScan: Bool {
        refreshing == true && scan?.state == "partial" && scan?.coveredThrough == nil && !hasRecordedUsage
    }

    var isLimitsOnlyPlaceholder: Bool {
        scan?.state == "partial" && scan?.coveredThrough == nil && !hasRecordedUsage && pricingVersion == nil
    }

    var isLimitsRefreshing: Bool {
        limitsRefreshing ?? (refreshing == true)
    }

    func isProgramLimitsRefreshing(_ program: String) -> Bool {
        if limitsRefreshing == false { return false }
        if let providers = refreshingProviders {
            return providers.contains(program)
        }
        return limitsRefreshing ?? (refreshing == true)
    }

    var hasReadyLimits: Bool {
        (programs ?? []).contains { program in
            program.usageLimits.isReadyForDisplay
                || (program.accounts ?? []).contains { $0.isReadable && ($0.usageLimits?.isReadyForDisplay ?? false) }
        }
    }

    func hasSameVisibleContent(as other: Self) -> Bool {
        programs == other.programs
            && scan?.state == other.scan?.state
            && refreshing == other.refreshing
            && limitsRefreshing == other.limitsRefreshing
            && refreshingProviders == other.refreshingProviders
    }

    func withoutRefreshing() -> Self {
        guard refreshing == true || limitsRefreshing == true || !(refreshingProviders ?? []).isEmpty else { return self }
        return Self(
            version: version, runtime: runtime, generatedAt: generatedAt, timeZone: timeZone,
            refreshing: false, pricingVersion: pricingVersion, scan: scan, programs: programs,
            limitsRefreshing: false, refreshingProviders: nil)
    }

    static func fromLimitsSnapshot(_ snapshot: AgentUsageLimitsSnapshot, timeZone: String) -> Self {
        let emptyTokenUsage = Program.TokenUsage(
            state: "noData", reason: nil, totals: nil, daily: nil, models: nil, directories: nil)
        let programs = (snapshot.programs ?? []).map { entry in
            Program(
                program: entry.program,
                tokenUsage: emptyTokenUsage,
                usageLimits: entry.usageLimits,
                accounts: entry.accounts,
                accountSuggestions: nil)
        }
        return Self(
            version: 1,
            runtime: snapshot.runtime,
            generatedAt: snapshot.generatedAt,
            timeZone: timeZone,
            refreshing: true,
            pricingVersion: nil,
            scan: Scan(state: "partial", coveredFrom: nil, coveredThrough: nil, skippedArchives: 0, unreadableFiles: nil),
            programs: programs,
            limitsRefreshing: snapshot.limitsRefreshing ?? false,
            refreshingProviders: snapshot.refreshingProviders)
    }

    func merging(limitsSnapshot snapshot: AgentUsageLimitsSnapshot, timeZone fallbackTimeZone: String) -> Self {
        guard let snapshotPrograms = snapshot.programs else { return self }
        let emptyTokenUsage = Program.TokenUsage(
            state: "noData", reason: nil, totals: nil, daily: nil, models: nil, directories: nil)
        var mergedPrograms = programs ?? []
        for entry in snapshotPrograms {
            if let existingIndex = mergedPrograms.firstIndex(where: { $0.program == entry.program }) {
                var existing = mergedPrograms[existingIndex]
                existing.usageLimits = entry.usageLimits
                if let snapshotAccounts = entry.accounts {
                    if let existingAccounts = existing.accounts {
                        let existingByID = Dictionary(existingAccounts.map { ($0.id, $0) }) { first, _ in first }
                        existing.accounts = snapshotAccounts.map { snapshotAccount in
                            if let prior = existingByID[snapshotAccount.id] {
                                return Account(
                                    id: snapshotAccount.id,
                                    isDefault: snapshotAccount.isDefault,
                                    name: snapshotAccount.name ?? prior.name,
                                    directory: snapshotAccount.directory,
                                    state: snapshotAccount.state,
                                    tokenUsage: snapshotAccount.tokenUsage ?? prior.tokenUsage,
                                    usageLimits: snapshotAccount.usageLimits)
                            }
                            return snapshotAccount
                        }
                    } else {
                        existing.accounts = snapshotAccounts
                    }
                }
                mergedPrograms[existingIndex] = existing
            } else {
                mergedPrograms.append(Program(
                    program: entry.program,
                    tokenUsage: emptyTokenUsage,
                    usageLimits: entry.usageLimits,
                    accounts: entry.accounts,
                    accountSuggestions: nil))
            }
        }
        let nextLimitsRefreshing = snapshot.limitsRefreshing ?? false
        let nextRefreshing: Bool? = if refreshing == true || nextLimitsRefreshing { true } else { refreshing }
        return Self(
            version: version,
            runtime: runtime,
            generatedAt: isLimitsOnlyPlaceholder ? (snapshot.generatedAt ?? generatedAt) : generatedAt,
            timeZone: timeZone ?? fallbackTimeZone,
            refreshing: nextRefreshing,
            pricingVersion: pricingVersion,
            scan: scan,
            programs: mergedPrograms,
            limitsRefreshing: nextLimitsRefreshing,
            refreshingProviders: snapshot.refreshingProviders)
    }

    func figuresDate(readAt: Date) -> Date {
        guard refreshing == true else { return readAt }
        var earliest: Date? = AgentUsageISO8601.date(scan?.coveredThrough)
        for program in programs ?? [] {
            if program.usageLimits.state == "ok" && program.usageLimits.source == "service",
                let date = AgentUsageISO8601.date(program.usageLimits.observedAt)
            {
                earliest = earliest.map { min($0, date) } ?? date
            }
            for account in program.accounts ?? [] {
                guard let reading = account.usageLimits,
                    reading.state == "ok" && reading.source == "service",
                    let date = AgentUsageISO8601.date(reading.observedAt)
                else { continue }
                earliest = earliest.map { min($0, date) } ?? date
            }
        }
        return earliest.map { min($0, readAt) } ?? readAt
    }

    /// A device that opted out must never show a reading cached by another query.
    func hidingClaudeLimits() -> Self {
        replacingLimits(forProgram: "claude", state: "disabled", reason: nil)
    }

    /// Right after the toggle turns on, this report's query did not ask for
    /// Claude Code limits; they read as not read yet, not as off.
    func readingClaudeLimits() -> Self {
        replacingLimits(forProgram: "claude", state: "unavailable", reason: "notReadYet")
    }

    /// The query that would have read Claude Code limits after the toggle
    /// turned on failed; they read as failed, not as still being read.
    func failedClaudeLimits() -> Self {
        replacingLimits(forProgram: "claude", state: "error", reason: "requestFailed")
    }

    /// A device that turned off Codex limits hides any cached reading.
    func hidingCodexLimits() -> Self {
        replacingLimits(forProgram: "codex", state: "disabled", reason: nil)
    }

    /// Right after Codex limits turn back on, this report's query did not ask
    /// for them; they read as not read yet, not as off.
    func readingCodexLimits() -> Self {
        replacingLimits(forProgram: "codex", state: "unavailable", reason: "notReadYet")
    }

    /// The re-query after turning Codex limits back on failed.
    func failedCodexLimits() -> Self {
        replacingLimits(forProgram: "codex", state: "error", reason: "requestFailed")
    }

    /// A device that turned off Antigravity limits hides any cached reading.
    func hidingAgyLimits() -> Self {
        replacingLimits(forProgram: "agy", state: "disabled", reason: nil)
    }

    /// Right after Antigravity limits turn back on, the Default Account reads
    /// as not read yet while added Accounts keep `singleSignIn`.
    func readingAgyLimits() -> Self {
        replacingLimits(
            forProgram: "agy", state: "unavailable", reason: "notReadYet",
            addedAccountState: "unavailable", addedAccountReason: "singleSignIn")
    }

    /// The re-query after turning Antigravity limits back on failed.
    func failedAgyLimits() -> Self {
        replacingLimits(
            forProgram: "agy", state: "error", reason: "requestFailed",
            addedAccountState: "unavailable", addedAccountReason: "singleSignIn")
    }

    func preservingLiveLimits(
        from previous: AgentUsageReport,
        previousIncluded: AgentUsageLimitsChoice,
        currentIncluded: AgentUsageLimitsChoice,
        now: Date
    ) -> Self {
        preservingLimits(from: previous, previousIncluded: previousIncluded, currentIncluded: currentIncluded) {
            current, prev in
            !current.hasLiveWindows(now: now) && prev.hasLiveWindows(now: now)
        }
    }

    func preservingReadableLimits(
        from previous: AgentUsageReport,
        previousIncluded: AgentUsageLimitsChoice,
        currentIncluded: AgentUsageLimitsChoice
    ) -> Self {
        preservingLimits(from: previous, previousIncluded: previousIncluded, currentIncluded: currentIncluded) {
            current, prev in
            !current.isReadableState && prev.isReadableState
        }
    }

    private func preservingLimits(
        from previous: AgentUsageReport,
        previousIncluded: AgentUsageLimitsChoice,
        currentIncluded: AgentUsageLimitsChoice,
        shouldKeep: (Program.UsageLimits, Program.UsageLimits) -> Bool
    ) -> Self {
        guard let previousPrograms = previous.programs, var updatedPrograms = programs else { return self }
        var changed = false
        for index in updatedPrograms.indices {
            var program = updatedPrograms[index]
            guard Self.includesLimits(for: program.program, in: previousIncluded),
                Self.includesLimits(for: program.program, in: currentIncluded),
                let previousProgram = previousPrograms.first(where: { $0.program == program.program })
            else { continue }
            var programChanged = false
            if shouldKeep(program.usageLimits, previousProgram.usageLimits) {
                program.usageLimits = previousProgram.usageLimits
                programChanged = true
            }
            if var accounts = program.accounts, let previousAccounts = previousProgram.accounts {
                var accountsChanged = false
                let fallbackUnread = Program.UsageLimits(
                    state: "unavailable", reason: "notReadYet", source: nil,
                    observedAt: nil, retryAt: nil, plan: nil, windows: nil)
                for accountIndex in accounts.indices where accounts[accountIndex].isReadable {
                    let account = accounts[accountIndex]
                    guard let previousAccount = previousAccounts.first(where: { $0.id == account.id }),
                        let prevLimits = previousAccount.usageLimits
                    else { continue }
                    let currentLimits = account.usageLimits ?? fallbackUnread
                    if shouldKeep(currentLimits, prevLimits) {
                        accounts[accountIndex].usageLimits = prevLimits
                        accountsChanged = true
                    }
                }
                if accountsChanged {
                    program.accounts = accounts
                    programChanged = true
                }
            }
            if programChanged {
                updatedPrograms[index] = program
                changed = true
            }
        }
        guard changed else { return self }
        var copy = self
        copy.programs = updatedPrograms
        return copy
    }

    private static func includesLimits(for program: String, in choice: AgentUsageLimitsChoice) -> Bool {
        switch program {
        case "claude": choice.claude
        case "codex": choice.codex
        case "agy": choice.agy
        default: true
        }
    }

    /// The Helper's reading of a Mac's login keychain says the same as the
    /// plugin's, but a core Host has no herdr to start from a terminal, and only
    /// the user's own login reaches that keychain (ADR 0033).
    func readThroughHostHelper() -> Self {
        func named(_ limits: Program.UsageLimits) -> Program.UsageLimits {
            guard limits.reason == "keychainUnavailable" else { return limits }
            return Program.UsageLimits(
                state: limits.state, reason: Program.UsageLimits.keychainNeedsUserLogin, source: limits.source,
                observedAt: limits.observedAt, retryAt: limits.retryAt, plan: limits.plan, windows: limits.windows)
        }
        var report = self
        report.programs = programs?.map { program in
            var replaced = program
            replaced.usageLimits = named(program.usageLimits)
            replaced.accounts = program.accounts?.map { account in
                var replaced = account
                replaced.usageLimits = account.usageLimits.map(named)
                return replaced
            }
            return replaced
        }
        return report
    }

    /// Every Account's limits follow the program's: the toggle covers them
    /// all. An Account without limits (not `ok`) keeps none.
    private func replacingLimits(
        forProgram target: String, state: String, reason: String?,
        addedAccountState: String? = nil, addedAccountReason: String? = nil
    ) -> Self {
        let limits = Program.UsageLimits(state: state, reason: reason, source: nil,
            observedAt: nil, retryAt: nil, plan: nil, windows: nil)
        let addedLimits = addedAccountState.map {
            Program.UsageLimits(state: $0, reason: addedAccountReason, source: nil,
                observedAt: nil, retryAt: nil, plan: nil, windows: nil)
        } ?? limits
        var report = self
        report.programs = programs?.map { program in
            guard program.program == target else { return program }
            var replaced = program
            replaced.usageLimits = limits
            replaced.accounts = program.accounts?.map { account in
                guard account.isReadable || account.usageLimits != nil else { return account }
                var replaced = account
                replaced.usageLimits = account.isDefault ? limits : addedLimits
                return replaced
            }
            return replaced
        }
        return report
    }

    static func decode(_ data: Data) throws -> Self {
        let report = try JSONDecoder().decode(Self.self, from: data)
        guard report.runtime == "missing" || (
            report.runtime == "recorded" && report.generatedAt != nil
                && report.timeZone != nil && report.refreshing != nil
                && report.scan != nil && report.programs != nil)
        else { throw AgentUsageError.invalidReport }
        return report
    }
}

enum AgentUsageISO8601 {
    private final class Formatters: @unchecked Sendable {
        let fractional: ISO8601DateFormatter
        let standard: ISO8601DateFormatter

        init() {
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            self.fractional = fractional
            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            self.standard = standard
        }
    }

    private static let fallback = OSAllocatedUnfairLock(initialState: Formatters())

    static func date(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        if let fast = parseFastUTC(value) { return fast }
        return fallback.withLock { formatters in
            formatters.fractional.date(from: value) ?? formatters.standard.date(from: value)
        }
    }

    private static func parseFastUTC(_ value: String) -> Date? {
        let bytes = Array(value.utf8)
        let count = bytes.count
        guard count >= 20, bytes[count - 1] == 90,
            bytes[4] == 45, bytes[7] == 45, bytes[10] == 84,
            bytes[13] == 58, bytes[16] == 58
        else { return nil }
        guard let year = digits(bytes, 0, 4),
            let month = digits(bytes, 5, 2),
            let day = digits(bytes, 8, 2),
            let hour = digits(bytes, 11, 2),
            let minute = digits(bytes, 14, 2),
            let second = digits(bytes, 17, 2),
            hour < 24, minute < 60, second < 60,
            let days = AgentUsageCalendarDay.daysSince1970(year: year, month: month, day: day)
        else { return nil }
        var fractionalSeconds: Double = 0
        if count > 20 {
            guard bytes[19] == 46 else { return nil }
            let fracCount = count - 21
            guard fracCount >= 1 && fracCount <= 9 else { return nil }
            var scale: Double = 0.1
            for index in 20..<(count - 1) {
                let byte = bytes[index]
                guard byte >= 48 && byte <= 57 else { return nil }
                fractionalSeconds += Double(byte - 48) * scale
                scale *= 0.1
            }
        }
        let seconds = Double(days) * 86_400 + Double(hour * 3_600 + minute * 60 + second) + fractionalSeconds
        return Date(timeIntervalSince1970: seconds)
    }

    private static func digits(_ bytes: [UInt8], _ start: Int, _ length: Int) -> Int? {
        var result = 0
        for index in start..<(start + length) {
            let byte = bytes[index]
            guard byte >= 48 && byte <= 57 else { return nil }
            result = result * 10 + Int(byte - 48)
        }
        return result
    }
}

enum AgentUsageCalendarDay {
    private struct TextCacheKey: Hashable, Sendable {
        let day: String
        let localeIdentifier: String
        let calendarIdentifier: Calendar.Identifier
        let includesYear: Bool
        let includesWeekday: Bool
    }

    private static let textCache = OSAllocatedUnfairLock<[TextCacheKey: String]>(initialState: [:])
    private static let maxTextCacheCount = 512

    static func date(_ day: String) -> Date? {
        let bytes = Array(day.utf8)
        guard bytes.count >= 5 else { return nil }
        guard let firstDash = bytes.firstIndex(of: 45),
            firstDash > 0,
            let secondDash = bytes[(firstDash + 1)...].firstIndex(of: 45),
            secondDash > firstDash + 1,
            secondDash + 1 < bytes.count,
            bytes[(secondDash + 1)...].firstIndex(of: 45) == nil
        else { return nil }
        guard let year = parseInt(bytes[..<firstDash]),
            let month = parseInt(bytes[(firstDash + 1)..<secondDash]),
            let dayOfMonth = parseInt(bytes[(secondDash + 1)...]),
            let days = daysSince1970(year: year, month: month, day: dayOfMonth)
        else { return nil }
        return Date(timeIntervalSince1970: Double(days) * 86_400)
    }

    static func daysSince1970(year: Int, month: Int, day: Int) -> Int? {
        guard year >= 1, month >= 1 && month <= 12, day >= 1 else { return nil }
        let maxDay: Int
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: maxDay = 31
        case 4, 6, 9, 11: maxDay = 30
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            maxDay = leap ? 29 : 28
        default: return nil
        }
        guard day <= maxDay else { return nil }
        let adjustedYear = month <= 2 ? year - 1 : year
        let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
        let yoe = adjustedYear - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    private static func parseInt(_ slice: ArraySlice<UInt8>) -> Int? {
        guard !slice.isEmpty, slice.count <= 9 else { return nil }
        var value = 0
        for byte in slice {
            guard byte >= 48 && byte <= 57 else { return nil }
            value = value * 10 + Int(byte - 48)
        }
        return value
    }

    static func text(
        _ day: String, locale: Locale, calendar: Calendar, includesYear: Bool, includesWeekday: Bool = false
    ) -> String {
        let key = TextCacheKey(
            day: day, localeIdentifier: locale.identifier, calendarIdentifier: calendar.identifier,
            includesYear: includesYear, includesWeekday: includesWeekday)
        if let cached = textCache.withLock({ $0[key] }) {
            return cached
        }
        guard let date = date(day) else { return day }
        var calendar = calendar
        calendar.timeZone = .gmt
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: .gmt).month(.abbreviated).day()
        if includesYear { style = style.year() }
        if includesWeekday { style = style.weekday(.abbreviated) }
        let formatted = date.formatted(style)
        textCache.withLock { cache in
            if cache.count >= maxTextCacheCount { cache.removeAll(keepingCapacity: true) }
            cache[key] = formatted
        }
        return formatted
    }
}

enum AgentUsageError: Error, Equatable {
    case unsupportedVersion
    case invalidReport
}

struct AgentUsageLimitsSnapshot: Codable, Equatable, Sendable {
    struct Prefs: Codable, Equatable, Sendable {
        let claude: Bool
        let codex: Bool
        let agy: Bool
    }

    struct Program: Codable, Equatable, Sendable {
        let program: String
        var usageLimits: AgentUsageReport.Program.UsageLimits
        var accounts: [AgentUsageReport.Account]?
    }

    let version: Int
    let runtime: String
    let generatedAt: String?
    let limitsRefreshing: Bool?
    let refreshingProviders: [String]?
    let prefs: Prefs?
    var programs: [Program]?

    static func decode(_ data: Data) throws -> Self {
        let snapshot = try JSONDecoder().decode(Self.self, from: data)
        guard snapshot.version == 1 else {
            throw AgentUsageError.unsupportedVersion
        }
        guard snapshot.runtime == "missing" || (snapshot.runtime == "recorded" && snapshot.programs != nil) else {
            throw AgentUsageError.invalidReport
        }
        return snapshot
    }

    func readThroughHostHelper() -> Self {
        func named(_ limits: AgentUsageReport.Program.UsageLimits) -> AgentUsageReport.Program.UsageLimits {
            guard limits.reason == "keychainUnavailable" else { return limits }
            return AgentUsageReport.Program.UsageLimits(
                state: limits.state, reason: AgentUsageReport.Program.UsageLimits.keychainNeedsUserLogin,
                source: limits.source, observedAt: limits.observedAt, retryAt: limits.retryAt,
                plan: limits.plan, windows: limits.windows)
        }
        var copy = self
        copy.programs = programs?.map { program in
            var replaced = program
            replaced.usageLimits = named(program.usageLimits)
            replaced.accounts = program.accounts?.map { account in
                var replaced = account
                replaced.usageLimits = account.usageLimits.map(named)
                return replaced
            }
            return replaced
        }
        return copy
    }

    func coversEnabledProviders(_ choice: AgentUsageLimitsChoice, allowPending: Bool = false) -> Bool {
        guard runtime == "recorded", let programs else { return false }
        let checks: [(enabled: Bool, id: String, pref: Bool?)] = [
            (choice.claude, "claude", prefs?.claude),
            (choice.codex, "codex", prefs?.codex),
            (choice.agy, "agy", prefs?.agy),
        ]
        for check in checks where check.enabled {
            if let pref = check.pref, !pref { return false }
            guard let program = programs.first(where: { $0.program == check.id }) else { return false }
            if program.usageLimits.state == "disabled" { return false }
            if !allowPending,
                program.usageLimits.state == "unavailable" && program.usageLimits.reason == "notReadYet"
            {
                return false
            }
        }
        return true
    }

    func isFresh(now: Date = .now, maxAge: TimeInterval = 55) -> Bool {
        guard runtime == "recorded", limitsRefreshing != true,
            let generated = AgentUsageISO8601.date(generatedAt)
        else { return false }
        let age = now.timeIntervalSince(generated)
        return age > -300 && age < maxAge
    }
}
