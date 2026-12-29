import Foundation
import HeelerCore
import HeelerTransport

@MainActor
final class ChatPrefetchPass {
    private static let laneCount = 16

    private let batch: HostReadBatch?
    private let batchedKind: String
    private var remaining: [(offset: Int, element: ConsoleAgent)]
    private var lanes: [Task<Void, Never>] = []
    private var task: Task<Void, Never>?
    private var taken: [Int: ConsoleAgent.ID] = [:]
    var reading: [Int: ConsoleAgent.ID] = [:]
    var needsRetry = false

    init(_ candidates: [ConsoleAgent], batching kind: String?) {
        remaining = Array(candidates.enumerated())
        batchedKind = kind ?? ""
        batch = candidates.count(where: { $0.agent.kind == kind }) > 1 ? HostReadBatch() : nil
    }

    func start(
        lane: @escaping @MainActor (Int) async -> Void, finish: @escaping @MainActor () async -> Void
    ) {
        task = Task {
            lanes = [Task { await lane(0) }]
            let widening = Task {
                guard await batch?.isReady() == true else { return }
                lanes += (1..<Self.laneCount).map { index in Task { await lane(index) } }
            }
            await lanes[0].value
            await batch?.closeUnlessOpen()
            await widening.value
            for lane in lanes { await lane.value }
            await batch?.close()
            await finish()
        }
    }

    func next(_ lane: Int) async -> (index: Int, agent: ConsoleAgent)? {
        if taken.removeValue(forKey: lane) != nil { await batch?.allowOpening() }
        if lane > 0, await batch?.isReady() != true { return nil }
        guard let position = remaining.firstIndex(where: { lane == 0 || $0.element.agent.kind == batchedKind })
        else { return nil }
        let next = remaining.remove(at: position)
        taken[lane] = next.element.id
        return (next.offset, next.element)
    }

    func reader(for agent: ConsoleAgent) -> HostReadBatch? { agent.agent.kind == batchedKind ? batch : nil }

    func isReading(_ id: ConsoleAgent.ID) -> Bool { reading.values.contains(id) }

    func interrupt(for visible: ConsoleAgent.ID) -> [ConsoleAgent.ID] {
        defer { if isReading(visible) { Task { await batch?.sendFreely() } } }
        guard reading.values.contains(where: { $0 != visible }) else { return [] }
        reading = reading.filter { $0.value == visible }
        let interrupted = taken.filter { reading[$0.key] == nil }
        remaining = []
        for lane in interrupted.keys { lanes[lane].cancel() }
        if reading.isEmpty { cancel() }
        return Array(interrupted.values)
    }

    func cancel() {
        remaining = []
        task?.cancel()
        for lane in lanes { lane.cancel() }
        Task { await batch?.close() }
    }
}
