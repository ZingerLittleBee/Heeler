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
@Suite("Agent usage limits", .serialized, .timeLimit(.minutes(1)))
struct AgentUsageLimitsTests {
    @Test func theSharedVectorCarriesClaudeServiceAndNullableModelWindows() throws {
        let report = try AgentUsageReport.decode(AgentUsageFixture.data())
        let limits = try #require(report.programs?.first?.usageLimits)
        #expect(limits.state == "ok")
        #expect(limits.source == "service")
        #expect(limits.plan == "max")
        #expect(limits.windows?.map(\.id) == ["fiveHour", "sevenDayOpus", "sevenDaySonnet", "claude:model:Custom model"])
        #expect(limits.windows?.first?.resetsAt == nil)
        #expect(limits.windows?.first?.usedPercent == 12)
        #expect(limits.windows?.last?.label == "Custom model")
        #expect(limits.windows?.last?.durationMinutes == nil)
        #expect(limits.windows?.last?.usedPercent == nil)
        #expect(limits.windows?.last?.expired == true)
    }

    @Test func theStoreKeepsLimitSourcesAndExpiredWindowsFromThePlugin() async throws {
        let report = try AgentUsageLimitFixture.report(source: "lastSession")
        let hostID = UUID()
        let transport = ScriptedTransport()
        await transport.setHeelerPlugin(.success(.init(pluginRoot: "/plugins/heeler", version: "0.7.0")))
        await transport.setAgentUsage(.success(report))
        let store = AgentUsageStore(hostID: hostID,
            transports: ScriptedTransportProvider(transports: [hostID: transport]))
        await store.refresh()
        guard case .available(let received) = store.state else {
            Issue.record("The Host must retain the reported Usage Limits.")
            return
        }
        let limits = try #require(received.programs?.last?.usageLimits)
        #expect(limits.source == "lastSession")
        #expect(limits.observedAt == "2026-10-23T12:34:50Z")
        #expect(limits.plan == "plus")
        #expect(limits.windows?.first?.durationMinutes == 10_080)
        #expect(limits.windows?.first?.usedPercent == 18)
        #expect(limits.windows?.last?.expired == true)
        #expect(limits.windows?.last?.usedPercent == nil)
    }

    @Test func theSharedNodeVectorCarriesDefaultGroupWindowsWithAnExpiredReading() throws {
        let limits = try #require(AgentUsageFixture.report().programs?.last?.usageLimits)
        #expect(limits.state == "ok")
        #expect(limits.source == "lastSession")
        #expect(limits.observedAt == "2026-10-23T12:34:50.000Z")
        #expect(limits.plan == "plus")
        #expect(limits.windows?.first?.id == "primary")
        #expect(limits.windows?.first?.durationMinutes == 10_080)
        #expect(limits.windows?.first?.usedPercent == 18)
        #expect(limits.windows?.last?.id == "secondary")
        #expect(limits.windows?.last?.expired == true)
        #expect(limits.windows?.last?.usedPercent == nil)
    }
}
