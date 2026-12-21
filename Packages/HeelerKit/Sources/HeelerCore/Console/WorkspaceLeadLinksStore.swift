import Foundation
import Observation

@MainActor
@Observable
package final class WorkspaceLeadLinksStore {
    private static let defaultsKey = "workspace-lead-links"
    private static let blobVersion = 1

    private struct PersistedBlob: Codable {
        let version: Int
        let entries: [Entry]
    }

    private struct Entry: Codable, Equatable {
        let hostID: UUID
        let workspaceID: String
        let leadID: String
    }

    private var links: [Host.ID: [String: String]] = [:]
    package private(set) var revision: UInt64 = 0
    @ObservationIgnored private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    /// A Workspace's picked lead, or an empty string when the pick is "no lead".
    package func pick(hostID: Host.ID, workspaceID: String) -> String? {
        _ = revision
        return links[hostID]?[workspaceID]
    }

    package func picks(hostID: Host.ID) -> [String: String] {
        _ = revision
        return links[hostID] ?? [:]
    }

    package func setLead(hostID: Host.ID, workspaceID: String, leadID: String) {
        guard !workspaceID.isEmpty, workspaceID != leadID, links[hostID]?[workspaceID] != leadID else { return }
        links[hostID, default: [:]][workspaceID] = leadID
        changed()
    }

    package func clearPick(hostID: Host.ID, workspaceID: String) {
        guard links[hostID]?.removeValue(forKey: workspaceID) != nil else { return }
        if links[hostID]?.isEmpty == true { links[hostID] = nil }
        changed()
    }

    package func removeLinks(hostID: Host.ID) {
        guard links.removeValue(forKey: hostID) != nil else { return }
        changed()
    }

    private func changed() {
        persist()
        revision &+= 1
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.defaultsKey),
            let blob = try? JSONDecoder().decode(PersistedBlob.self, from: data),
            blob.version == Self.blobVersion
        else { return }
        for entry in blob.entries { links[entry.hostID, default: [:]][entry.workspaceID] = entry.leadID }
    }

    private func persist() {
        let entries = links.flatMap { host, picks in
            picks.map { Entry(hostID: host, workspaceID: $0.key, leadID: $0.value) }
        }.sorted { ($0.hostID.uuidString, $0.workspaceID) < ($1.hostID.uuidString, $1.workspaceID) }
        guard let data = try? JSONEncoder().encode(PersistedBlob(version: Self.blobVersion, entries: entries))
        else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

package extension ConsoleWorkspace {
    /// Picked in Heeler: it outranks what a tool set and what the listing implies.
    func applyingPick(_ lead: String?) -> ConsoleWorkspace {
        guard let lead else { return self }
        var picked = self
        picked.helperLead = .declared(lead)
        picked.isLeadPicked = true
        return picked
    }
}
