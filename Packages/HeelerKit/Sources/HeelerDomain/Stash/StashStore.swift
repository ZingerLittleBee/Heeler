import Foundation
import Observation
import HeelerCore

package struct StashedAgent: Codable, Hashable, Sendable, Identifiable {
    package let program: String
    package let sessionID: String
    package var title: String?
    package var name: String?
    package var directory: String?
    package var accountDirectory: String?

    package var displayTitle: String { title ?? name ?? sessionID }

    package init(_ conversation: ResumableConversation, name: String?) {
        program = conversation.program.rawValue
        sessionID = conversation.sessionID
        title = conversation.title
        self.name = name
        directory = conversation.directory
        accountDirectory = conversation.accountDirectory
    }

    package var conversation: ResumableConversation? {
        guard let program = ResumableProgram(rawValue: program) else { return nil }
        return ResumableConversation(
            program: program, sessionID: sessionID, title: title, directory: directory,
            modified: nil, accountDirectory: accountDirectory)
    }

    package var id: ResumableConversation.ID { program + ":" + sessionID }
}

package struct Stash: Codable, Hashable, Sendable, Identifiable {
    package let id: UUID
    package let hostConnection: HostMachine.Connection
    package let serverID: Host.ID?
    package let title: String
    package var directory: String?
    package let createdAt: Date
    package var agents: [StashedAgent]

    package init(
        id: UUID = UUID(),
        hostConnection: HostMachine.Connection,
        serverID: Host.ID? = nil,
        title: String,
        directory: String?,
        createdAt: Date,
        agents: [StashedAgent]
    ) {
        self.id = id
        self.hostConnection = hostConnection
        self.serverID = serverID
        self.title = title
        self.directory = directory
        self.createdAt = createdAt
        self.agents = agents
    }
}

@MainActor
@Observable
package final class StashStore {
    package static let defaultsKey = "console.stashes"
    package static let maxEntries = 200
    private static let blobVersion = 1

    private struct PersistedBlob: Codable {
        let version: Int
        let entries: [Stash]
    }

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var keepsSavedBytes = false
    @ObservationIgnored private var entries: [Stash] = []
    private var revision: UInt64 = 0

    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
    }

    package func stashes(on hostConnection: HostMachine.Connection) -> [Stash] {
        _ = revision
        ensureLoaded()
        return entries.filter { $0.hostConnection == hostConnection }
    }

    package var count: Int {
        _ = revision
        ensureLoaded()
        return entries.count
    }

    package func stash(_ id: UUID) -> Stash? {
        _ = revision
        ensureLoaded()
        return entries.first { $0.id == id }
    }

    package func contains(_ agentID: ResumableConversation.ID, on hostConnection: HostMachine.Connection) -> Bool {
        _ = revision
        ensureLoaded()
        return entries.contains {
            $0.hostConnection == hostConnection && $0.agents.contains { $0.id == agentID }
        }
    }

    package func add(_ stash: Stash) {
        ensureLoaded()
        guard !stash.agents.isEmpty else { return }
        entries.insert(stash, at: 0)
        if entries.count > Self.maxEntries { entries.removeLast(entries.count - Self.maxEntries) }
        changed()
    }

    package func remove(_ id: UUID) {
        ensureLoaded()
        let before = entries.count
        entries.removeAll { $0.id == id }
        guard entries.count != before else { return }
        changed()
    }

    package func setTitles(_ titles: [ResumableConversation.ID: String], in id: UUID) {
        ensureLoaded()
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var didChange = false
        for position in entries[index].agents.indices {
            let agentID = entries[index].agents[position].id
            guard let title = titles[agentID], !title.isEmpty, entries[index].agents[position].title != title else { continue }
            entries[index].agents[position].title = title
            didChange = true
        }
        if didChange { changed() }
    }

    package func removeAgents(_ agentIDs: Set<ResumableConversation.ID>, from id: UUID) {
        ensureLoaded()
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].agents.removeAll { agentIDs.contains($0.id) }
        if entries[index].agents.isEmpty { entries.remove(at: index) }
        changed()
    }

    private func changed() {
        persist()
        revision &+= 1
    }

    private func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let data = defaults?.data(forKey: Self.defaultsKey) else { return }
        guard let blob = try? JSONDecoder().decode(PersistedBlob.self, from: data),
            blob.version == Self.blobVersion
        else {
            keepsSavedBytes = true
            return
        }
        entries = blob.entries
    }

    private func persist() {
        guard let defaults, !keepsSavedBytes else { return }
        let blob = PersistedBlob(version: Self.blobVersion, entries: entries)
        if let data = try? JSONEncoder().encode(blob) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}
