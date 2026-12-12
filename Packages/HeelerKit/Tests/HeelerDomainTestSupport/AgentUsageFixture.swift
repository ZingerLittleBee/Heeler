import Foundation
import HeelerCore
import HeelerDomain
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
import Testing

package enum AgentUsageFixture {
    package static func data() throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: vectorData()) as? [String: Any])
        var programs = try #require(object["programs"] as? [[String: Any]])
        programs.removeAll { !["claude", "codex"].contains($0["program"] as? String ?? "") }
        for index in programs.indices where programs[index]["program"] as? String == "codex" {
            programs[index].removeValue(forKey: "accounts")
            programs[index].removeValue(forKey: "accountSuggestions")
        }
        object["programs"] = programs
        return try JSONSerialization.data(withJSONObject: object)
    }

    package static func vectorData() throws -> Data {
        let url = try #require(HeelerCoreTestResources.testVectorURL(named: "usage-v1"))
        return try Data(contentsOf: url)
    }

    package static func codexAccountsReport() throws -> AgentUsageReport {
        var object = try #require(JSONSerialization.jsonObject(with: vectorData()) as? [String: Any])
        var programs = try #require(object["programs"] as? [[String: Any]])
        programs.removeAll { !["claude", "codex"].contains($0["program"] as? String ?? "") }
        object["programs"] = programs
        return try AgentUsageReport.decode(JSONSerialization.data(withJSONObject: object))
    }

    package static func antigravityReport() throws -> AgentUsageReport {
        try AgentUsageReport.decode(vectorData())
    }

    package static func noDataReport() throws -> AgentUsageReport {
        var object = try #require(JSONSerialization.jsonObject(with: data()) as? [String: Any])
        var programs = try #require(object["programs"] as? [[String: Any]])
        for index in programs.indices { programs[index]["tokenUsage"] = ["state": "noData"] }
        object["programs"] = programs
        object["refreshing"] = false
        return try AgentUsageReport.decode(JSONSerialization.data(withJSONObject: object))
    }

    package static func costReport(cost: Double?, unpriced: Int64) throws -> AgentUsageReport {
        var object = try #require(JSONSerialization.jsonObject(with: data()) as? [String: Any])
        var program = try #require((object["programs"] as? [[String: Any]])?.first)
        var usage = try #require(program["tokenUsage"] as? [String: Any])
        var totals = try #require(usage["totals"] as? [String: Any])
        for name in ["today", "last7Days", "last30Days"] {
            var summary = try #require(totals[name] as? [String: Any])
            summary["estimatedCostUSD"] = cost.map { $0 as Any } ?? NSNull()
            summary["unpricedTokens"] = unpriced
            totals[name] = summary
        }
        var daily = try #require(usage["daily"] as? [[String: Any]])
        for index in daily.indices {
            daily[index]["estimatedCostUSD"] = cost.map { $0 as Any } ?? NSNull()
            daily[index]["unpricedTokens"] = unpriced
        }
        usage["totals"] = totals
        usage["daily"] = daily
        program["tokenUsage"] = usage
        object["programs"] = [program]
        object["pricingVersion"] = "2026-10-24"
        return try AgentUsageReport.decode(JSONSerialization.data(withJSONObject: object))
    }

    package static func tokenReport(refreshing: Bool) throws -> AgentUsageReport {
        let json = """
        {"version":1,"runtime":"recorded","generatedAt":"2026-10-23T12:34:56Z",
         "timeZone":"Asia/Shanghai","refreshing":\(refreshing),
         "scan":{"state":"\(refreshing ? "partial" : "complete")","coveredFrom":"2026-10-23",
           "coveredThrough":"2026-10-23T12:34:00Z","skippedArchives":0},
         "programs":[{"program":"claude","usageLimits":{"state":"disabled"},
           "tokenUsage":{"state":"ok","totals":{
             "today":{"tokens":{"input":1200,"cacheRead":830000,"cacheWrite":41000,"output":9800,"reasoning":0,"total":882000}},
             "last7Days":{"tokens":{"input":1200,"cacheRead":830000,"cacheWrite":41000,"output":9800,"reasoning":0,"total":882000}},
             "last30Days":{"tokens":{"input":2400,"cacheRead":1660000,"cacheWrite":82000,"output":19600,"reasoning":0,"total":1764000}}},
             "daily":[{"date":"2026-10-23","tokens":{"input":1200,"cacheRead":830000,"cacheWrite":41000,"output":9800,"reasoning":0,"total":882000}}]}},
           {"program":"codex","tokenUsage":{"state":"noData"},"usageLimits":{"state":"unavailable","reason":"programMissing"}}]}
        """
        return try AgentUsageReport.decode(Data(json.utf8))
    }

    package static func report(refreshing: Bool) throws -> AgentUsageReport {
        try AgentUsageReport.decode(reportData(refreshing: refreshing))
    }

    package static func reportData(refreshing: Bool) throws -> Data {
        var object = try #require(JSONSerialization.jsonObject(with: data()) as? [String: Any])
        object["refreshing"] = refreshing
        var programs = try #require(object["programs"] as? [[String: Any]])
        programs[0]["usageLimits"] = ["state": "disabled"]
        if var accounts = programs[0]["accounts"] as? [[String: Any]] {
            for index in accounts.indices where accounts[index]["usageLimits"] != nil {
                accounts[index]["usageLimits"] = ["state": "disabled"]
            }
            programs[0]["accounts"] = accounts
        }
        object["programs"] = programs
        return try JSONSerialization.data(withJSONObject: object)
    }

    package static func report() throws -> AgentUsageReport {
        try report(refreshing: false)
    }
}

package enum AgentUsageLimitFixture {
    package static func report(
        source: String = "service",
        state: String = "ok",
        reason: String? = nil,
        windows: [[String: Any]]? = nil
    ) throws -> AgentUsageReport {
        var object = try #require(JSONSerialization.jsonObject(with: AgentUsageFixture.data()) as? [String: Any])
        var programs = try #require(object["programs"] as? [[String: Any]])
        var limits: [String: Any] = [
            "state": state, "source": source, "observedAt": "2026-10-23T12:34:50Z", "plan": "plus",
            "windows": [
                ["id": "primary", "durationMinutes": 10_080, "usedPercent": 18,
                 "resetsAt": ISO8601DateFormatter().string(from: Date().addingTimeInterval(3 * 86_400)),
                 "expired": false],
                ["id": "secondary", "durationMinutes": 300, "usedPercent": NSNull(),
                 "resetsAt": "2026-10-23T12:00:00Z", "expired": true],
            ],
        ]
        if let windows { limits["windows"] = windows }
        if let reason { limits["reason"] = reason }
        if state != "ok" { limits.removeValue(forKey: "windows") }
        programs[programs.count - 1]["usageLimits"] = limits
        object["programs"] = programs
        return try AgentUsageReport.decode(JSONSerialization.data(withJSONObject: object))
    }
}

package enum ClaudeUsageFixture {
    package static func report(state: String = "ok") throws -> AgentUsageReport {
        var object = try #require(JSONSerialization.jsonObject(with: AgentUsageFixture.data()) as? [String: Any])
        var programs = try #require(object["programs"] as? [[String: Any]])
        let timestamp = ISO8601DateFormatter()
        let now = Date()
        programs[0]["usageLimits"] = [
            "state": state, "source": "service", "plan": "max", "reason": "programTooOld",
            "observedAt": timestamp.string(from: now.addingTimeInterval(-60)),
            "retryAt": timestamp.string(from: now.addingTimeInterval(300)),
            "windows": [
                ["id": "fiveHour", "durationMinutes": 300, "usedPercent": 12, "resetsAt": NSNull(), "expired": false],
                ["id": "sevenDayOpus", "durationMinutes": 10080, "usedPercent": 23, "resetsAt": NSNull(), "expired": false],
                ["id": "sevenDaySonnet", "durationMinutes": 10080, "usedPercent": 34, "resetsAt": NSNull(), "expired": false],
                ["id": "claude:model:Custom", "label": "Custom model", "durationMinutes": NSNull(),
                 "usedPercent": NSNull(), "resetsAt": timestamp.string(from: now.addingTimeInterval(-120)), "expired": true],
            ],
        ]
        object["programs"] = programs
        return try AgentUsageReport.decode(JSONSerialization.data(withJSONObject: object))
    }
}
