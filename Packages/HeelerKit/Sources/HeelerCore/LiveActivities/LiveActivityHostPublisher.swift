import Foundation
import HeelerExtensionCore

@MainActor
package final class LiveActivityHostPublisher {
    private actor Worker {
        private let store: LiveActivityHostSnapshotStore
        private var hasLoaded = false
        private var published: LiveActivityHostSnapshot?
        private var latestSequence: UInt64 = 0
        private var pending: LiveActivityHostSnapshot?
        private var isRunning = false

        init(store: LiveActivityHostSnapshotStore) {
            self.store = store
        }

        func enqueue(_ snapshot: LiveActivityHostSnapshot, sequence: UInt64) {
            guard sequence > latestSequence else { return }
            latestSequence = sequence
            pending = snapshot
            guard !isRunning else { return }
            isRunning = true
            Task.detached(priority: .utility) {
                await self.drain()
            }
        }

        private func drain() {
            while let next = pending {
                pending = nil
                if !hasLoaded {
                    published = store.read()
                    hasLoaded = true
                }
                guard next != published else { continue }
                published = next
                store.write(next)
            }
            isRunning = false
        }
    }

    private let store: LiveActivityHostSnapshotStore
    private let asyncIO: Bool
    private let worker: Worker?
    private lazy var published: LiveActivityHostSnapshot? = store.read()
    private var lastSubmitted: LiveActivityHostSnapshot?
    private var nextWriteSequence: UInt64 = 0

    package convenience init() {
        self.init(store: LiveActivityHostSnapshotStore(), asyncIO: true)
    }

    package init(store: LiveActivityHostSnapshotStore, asyncIO: Bool = false) {
        self.store = store
        self.asyncIO = asyncIO
        self.worker = asyncIO ? Worker(store: store) : nil
    }

    package func publish(_ hosts: [Host]) {
        let catalog = hosts.map { (id: $0.id.uuidString, name: $0.displayName) }
        let labels = HostMonogram.labels(for: catalog)
        let snapshot = LiveActivityHostSnapshot(
            v: LiveActivityHostSnapshot.currentVersion,
            hosts: catalog.map { entry in
                .init(id: entry.id, name: entry.name, label: labels[entry.id])
            })
        if asyncIO, let worker {
            guard snapshot != lastSubmitted else { return }
            lastSubmitted = snapshot
            nextWriteSequence &+= 1
            let sequence = nextWriteSequence
            Task.detached(priority: .utility) {
                await worker.enqueue(snapshot, sequence: sequence)
            }
            return
        }
        guard snapshot != published else { return }
        published = snapshot
        store.write(snapshot)
    }
}
