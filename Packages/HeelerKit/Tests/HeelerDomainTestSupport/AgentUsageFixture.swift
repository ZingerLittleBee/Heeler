import Foundation
import HeelerCore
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

    package static func antigravityReport() throws -> AgentUsageReport {
        try AgentUsageReport.decode(vectorData())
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
        reason: String? = nil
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
        if let reason { limits["reason"] = reason }
        if state != "ok" { limits.removeValue(forKey: "windows") }
        programs[programs.count - 1]["usageLimits"] = limits
        object["programs"] = programs
        return try AgentUsageReport.decode(JSONSerialization.data(withJSONObject: object))
    }
}
