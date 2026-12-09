import Foundation
import HeelerCore
import HeelerChatCore

extension HostConsoleProjection: AmpChatProjection {
    package func verifiedForegroundPID(in pane: String) async throws -> Int? {
        AmpPluginLocation.foreground(try await processInfo(paneID: pane))
    }

    package func ampPluginLocation(in pane: String) async throws -> AmpPluginLocation {
        guard let pid = AmpPluginLocation.foreground(try await processInfo(paneID: pane)) else {
            ProcessIdentityCache.current?.invalidateAmp(pane: pane)
            throw AmpChatProblem.unidentified
        }
        if let cached = ProcessIdentityCache.current?.lookupAmpLocation(
            pane: pane, foregroundPID: pid, serverInstance: nil)
        {
            return cached
        }
        let key = String(pid)
        let facts = try await withHostServices {
            try await $0.readProcesses(.init(pids: [key], readsStart: true, valuesOf: ["HOME", "XDG_CONFIG_HOME"]))
        }
        guard let fact = facts[key], let place = AmpPluginLocation(pid: pid, facts: fact),
            AmpPluginLocation.foreground(try await processInfo(paneID: pane)) == pid
        else { throw AmpChatProblem.unidentified }
        ProcessIdentityCache.current?.storeAmpLocation(place, pane: pane)
        return place
    }

    package func exchangeAmp(_ request: AmpChatRequest, record: AmpPluginRecord, at place: AmpPluginLocation, in pane: String) async throws -> AmpChatReply {
        try await session.withTransportOnce { try await $0.exchangeAmpChat(request, record: record) }
    }

    package func installAmp(at place: AmpPluginLocation, replacing previous: Data?, in pane: String) async throws {
        try await session.withTransportOnce { try await $0.installAmpChatPlugin(in: place.directory, replacing: previous) }
    }
}
