import Foundation

/// What Heeler's widgets show: the Usage the app last read from each Host.
/// Widgets never reach a Host. The app rewrites this file after each
/// reading, keeping a Host's last report while it cannot read a newer one.
struct UsageWidgetSnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version = Self.currentVersion
    /// In catalog order.
    var hosts: [Host]

    struct Host: Codable, Equatable, Sendable, Identifiable {
        let id: UUID
        var name: String
        /// When the Host read this report's figures, which is when the app
        /// read the report unless the Host was still refreshing it; nil
        /// while the app never has.
        var readAt: Date?
        /// Why All Hosts leaves this Host out; nil while it reports.
        var excludedReason: AgentUsageExclusion?
        /// The zone the Host's days are counted in.
        var timeZone: String?
        /// The programs whose Token Usage read ok.
        var programs: [Program]
        /// Every program's Usage Limits, read or not.
        var limits: [Limits]

        var reports: Bool { readAt != nil && excludedReason == nil }
    }

    struct Summary: Codable, Equatable, Sendable {
        /// nil when no token in the summary could be priced.
        var cost: Double?
        var tokens: Int64

        static let zero = Self(cost: 0, tokens: 0)

        /// Unpriced throughout stays unpriced rather than becoming $0.
        static func sum(_ summaries: [Self]) -> Self {
            let priced = summaries.compactMap(\.cost)
            return Self(
                cost: priced.isEmpty && !summaries.isEmpty ? nil : priced.reduce(0, +),
                tokens: summaries.reduce(0) { $0 + $1.tokens })
        }

        func value(_ metric: AgentUsageMetric) -> Double {
            switch metric {
            case .cost: cost ?? 0
            case .tokens: Double(tokens)
            }
        }
    }

    struct Program: Codable, Equatable, Sendable, Identifiable {
        let program: String
        let name: String
        let today: Summary
        let last7Days: Summary
        let last30Days: Summary
        /// Oldest first, in the Host's own days.
        let days: [Day]

        var id: String { program }

        func summary(_ range: AgentUsageRange) -> Summary {
            switch range {
            case .today: today
            case .last7Days: last7Days
            case .last30Days: last30Days
            }
        }
    }

    struct Day: Codable, Equatable, Sendable {
        /// `YYYY-MM-DD` in the Host's time zone.
        let date: String
        let summary: Summary
    }

    struct Limits: Codable, Equatable, Sendable, Identifiable {
        enum Source: String, Codable, Sendable {
            /// The program answered for its account.
            case program
            /// Read from the program's last session on the Host.
            case lastSession
        }

        enum LeftOut: String, Codable, Sendable {
            case limitsOff
            case programMissing

            /// A reason from a newer build still leaves the entry out.
            init(from decoder: any Decoder) throws {
                let reason = try decoder.singleValueContainer().decode(String.self)
                self = Self(rawValue: reason) ?? .limitsOff
            }
        }

        let program: String
        let name: String
        /// The Claude Code Account these limits are for, while the Host has
        /// several: each Account is an entry of its own, in the app's order.
        /// nil for a program's own, and in snapshots from before Accounts.
        let account: String?
        /// That Account's id in the Host's report, which stays unique when
        /// names do not (the plugin accepts an added Account named
        /// "Default" while the Default Account has no name of its own). nil
        /// with `account`, and in snapshots from before it was kept.
        let accountID: String?
        /// Why there are no windows to show; nil when the program reported them.
        let message: String?
        /// The program would not answer again yet: these are its last windows.
        let isLastReading: Bool
        let source: Source?
        let observedAt: Date?
        let windows: [Window]
        /// Why the program is left out of the widget by default.
        var leftOut: LeftOut?

        /// The program, or with an Account its report id; an older
        /// snapshot's Account by its name.
        var id: String {
            guard let key = accountID ?? account else { return program }
            return "\(program).\(key)"
        }

        /// "Claude Code · claude-2", or the program alone.
        var title: String { account.map { "\(name) · \($0)" } ?? name }
    }

    struct Window: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let name: String
        let usedPercent: Double?
        let resetsAt: Date?
        /// The plugin found the window past its reset when it answered.
        let expired: Bool

        /// A reset that passes after the reading also ends the window: its
        /// usage since then is unknown.
        func isExpired(at now: Date) -> Bool {
            expired || resetsAt.map { $0 <= now } == true
        }
    }

    /// The Host a Usage Limits widget shows when none is chosen: the first
    /// with a program to show, then the first with any Usage Limits.
    var defaultLimitsHost: Host? {
        hosts.first { $0.limits.contains { $0.leftOut == nil } }
            ?? hosts.first { !$0.limits.isEmpty }
            ?? hosts.first
    }

    func host(_ id: UUID) -> Host? { hosts.first { $0.id == id } }
}

/// Why a Host's Usage is left out of the totals. The widgets' snapshot keeps
/// the token, not the words, so the app and the widgets each name it in the
/// language they render in.
enum AgentUsageExclusion: Equatable, Sendable {
    case notConnected
    case notReadYet
    /// Usage is off in the app's Settings.
    case usageOff
    case needsPlugin
    case unsupportedPlatform
    case needsHostHelper
    case updateHostHelper
    case waitingForCore
    case waitingForTmux
    case waitingForRex
    case repairHostHelper
    case hostHelperNotOnWindows
    case noAgentActivity
    case updateRequired
    case readFailed
    /// A reason a build from before these tokens wrote, or a token this build
    /// does not know: shown as written.
    case written(String)

    private static let known: [Self] = [
        .notConnected, .notReadYet, .usageOff, .needsPlugin, .unsupportedPlatform, .needsHostHelper,
        .updateHostHelper, .waitingForCore, .waitingForTmux, .waitingForRex, .repairHostHelper, .hostHelperNotOnWindows,
        .noAgentActivity, .updateRequired, .readFailed,
    ]

    /// The words builds before the tokens wrote for the reasons widgets act on.
    private static let legacy: [String: Self] = [
        "Not connected": .notConnected,
        "Not read yet": .notReadYet,
        "Usage is off in Settings.": .usageOff,
    ]

    /// The short line a Host left out shows, in the current language.
    var reason: String {
        switch self {
        case .notConnected: String(localized: "Not connected")
        case .notReadYet: String(localized: "Not read yet")
        case .usageOff: String(localized: "Usage is off in Settings.")
        case .needsPlugin: String(localized: "Needs the Heeler plugin")
        case .unsupportedPlatform: String(localized: "Not supported on Windows")
        case .needsHostHelper: String(localized: "Needs the Host Helper")
        case .updateHostHelper: String(localized: "Update the Host Helper")
        case .waitingForCore: String(localized: "Waiting for the core")
        case .waitingForTmux: String(localized: "Waiting for Tmux")
        case .waitingForRex: String(localized: "Waiting for Rex")
        case .repairHostHelper: String(localized: "Repair the Host Helper")
        case .hostHelperNotOnWindows: String(localized: "Comes with the Host Helper, not available yet")
        case .noAgentActivity: String(localized: "No Agent activity yet")
        case .updateRequired: String(localized: "Update Heeler")
        case .readFailed: String(localized: "Could not read Usage")
        case .written(let text): text
        }
    }

    /// The snapshot's spelling; nil for a reason kept as written.
    var token: String? {
        switch self {
        case .notConnected: "notConnected"
        case .notReadYet: "notReadYet"
        case .usageOff: "usageOff"
        case .needsPlugin: "needsPlugin"
        case .unsupportedPlatform: "unsupportedPlatform"
        case .needsHostHelper: "needsHostHelper"
        case .updateHostHelper: "updateHostHelper"
        case .waitingForCore: "waitingForCore"
        case .waitingForTmux: "waitingForTmux"
        case .waitingForRex: "waitingForRex"
        case .repairHostHelper: "repairHostHelper"
        case .hostHelperNotOnWindows: "hostHelperNotOnWindows"
        case .noAgentActivity: "noAgentActivity"
        case .updateRequired: "updateRequired"
        case .readFailed: "readFailed"
        case .written: nil
        }
    }

    init(token: String) {
        self = Self.known.first { $0.token == token } ?? Self.legacy[token] ?? .written(token)
    }
}

extension AgentUsageExclusion: Codable {
    init(from decoder: any Decoder) throws {
        self.init(token: try decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(token ?? reason)
    }
}

/// One Usage widget's reading of the snapshot: All Hosts, or one Host.
/// Token Usage adds up across the Hosts that report; the others are left out.
struct UsageWidgetScope: Equatable, Sendable {
    struct Program: Equatable, Sendable, Identifiable {
        let program: String
        let name: String
        let today: UsageWidgetSnapshot.Summary
        let last7Days: UsageWidgetSnapshot.Summary
        let last30Days: UsageWidgetSnapshot.Summary
        /// By date, each Host's days in its own time zone.
        let days: [String: UsageWidgetSnapshot.Summary]

        var id: String { program }

        func summary(_ range: AgentUsageRange) -> UsageWidgetSnapshot.Summary {
            switch range {
            case .today: today
            case .last7Days: last7Days
            case .last30Days: last30Days
            }
        }
    }

    /// nil reads All Hosts.
    let hostID: UUID?
    let title: String
    /// The Hosts whose figures the scope adds up.
    let included: [UsageWidgetSnapshot.Host]
    /// The Hosts it leaves out, with their reasons.
    let excluded: [UsageWidgetSnapshot.Host]
    let programs: [Program]

    /// nil when the snapshot no longer has the chosen Host.
    init?(snapshot: UsageWidgetSnapshot, hostID: UUID?) {
        let hosts: [UsageWidgetSnapshot.Host]
        if let hostID {
            guard let host = snapshot.host(hostID) else { return nil }
            hosts = [host]
            title = host.name
        } else {
            hosts = snapshot.hosts
            title = String(localized: "All Hosts")
        }
        self.hostID = hostID
        included = hosts.filter(\.reports)
        excluded = hosts.filter { !$0.reports }
        programs = Self.programs(in: included)
    }

    var isEmpty: Bool { included.isEmpty }

    /// The oldest reading the figures rest on.
    var updatedAt: Date? { included.compactMap(\.readAt).min() }

    func total(_ range: AgentUsageRange) -> UsageWidgetSnapshot.Summary {
        .sum(programs.map { $0.summary(range) })
    }

    /// Every date any program reported, oldest first.
    var dates: [String] {
        Array(Set(programs.flatMap(\.days.keys))).sorted()
    }

    /// The newest days a chart of `range` shows: at least a week.
    func chartDates(_ range: AgentUsageRange) -> [String] {
        Array(dates.suffix(max(range.dayCount, 7)))
    }

    /// "2 of 4 Hosts" for All Hosts; nil for one Host.
    var coverage: String? {
        guard hostID == nil else { return nil }
        let count = included.count + excluded.count
        return count == 1
            ? String(localized: "\(included.count) of \(count) Host")
            : String(localized: "\(included.count) of \(count) Hosts")
    }

    private static func programs(in hosts: [UsageWidgetSnapshot.Host]) -> [Program] {
        var order: [String] = []
        var byProgram: [String: [UsageWidgetSnapshot.Program]] = [:]
        for host in hosts {
            for program in host.programs {
                if byProgram[program.program] == nil { order.append(program.program) }
                byProgram[program.program, default: []].append(program)
            }
        }
        return order.compactMap { name in
            guard let entries = byProgram[name], let first = entries.first else { return nil }
            var days: [String: [UsageWidgetSnapshot.Summary]] = [:]
            for entry in entries {
                for day in entry.days { days[day.date, default: []].append(day.summary) }
            }
            return Program(
                program: name, name: first.name,
                today: .sum(entries.map(\.today)),
                last7Days: .sum(entries.map(\.last7Days)),
                last30Days: .sum(entries.map(\.last30Days)),
                days: days.mapValues { .sum($0) })
        }
    }
}

/// The snapshot's file in the app group the widget extension shares.
struct UsageWidgetSnapshotStore: Sendable {
    static let usageKind = "dev.bybee.heeler.usage"
    static let limitsKind = "dev.bybee.heeler.usage-limits"

    private enum ContainerLocation: Sendable {
        case sharedAppGroup
        case explicit(URL?)
    }

    private var location: ContainerLocation

    var containerURL: URL? {
        get {
            switch location {
            case .sharedAppGroup: SharedAppGroupContainer.sharedURL
            case .explicit(let url): url
            }
        }
        set {
            location = .explicit(newValue)
        }
    }

    init() {
        location = .sharedAppGroup
    }

    init(containerURL: URL?) {
        location = .explicit(containerURL)
    }

    private var fileURL: URL? {
        containerURL?.appendingPathComponent("usage-widgets.json")
    }

    /// nil when the app has not written one, or it no longer parses.
    func read() -> UsageWidgetSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url),
            let snapshot = try? JSONDecoder().decode(UsageWidgetSnapshot.self, from: data),
            snapshot.version == UsageWidgetSnapshot.currentVersion
        else { return nil }
        return snapshot
    }

    /// Best-effort: a failure leaves the previous snapshot in place.
    func write(_ snapshot: UsageWidgetSnapshot) {
        guard var url = fileURL, let data = try? JSONEncoder().encode(snapshot) else { return }
        do {
            // Widgets render on the Lock Screen too, after the first unlock.
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            // The widgets keep the last snapshot until the next reading.
        }
    }
}

/// `heeler://usage` links a widget opens: the Usage tab on All Hosts or one
/// Host, `heeler://usage?host=<id>`, or that Host's Usage Limits,
/// `heeler://usage/limits?host=<id>`.
enum UsageWidgetLink {
    static let host = "usage"

    struct Target: Equatable, Sendable {
        /// nil opens All Hosts.
        let hostID: UUID?
        let showsLimits: Bool
    }

    static func usageURL(hostID: UUID?) -> URL? {
        url(path: "", hostID: hostID)
    }

    static func limitsURL(hostID: UUID) -> URL? {
        url(path: "/limits", hostID: hostID)
    }

    static func target(from url: URL) -> Target? {
        guard url.scheme == AgentActivityLink.scheme, url.host() == host else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let hostID = items.first { $0.name == "host" }?.value.flatMap(UUID.init(uuidString:))
        switch url.path() {
        case "", "/": return Target(hostID: hostID, showsLimits: false)
        case "/limits": return hostID.map { Target(hostID: $0, showsLimits: true) }
        default: return nil
        }
    }

    private static func url(path: String, hostID: UUID?) -> URL? {
        var components = URLComponents()
        components.scheme = AgentActivityLink.scheme
        components.host = host
        components.path = path
        if let hostID { components.queryItems = [URLQueryItem(name: "host", value: hostID.uuidString)] }
        return components.url
    }
}
