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
import HeelerExtensionCore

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

    @Test func aFailedReadKeepsTheLastReadingUntilItsWindowsReset() throws {
        let read = try AgentUsageLimitFixture.report()
        let failed = try AgentUsageLimitFixture.report(state: "error", reason: "requestFailed")
        let all = AgentUsageLimitsChoice(claude: true, codex: true, agy: true)
        let now = Date()

        let kept = failed.preservingLiveLimitsNotReadAgain(
            from: read, previousIncluded: all, currentIncluded: all, now: now)
        let limits = try #require(kept.programs?.last?.usageLimits)
        #expect(limits.state == "throttled")
        #expect(limits.reason == "requestFailed")
        #expect(limits.windows?.first?.usedPercent == 18)

        let beforeReset = failed.preservingLiveLimitsNotReadAgain(
            from: kept, previousIncluded: all, currentIncluded: all, now: now.addingTimeInterval(2 * 86_400))
        #expect(beforeReset.programs?.last?.usageLimits.state == "throttled")

        let afterReset = failed.preservingLiveLimitsNotReadAgain(
            from: kept, previousIncluded: all, currentIncluded: all, now: now.addingTimeInterval(4 * 86_400))
        #expect(afterReset.programs?.last?.usageLimits.state == "error")
    }

    @Test func anAnswerThatNeedsTheUserKeepsTheLastReadingForHalfAnHour() throws {
        let read = try AgentUsageLimitFixture.report()
        let missing = try AgentUsageLimitFixture.report(state: "unavailable", reason: "programMissing")
        let all = AgentUsageLimitsChoice(claude: true, codex: true, agy: true)
        let now = Date()

        let kept = missing.preservingLiveLimitsNotReadAgain(
            from: read, previousIncluded: all, currentIncluded: all, now: now)
        #expect(kept.programs?.last?.usageLimits.state == "throttled")
        #expect(kept.programs?.last?.usageLimits.windows?.first?.usedPercent == 18)

        let withinGrace = missing.preservingLiveLimitsNotReadAgain(
            from: kept, previousIncluded: all, currentIncluded: all, now: now.addingTimeInterval(29 * 60))
        #expect(withinGrace.programs?.last?.usageLimits.state == "throttled")

        let pastGrace = missing.preservingLiveLimitsNotReadAgain(
            from: withinGrace, previousIncluded: all, currentIncluded: all, now: now.addingTimeInterval(31 * 60))
        #expect(pastGrace.programs?.last?.usageLimits.state == "unavailable")
        #expect(pastGrace.programs?.last?.usageLimits.reason == "programMissing")
    }

    @Test func aBackgroundReadingKeepsTheWidgetsLastWindowsByTheSameRule() throws {
        let hostID = UUID()
        let now = Date()
        let read = AgentUsageStore.State.available(try AgentUsageLimitFixture.report())
        let missing = AgentUsageStore.State.available(
            try AgentUsageLimitFixture.report(state: "unavailable", reason: "programMissing"))
        let shown = UsageWidgetSnapshot(
            readings: [AgentUsageWidgetReading(id: hostID, name: "Studio Mac", state: read, readAt: now, isConnected: true)],
            previous: nil, now: now)
        func backgroundReading(after previous: UsageWidgetSnapshot, at date: Date) -> UsageWidgetSnapshot.Limits? {
            UsageWidgetSnapshot(
                readings: [
                    AgentUsageWidgetReading(
                        id: hostID, name: "Studio Mac", state: missing, readAt: date, isConnected: true,
                        keepsLastReadings: true)
                ],
                previous: previous, now: date
            ).host(hostID)?.limits.first { $0.program == "codex" }
        }

        let firstRead = now.addingTimeInterval(60)
        let kept = try #require(backgroundReading(after: shown, at: firstRead))
        #expect(kept.isLastReading)
        #expect(kept.windows.first?.usedPercent == 18)
        #expect(kept.leftOut == nil)

        let keptSnapshot = UsageWidgetSnapshot(
            readings: [
                AgentUsageWidgetReading(
                    id: hostID, name: "Studio Mac", state: missing, readAt: firstRead, isConnected: true,
                    keepsLastReadings: true)
            ],
            previous: shown, now: firstRead)
        let pastGrace = try #require(backgroundReading(after: keptSnapshot, at: firstRead.addingTimeInterval(31 * 60)))
        #expect(!pastGrace.isLastReading)
        #expect(pastGrace.windows.isEmpty)
        #expect(pastGrace.leftOut == .programMissing)
    }
}
