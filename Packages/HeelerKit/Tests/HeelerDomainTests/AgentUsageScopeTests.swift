import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("Agent usage scope")
struct AgentUsageScopeTests {
    @Test func tokenUsageAddsUpAcrossHostsByTheDayEachHostReported() throws {
        let studio = try Self.report(timeZone: "Asia/Shanghai", days: [
            ("2026-10-25", 100, 1.0), ("2026-10-26", 200, 2.0),
        ], model: "claude-opus-5-5", directory: "/src/app")
        let build = try Self.report(timeZone: "UTC", days: [
            ("2026-10-24", 10, 0.1), ("2026-10-25", 20, 0.2),
        ], model: "claude-opus-5-5", directory: "/src/app")
        let scope = AgentUsageScope(readings: [
            .init(id: UUID(), name: "Studio Mac", state: .available(studio)),
            .init(id: UUID(), name: "Build Box", state: .available(build)),
        ])

        let claude = try #require(scope.programs.first)
        #expect(scope.programs.map(\.program) == ["claude"])
        #expect(claude.daily.map(\.date) == ["2026-10-24", "2026-10-25", "2026-10-26"])
        #expect(claude.daily.map(\.tokens.total) == [10, 120, 200])
        #expect(claude.totals.last30Days.tokens.total == 330)
        #expect(claude.totals.last30Days.estimatedCostUSD.map { ($0 * 100).rounded() } == 330)
        #expect(scope.total(.last30Days).tokens.total == 330)
        #expect(scope.day("2026-10-25").tokens.total == 120)
        // One model name is one model; one path on two Hosts is two directories.
        #expect(scope.models(in: .range(.last30Days)).map(\.model) == ["claude-opus-5-5"])
        #expect(scope.models(in: .range(.last30Days)).first?.summary.tokens.total == 330)
        #expect(scope.directories(in: .range(.last30Days)).map(\.hostName) == ["Studio Mac", "Build Box"])
        #expect(scope.dayNote == "Days follow each Host’s time zone (Asia/Shanghai, UTC).")
    }

    @Test func usageLimitsStayWithTheirHost() throws {
        let first = try Self.report(timeZone: "UTC", days: [("2026-10-26", 1, 0.01)], limitsPercent: 62)
        let second = try Self.report(timeZone: "UTC", days: [("2026-10-26", 1, 0.01)], limitsPercent: 24)
        let scope = AgentUsageScope(readings: [
            .init(id: UUID(), name: "Studio Mac", state: .available(first)),
            .init(id: UUID(), name: "Build Box", state: .available(second)),
        ])

        #expect(scope.included.map { $0.programs.first?.usageLimits.windows?.first?.usedPercent }
            == [62, 24])
        #expect(scope.dayNote == "Days shown in UTC.")
    }

    @Test func hostsThatCannotReportAreLeftOutWithTheirReason() throws {
        let report = try Self.report(timeZone: "UTC", days: [("2026-10-26", 5, nil)])
        let scope = AgentUsageScope(readings: [
            .init(id: UUID(), name: "Studio Mac", state: .available(report)),
            .init(id: UUID(), name: "Office PC", state: .unsupportedPlatform),
            .init(id: UUID(), name: "Desktop core", state: .hostHelper(.notInstalled)),
            .init(id: UUID(), name: "Windows core", state: .hostHelper(.notOnWindows)),
            .init(id: UUID(), name: "Pi Lab", state: .failed(AgentUsageStore.connectionFailureMessage)),
            .init(id: UUID(), name: "Mini", state: .loading),
            .init(id: UUID(), name: "Lab", state: .loading, isConnected: false),
        ])

        #expect(scope.excluded.map(\.name) == ["Office PC", "Desktop core", "Windows core", "Pi Lab", "Lab"])
        // Icons and widgets act on the token; the line names it.
        #expect(scope.excluded.map(\.exclusion) == [
            .unsupportedPlatform, .needsHostHelper, .hostHelperNotOnWindows, .readFailed, .notConnected,
        ])
        #expect(scope.excluded.map(\.reason) == [
            "Not supported on Windows", "Needs the Host Helper", "Comes with the Host Helper, not available yet",
            "Could not read Usage", "Not connected",
        ])
        #expect(scope.loading.map(\.name) == ["Mini"])
        #expect(scope.total(.last30Days).estimatedCostUSD == nil)
        #expect(scope.total(.last30Days).unpricedTokens == 5)
    }

    @Test func sharedVectorIncludesOmpAndPiWithCapabilitiesAndNoActiveLimitsCards() throws {
        let report = try AgentUsageFixture.antigravityReport()
        let programs = try #require(report.programs)
        #expect(programs.map(\.program) == ["claude", "codex", "agy", "omp", "pi"])

        let omp = try #require(programs.first { $0.program == "omp" })
        #expect(omp.displayName == "Oh My Pi")
        #expect(omp.capabilities == .init(tokenUsage: true, accounts: false, usageLimits: false))
        #expect(!omp.supportsUsageLimits)
        #expect(omp.usageLimits.state == "disabled")
        #expect(omp.tokenUsage.totals?.today.tokens.total == 12_900)

        let pi = try #require(programs.first { $0.program == "pi" })
        #expect(pi.displayName == "Pi")
        #expect(pi.capabilities == .init(tokenUsage: true, accounts: false, usageLimits: false))
        #expect(!pi.supportsUsageLimits)
        #expect(pi.usageLimits.state == "disabled")
        #expect(pi.tokenUsage.totals?.today.tokens.total == 800)

        let activeLimitPrograms = Set(AgentUsageLimitsCard.activeReadings(for: report).map(\.program))
        #expect(!activeLimitPrograms.contains("omp"))
        #expect(!activeLimitPrograms.contains("pi"))

        let scope = AgentUsageScope(readings: [.init(id: UUID(), name: "Studio Mac", state: .available(report))])
        #expect(scope.programs.map(\.program) == ["claude", "codex", "agy", "omp", "pi"])
        #expect(scope.programs.map(\.displayName) == ["Claude Code", "Codex", "Antigravity", "Oh My Pi", "Pi"])
        #expect(scope.uncountedChatPrograms == [.amp, .devin, .droid, .grok, .opencode])
    }

    @Test func mixedVersionHostsDoNotMarkCountedProgramsAsUncounted() throws {
        let newer = try AgentUsageFixture.antigravityReport()
        let older = try Self.report(timeZone: "UTC", days: [("2026-10-26", 10, 0.1)])
        let mixedScope = AgentUsageScope(readings: [
            .init(id: UUID(), name: "Studio Mac", state: .available(newer)),
            .init(id: UUID(), name: "Build Box", state: .available(older)),
        ])

        let omp = try #require(mixedScope.programs.first { $0.program == "omp" })
        let pi = try #require(mixedScope.programs.first { $0.program == "pi" })
        #expect(omp.totals.last30Days.tokens.total > 0)
        #expect(pi.totals.last30Days.tokens.total > 0)
        #expect(mixedScope.uncountedChatPrograms == [.amp, .devin, .droid, .grok, .opencode])

        let olderOnlyScope = AgentUsageScope(readings: [
            .init(id: UUID(), name: "Build Box", state: .available(older)),
        ])
        #expect(olderOnlyScope.uncountedChatPrograms.contains(.omp))
        #expect(olderOnlyScope.uncountedChatPrograms.contains(.pi))
    }

    @Test func selfDescribingFutureProgramUsesReportedDisplayNameWithoutLimitsCard() throws {
        let json = """
        {
          "version": 1,
          "runtime": "recorded",
          "generatedAt": "2026-10-26T09:00:00Z",
          "timeZone": "UTC",
          "refreshing": false,
          "pricingVersion": "2026-12-03",
          "scan": { "state": "complete", "coveredFrom": "2026-10-26", "skippedArchives": 0 },
          "programs": [
            {
              "program": "future_agent",
              "displayName": "Future Agent",
              "capabilities": { "tokenUsage": true, "accounts": false, "usageLimits": false },
              "usageLimits": { "state": "disabled" },
              "tokenUsage": {
                "state": "ok",
                "totals": {
                  "today": { "tokens": { "input": 100, "cacheRead": 0, "cacheWrite": 0, "output": 20, "reasoning": 0, "total": 120 }, "estimatedCostUSD": 0.05, "unpricedTokens": 0 },
                  "last7Days": { "tokens": { "input": 100, "cacheRead": 0, "cacheWrite": 0, "output": 20, "reasoning": 0, "total": 120 }, "estimatedCostUSD": 0.05, "unpricedTokens": 0 },
                  "last30Days": { "tokens": { "input": 100, "cacheRead": 0, "cacheWrite": 0, "output": 20, "reasoning": 0, "total": 120 }, "estimatedCostUSD": 0.05, "unpricedTokens": 0 }
                },
                "daily": [
                  { "date": "2026-10-26", "tokens": { "input": 100, "cacheRead": 0, "cacheWrite": 0, "output": 20, "reasoning": 0, "total": 120 }, "estimatedCostUSD": 0.05, "unpricedTokens": 0 }
                ]
              }
            }
          ]
        }
        """
        let report = try AgentUsageReport.decode(Data(json.utf8))
        let program = try #require(report.programs?.first)
        #expect(program.displayName == "Future Agent")
        #expect(!program.supportsUsageLimits)
        #expect(AgentUsageLimitsCard.activeReadings(for: report).isEmpty)

        let scope = AgentUsageScope(readings: [.init(id: UUID(), name: "Studio Mac", state: .available(report))])
        #expect(scope.programs.first?.displayName == "Future Agent")
        #expect(scope.displayName(for: "future_agent") == "Future Agent")
    }

    @Test func everyChatProgramClassifiesUsageSupportAndCountedOnesAppearInVector() throws {
        let vectorPrograms = Set((try AgentUsageFixture.antigravityReport().programs ?? []).map(\.program))
        for program in ChatProgram.allCases {
            switch program.usageSupport {
            case .counted:
                #expect(vectorPrograms.contains(program.rawValue))
            case .notCounted(let reason):
                #expect(!reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                #expect(!vectorPrograms.contains(program.rawValue))
            }
        }
    }

    private static func report(
        timeZone: String, days: [(String, Int64, Double?)], model: String = "m",
        directory: String = "/d", limitsPercent: Double = 10
    ) throws -> AgentUsageReport {
        func tokens(_ total: Int64) -> [String: Any] {
            ["input": total, "cacheRead": 0, "cacheWrite": 0, "output": 0, "reasoning": 0, "total": total]
        }
        func summary(_ total: Int64, _ cost: Double?) -> [String: Any] {
            ["tokens": tokens(total), "estimatedCostUSD": cost.map { $0 as Any } ?? NSNull(),
             "unpricedTokens": cost == nil ? total : 0]
        }
        let total = days.reduce(Int64(0)) { $0 + $1.1 }
        let costs = days.compactMap(\.2)
        let cost: Double? = costs.isEmpty ? nil : costs.reduce(0, +)
        let object: [String: Any] = [
            "version": 1, "runtime": "recorded", "generatedAt": "2026-10-26T09:00:00Z",
            "timeZone": timeZone, "refreshing": false, "pricingVersion": "2026-10-20",
            "scan": ["state": "complete", "coveredFrom": days.first?.0 ?? "", "skippedArchives": 0],
            "programs": [[
                "program": "claude",
                "usageLimits": [
                    "state": "ok", "source": "service", "observedAt": "2026-10-26T09:00:00Z",
                    "windows": [[
                        "id": "fiveHour", "durationMinutes": 300, "usedPercent": limitsPercent,
                        "resetsAt": "2026-10-26T12:00:00Z", "expired": false,
                    ]],
                ],
                "tokenUsage": [
                    "state": "ok",
                    "totals": [
                        "today": summary(days.last?.1 ?? 0, days.last?.2),
                        "last7Days": summary(total, cost), "last30Days": summary(total, cost),
                    ],
                    "daily": days.map { day in
                        var entry = summary(day.1, day.2)
                        entry["date"] = day.0
                        return entry
                    },
                    "models": [{ () -> [String: Any] in
                        var entry = summary(total, cost)
                        entry["model"] = model
                        entry["priced"] = cost != nil
                        entry["unpricedTokens"] = cost == nil ? total : 0
                        return entry
                    }()],
                    "directories": [{ () -> [String: Any] in
                        var entry = summary(total, cost)
                        entry["path"] = directory
                        entry["unpricedTokens"] = cost == nil ? total : 0
                        return entry
                    }()],
                ],
            ]],
        ]
        return try AgentUsageReport.decode(JSONSerialization.data(withJSONObject: object))
    }
}
