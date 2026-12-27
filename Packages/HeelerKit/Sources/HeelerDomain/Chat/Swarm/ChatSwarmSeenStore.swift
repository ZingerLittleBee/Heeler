import Foundation
import HeelerChatCore
import Observation

@MainActor
@Observable
package final class ChatSwarmSeenStore {
    package static let defaultsKey = "chat.swarm-seen"
    private static let maxEntries = 64

    private struct Entry: Codable, Equatable {
        var id: String
        var seq: Int
        var finishedRound: Int?
    }

    private struct Memory: Codable {
        var since: Date
        var entries: [Entry]
    }

    private var memory: Memory
    @ObservationIgnored private let defaults: UserDefaults?

    package init(defaults: UserDefaults?) {
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.defaultsKey),
            let stored = try? JSONDecoder().decode(Memory.self, from: data)
        {
            memory = stored
        } else {
            memory = Memory(since: Date(), entries: [])
            save()
        }
    }

    package func hasUnseenResult(_ swarm: ChatSwarmModel) -> Bool {
        guard let id = swarm.id, let round = swarm.current, round.isFinished, round.total > 0,
            let endedAt = round.endedAt, endedAt > memory.since
        else { return false }
        guard let entry = memory.entries.first(where: { $0.id == id }), entry.finishedRound == round.id else {
            return true
        }
        return (round.latestReport ?? 0) > entry.seq
    }

    package func markSeen(_ swarm: ChatSwarmModel) {
        guard let id = swarm.id, let round = swarm.current, let newest = swarm.posts.last?.seq else { return }
        let place = memory.entries.firstIndex { $0.id == id }
        let known = place.map { memory.entries[$0] }
        let finished = round.isFinished ? round.id : known?.finishedRound
        let entry = Entry(id: id, seq: max(newest, known?.seq ?? 0), finishedRound: finished)
        guard entry != known else { return }
        if let place { memory.entries.remove(at: place) }
        memory.entries.insert(entry, at: 0)
        if memory.entries.count > Self.maxEntries {
            memory.entries.removeLast(memory.entries.count - Self.maxEntries)
        }
        save()
    }

    private func save() {
        guard let defaults, let data = try? JSONEncoder().encode(memory) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
