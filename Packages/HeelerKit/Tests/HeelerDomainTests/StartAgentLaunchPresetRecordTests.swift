import Foundation
import Testing

import HeelerCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerDomainTestSupport

@MainActor
@Suite("New Agent Launch Preset record", .timeLimit(.minutes(1)))
struct StartAgentLaunchPresetRecordTests {
    private let host = Host.fixture(address: "a.example")
    private let preset = LaunchPreset(name: "Work account", kind: .claude)

    @MainActor
    private final class Records {
        var entries: [(name: String, id: ConsoleAgent.ID)] = []
        var startFails = false
    }

    private func form(recording records: Records) async -> StartAgentStore {
        let form = StartAgentStore(
            hosts: [host],
            workspaces: { _ in [] },
            existingAgentNames: { _ in [] },
            discoverAgentKinds: { _ in [.claude] },
            remoteHome: { _ in "/home/dev" },
            start: { _, _, _ in
                if records.startFails { throw TransportError.cancelled }
                return Agent(.fixture(paneID: "w1:pnew"))
            },
            awaitAgentVisible: { _ in },
            recordLaunchPreset: { records.entries.append(($0, $1)) },
            recents: RecentLaunchStore(defaults: InMemoryUserDefaults()),
            presets: { [preset] })
        form.selectedHostID = host.id
        await form.discoverAgents()
        form.launchTarget = .newWorkspace
        return form
    }

    @Test func aPresetLaunchRecordsItsNameOnTheStartedPane() async throws {
        let records = Records()
        let form = await form(recording: records)
        form.selectedPresetID = preset.id

        await form.submit()

        let id = ConsoleAgent.ID(hostID: host.id, paneID: "w1:pnew")
        #expect(form.state == .started(id))
        #expect(records.entries.map(\.name) == ["Work account"])
        #expect(records.entries.map(\.id) == [id])
    }

    @Test func aLaunchWithoutAPresetRecordsNothing() async {
        let records = Records()
        let form = await form(recording: records)
        form.selectedPresetID = nil

        await form.submit()

        #expect(form.state == .started(ConsoleAgent.ID(hostID: host.id, paneID: "w1:pnew")))
        #expect(records.entries.isEmpty)
    }

    @Test func aFailedLaunchRecordsNothing() async {
        let records = Records()
        records.startFails = true
        let form = await form(recording: records)
        form.selectedPresetID = preset.id

        await form.submit()

        #expect(records.entries.isEmpty)
    }
}
