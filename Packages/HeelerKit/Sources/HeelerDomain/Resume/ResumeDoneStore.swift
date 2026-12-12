import Foundation
import Observation
import HeelerCore

package enum ResumeConversationSortOrder: String, CaseIterable, Hashable, Sendable {
    case recentActivity
    case titleAscending
    case directoryAscending
    case program

    package var title: String {
        switch self {
        case .recentActivity: String(localized: "Last Active")
        case .titleAscending: String(localized: "Title (A–Z)")
        case .directoryAscending: String(localized: "Directory (A–Z)")
        case .program: String(localized: "Agent")
        }
    }
}

package struct DoneConversationEntry: Codable, Hashable, Sendable {
    package let hostConnection: HostMachine.Connection
    package let conversationID: ResumableConversation.ID
    package let markedAt: Date

    package init(
        hostConnection: HostMachine.Connection,
        conversationID: ResumableConversation.ID,
        markedAt: Date
    ) {
        self.hostConnection = hostConnection
        self.conversationID = conversationID
        self.markedAt = markedAt
    }
}

@MainActor
@Observable
package final class ResumeDoneStore {
    package static let entriesDefaultsKey = "resume.done-conversations"
    package static let sortOrderDefaultsKey = "resume.sort-order"
    package static let hideDoneDefaultsKey = "resume.hide-done"
    package static let maxEntries = 1_000

    private struct EntryKey: Hashable {
        let hostConnection: HostMachine.Connection
        let conversationID: ResumableConversation.ID
    }

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var entries: [EntryKey: DoneConversationEntry] = [:]
    @ObservationIgnored private var storedSortOrder: ResumeConversationSortOrder = .recentActivity
    @ObservationIgnored private var storedHideDone = true
    private var revision: UInt64 = 0

    package init(
        defaults: UserDefaults? = nil,
        now: @escaping () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.now = now
    }

    package var sortOrder: ResumeConversationSortOrder {
        get {
            _ = revision
            ensureLoaded()
            return storedSortOrder
        }
        set {
            ensureLoaded()
            guard storedSortOrder != newValue else { return }
            storedSortOrder = newValue
            defaults?.set(newValue.rawValue, forKey: Self.sortOrderDefaultsKey)
            revision &+= 1
        }
    }

    package var hideDone: Bool {
        get {
            _ = revision
            ensureLoaded()
            return storedHideDone
        }
        set {
            ensureLoaded()
            guard storedHideDone != newValue else { return }
            storedHideDone = newValue
            defaults?.set(newValue, forKey: Self.hideDoneDefaultsKey)
            revision &+= 1
        }
    }

    package func isDone(
        _ conversationID: ResumableConversation.ID,
        on hostConnection: HostMachine.Connection
    ) -> Bool {
        _ = revision
        ensureLoaded()
        return entries[EntryKey(hostConnection: hostConnection, conversationID: conversationID)] != nil
    }

    package func doneIDs(on hostConnection: HostMachine.Connection) -> Set<ResumableConversation.ID> {
        _ = revision
        ensureLoaded()
        var result: Set<ResumableConversation.ID> = []
        for entry in entries.values where entry.hostConnection == hostConnection {
            result.insert(entry.conversationID)
        }
        return result
    }

    package func markDone(
        _ conversationID: ResumableConversation.ID,
        on hostConnection: HostMachine.Connection
    ) {
        markDone([conversationID], on: hostConnection)
    }

    package func markDone(
        _ conversationIDs: [ResumableConversation.ID],
        on hostConnection: HostMachine.Connection
    ) {
        guard !conversationIDs.isEmpty else { return }
        ensureLoaded()
        let timestamp = now()
        var changed = false
        for conversationID in conversationIDs {
            let key = EntryKey(hostConnection: hostConnection, conversationID: conversationID)
            let entry = DoneConversationEntry(
                hostConnection: hostConnection,
                conversationID: conversationID,
                markedAt: timestamp)
            if entries[key] != entry {
                entries[key] = entry
                changed = true
            }
        }
        guard changed else { return }
        trimExcessEntries()
        persistEntries()
        revision &+= 1
    }

    package func unmarkDone(
        _ conversationID: ResumableConversation.ID,
        on hostConnection: HostMachine.Connection
    ) {
        unmarkDone([conversationID], on: hostConnection)
    }

    package func unmarkDone(
        _ conversationIDs: [ResumableConversation.ID],
        on hostConnection: HostMachine.Connection
    ) {
        guard !conversationIDs.isEmpty else { return }
        ensureLoaded()
        var changed = false
        for conversationID in conversationIDs {
            let key = EntryKey(hostConnection: hostConnection, conversationID: conversationID)
            if entries.removeValue(forKey: key) != nil {
                changed = true
            }
        }
        guard changed else { return }
        persistEntries()
        revision &+= 1
    }

    @discardableResult
    package func toggleDone(
        _ conversationID: ResumableConversation.ID,
        on hostConnection: HostMachine.Connection
    ) -> Bool {
        if isDone(conversationID, on: hostConnection) {
            unmarkDone(conversationID, on: hostConnection)
            return false
        }
        markDone(conversationID, on: hostConnection)
        return true
    }

    package func retainHosts(_ connections: Set<HostMachine.Connection>) {
        ensureLoaded()
        let filtered = entries.filter { connections.contains($0.key.hostConnection) }
        guard filtered.count != entries.count else { return }
        entries = filtered
        persistEntries()
        revision &+= 1
    }

    private func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        guard let defaults else { return }
        if let rawSort = defaults.string(forKey: Self.sortOrderDefaultsKey),
            let parsed = ResumeConversationSortOrder(rawValue: rawSort)
        {
            storedSortOrder = parsed
        }
        if defaults.object(forKey: Self.hideDoneDefaultsKey) != nil {
            storedHideDone = defaults.bool(forKey: Self.hideDoneDefaultsKey)
        }
        if let data = defaults.data(forKey: Self.entriesDefaultsKey),
            let decoded = try? JSONDecoder().decode([DoneConversationEntry].self, from: data)
        {
            for entry in decoded {
                let key = EntryKey(hostConnection: entry.hostConnection, conversationID: entry.conversationID)
                if let existing = entries[key], existing.markedAt >= entry.markedAt { continue }
                entries[key] = entry
            }
        }
    }

    private func trimExcessEntries() {
        guard entries.count > Self.maxEntries else { return }
        let kept = entries.values
            .sorted { $0.markedAt > $1.markedAt }
            .prefix(Self.maxEntries)
        entries = Dictionary(
            uniqueKeysWithValues: kept.map {
                (EntryKey(hostConnection: $0.hostConnection, conversationID: $0.conversationID), $0)
            })
    }

    private func persistEntries() {
        guard let defaults else { return }
        if entries.isEmpty {
            defaults.removeObject(forKey: Self.entriesDefaultsKey)
            return
        }
        let ordered = entries.values.sorted { $0.markedAt > $1.markedAt }
        guard let data = try? JSONEncoder().encode(ordered) else { return }
        defaults.set(data, forKey: Self.entriesDefaultsKey)
    }
}
