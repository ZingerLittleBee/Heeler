import Foundation

extension HostConsoleProjection: AmpChatProjection {
    package func ampPluginLocation(in pane: String) async throws -> AmpPluginLocation {
        guard let pid = AmpPluginLocation.foreground(try await processInfo(paneID: pane)) else {
            throw AmpChatProblem.unidentified
        }
        let key = String(pid)
        let facts = try await withHostServices {
            try await $0.readProcesses(.init(pids: [key], readsStart: true, valuesOf: ["HOME", "XDG_CONFIG_HOME"]))
        }
        guard let fact = facts[key], let place = AmpPluginLocation(pid: pid, facts: fact),
            AmpPluginLocation.foreground(try await processInfo(paneID: pane)) == pid
        else { throw AmpChatProblem.unidentified }
        return place
    }

    package func exchangeAmp(_ request: AmpChatRequest, record: AmpPluginRecord, at place: AmpPluginLocation, in pane: String) async throws -> AmpChatReply {
        try await session.withTransportOnce { try await $0.exchangeAmpChat(request, record: record) }
    }

    package func installAmp(at place: AmpPluginLocation, replacing previous: Data?, in pane: String) async throws {
        try await session.withTransportOnce { try await $0.installAmpChatPlugin(in: place.directory, replacing: previous) }
    }
}
