import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerChatCore

package struct ChatFollowRecord: Codable, Equatable, Sendable {
    package enum Kind: String, Codable, Sendable {
        case resume
        case conversationSwitch
    }

    package static let lifetime: TimeInterval = 30 * 60

    package let kind: Kind
    package let hostID: Host.ID
    package let paneID: String
    package let terminalID: String
    package let program: ChatProgram
    package let reported: String?
    package let follows: String
    package let processGroupID: Int
    package let recordedAt: Date

    package var agentID: ConsoleAgent.ID { ConsoleAgent.ID(hostID: hostID, paneID: paneID) }

    package func isReported(_ session: AgentSessionInfo?) -> Bool {
        switch ConversationReference.resolve(session) {
        case .noSession: reported == nil
        case .bound(let reference): reference.program == program && reference.sessionID == reported
        case .unsupported, .unidentified: false
        }
    }

    package func isExpired(at now: Date) -> Bool {
        now.timeIntervalSince(recordedAt) >= Self.lifetime || now < recordedAt
    }

    package init(
        kind: Kind,
        hostID: Host.ID,
        paneID: String,
        terminalID: String,
        program: ChatProgram,
        reported: String?,
        follows: String,
        processGroupID: Int,
        recordedAt: Date
    ) {
        self.kind = kind
        self.hostID = hostID
        self.paneID = paneID
        self.terminalID = terminalID
        self.program = program
        self.reported = reported
        self.follows = follows
        self.processGroupID = processGroupID
        self.recordedAt = recordedAt
    }
}

@MainActor
package final class ChatFollowRecordStore {
    package static let defaultsKey = "chat.follow-records"
    package static let maxEntries = 64

    private nonisolated(unsafe) let defaults: UserDefaults?
    package let now: () -> Date
    private var isLoaded = false
    private var pendingRetainedHosts: Set<Host.ID>?
    private var records: [ConsoleAgent.ID: ChatFollowRecord] = [:]
    private var unlisted: Set<ConsoleAgent.ID> = []

    package init(defaults: UserDefaults? = nil, now: @escaping () -> Date = { Date() }) {
        self.defaults = defaults
        self.now = now
    }

    private func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        var needsPersist = false
        if let defaults, let data = defaults.data(forKey: Self.defaultsKey),
            let decoded = try? JSONDecoder().decode([ChatFollowRecord].self, from: data)
        {
            let current = now()
            for record in decoded where !record.isExpired(at: current) {
                if let kept = records[record.agentID], kept.recordedAt >= record.recordedAt { continue }
                records[record.agentID] = record
            }
            if records.count != decoded.count { needsPersist = true }
        }
        if let retainedHosts = pendingRetainedHosts {
            pendingRetainedHosts = nil
            if records.keys.contains(where: { !retainedHosts.contains($0.hostID) }) {
                records = records.filter { retainedHosts.contains($0.key.hostID) }
                needsPersist = true
            }
        }
        if needsPersist { persist() }
    }

    package var isEmpty: Bool {
        if !isLoaded, defaults?.object(forKey: Self.defaultsKey) == nil {
            isLoaded = true
            pendingRetainedHosts = nil
            return true
        }
        ensureLoaded()
        return records.isEmpty
    }

    package func hasRecords(on hostID: Host.ID) -> Bool {
        ensureLoaded()
        return records.keys.contains { $0.hostID == hostID }
    }

    package func record(for id: ConsoleAgent.ID) -> ChatFollowRecord? {
        ensureLoaded()
        guard let record = records[id], !record.isExpired(at: now()) else { return nil }
        return record
    }

    package func records(on hostID: Host.ID) -> [ChatFollowRecord] {
        ensureLoaded()
        let current = now()
        return records.values.filter { $0.hostID == hostID && !$0.isExpired(at: current) }
    }

    package func save(_ record: ChatFollowRecord, listed: Bool) {
        ensureLoaded()
        if let kept = records[record.agentID], kept.recordedAt > record.recordedAt { return }
        records[record.agentID] = record
        if listed { unlisted.remove(record.agentID) } else { unlisted.insert(record.agentID) }
        if records.count > Self.maxEntries,
            let oldest = records.values.min(by: { $0.recordedAt < $1.recordedAt })
        {
            records[oldest.agentID] = nil
            unlisted.remove(oldest.agentID)
        }
        persist()
    }

    package func remove(_ id: ConsoleAgent.ID) {
        ensureLoaded()
        unlisted.remove(id)
        guard records.removeValue(forKey: id) != nil else { return }
        persist()
    }

    package func removeHost(_ hostID: Host.ID) {
        guard hasRecords(on: hostID) else { return }
        records = records.filter { $0.key.hostID != hostID }
        unlisted = unlisted.filter { $0.hostID != hostID }
        persist()
    }

    package func retainHosts(_ hostIDs: Set<Host.ID>) {
        guard isLoaded else {
            pendingRetainedHosts = hostIDs
            return
        }
        guard records.keys.contains(where: { !hostIDs.contains($0.hostID) }) else { return }
        records = records.filter { hostIDs.contains($0.key.hostID) }
        unlisted = unlisted.filter { hostIDs.contains($0.hostID) }
        persist()
    }

    package func retain(on hostID: Host.ID, agents: [String: Agent]) {
        ensureLoaded()
        let current = now()
        var changed = false
        for (id, record) in records where id.hostID == hostID {
            let keeps: Bool
            if record.isExpired(at: current) {
                keeps = false
            } else if let agent = agents[record.paneID] {
                unlisted.remove(id)
                keeps = agent.terminalID == record.terminalID && record.isReported(agent.agentSession)
            } else {
                keeps = unlisted.contains(id)
            }
            guard !keeps else { continue }
            records[id] = nil
            unlisted.remove(id)
            changed = true
        }
        if changed { persist() }
    }

    private func persist() {
        guard let defaults else { return }
        if records.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
            return
        }
        let ordered = records.values.sorted { $0.recordedAt > $1.recordedAt }
        guard let data = try? JSONEncoder().encode(ordered) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
