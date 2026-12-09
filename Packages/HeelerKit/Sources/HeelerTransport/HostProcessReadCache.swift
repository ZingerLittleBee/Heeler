import Foundation
import HeelerCore

package actor HostProcessReadCache {
    package static let immutableFactTTL: Duration = .seconds(15)
    package static let argumentsTTL: Duration = .seconds(5)
    private static let maximumCachedEntries = 64

    private struct RequestKey: Hashable, Sendable {
        let pids: [String]
        let readsStart: Bool
        let valuesOf: [String]
        let namesOf: [String]
        let namesWithPrefix: [String]
        let readsOpenFiles: Bool
        let argumentsAmong: [String]
        let preservesArgumentOrder: Bool
        let descendantsOf: String?
        let prefersDarwinChildPIDs: Bool

        init(_ request: HostProcessReader.Request) {
            pids = request.pids.sorted()
            readsStart = request.readsStart
            valuesOf = request.valuesOf.sorted()
            namesOf = request.namesOf.sorted()
            namesWithPrefix = request.namesWithPrefix.sorted()
            readsOpenFiles = request.readsOpenFiles
            argumentsAmong = request.argumentsAmong.sorted()
            preservesArgumentOrder = request.preservesArgumentOrder
            descendantsOf = request.descendantsOf
            prefersDarwinChildPIDs = request.prefersDarwinChildPIDs
        }
    }

    private struct CachedEntry {
        let value: [String: HostProcessReader.Facts]
        let storedAt: ContinuousClock.Instant
        let ttl: Duration
    }

    private struct InFlightEntry {
        let id: UInt64
        let task: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<[String: HostProcessReader.Facts], any Error>]
    }

    private var cached: [RequestKey: CachedEntry] = [:]
    private var inFlight: [RequestKey: InFlightEntry] = [:]
    private var nextInFlightID: UInt64 = 0
    private var generation: UInt64 = 0

    package init() {}

    package static func defaultTTL(for request: HostProcessReader.Request) -> Duration? {
        guard !request.readsOpenFiles, request.descendantsOf == nil else { return nil }
        return request.readsArguments ? argumentsTTL : immutableFactTTL
    }

    package func read(
        _ request: HostProcessReader.Request,
        maxAge: Duration? = nil,
        fetch: @escaping @Sendable () async throws -> [String: HostProcessReader.Facts]
    ) async throws -> [String: HostProcessReader.Facts] {
        try Task.checkCancellation()
        let key = RequestKey(request)
        let cacheTTL = Self.defaultTTL(for: request)
        let allowedAge: Duration?
        if let maxAge {
            allowedAge = maxAge > .zero ? maxAge : nil
        } else {
            allowedAge = cacheTTL
        }

        if let allowedAge, let entry = cached[key] {
            if entry.storedAt.duration(to: .now) <= allowedAge {
                return entry.value
            }
            if entry.storedAt.duration(to: .now) > entry.ttl {
                cached.removeValue(forKey: key)
            }
        }

        let waiterID = UUID()
        let entryID: UInt64
        if let existing = inFlight[key] {
            entryID = existing.id
        } else {
            nextInFlightID &+= 1
            entryID = nextInFlightID
            let capturedGeneration = generation
            let task = Task {
                let result: Result<[String: HostProcessReader.Facts], any Error>
                do {
                    result = .success(try await fetch())
                } catch {
                    result = .failure(error)
                }
                self.finishInFlight(
                    key: key,
                    id: entryID,
                    result: result,
                    generation: capturedGeneration,
                    cacheTTL: cacheTTL)
            }
            inFlight[key] = InFlightEntry(id: entryID, task: task, waiters: [:])
        }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    cancelWaiter(key: key, id: entryID, waiterID: waiterID)
                    return
                }
                guard var entry = inFlight[key], entry.id == entryID else {
                    if let cachedEntry = cached[key], let allowedAge,
                        cachedEntry.storedAt.duration(to: .now) <= allowedAge
                    {
                        continuation.resume(returning: cachedEntry.value)
                    } else {
                        continuation.resume(throwing: CancellationError())
                    }
                    return
                }
                entry.waiters[waiterID] = continuation
                inFlight[key] = entry
            }
        } onCancel: {
            Task { await self.cancelWaiter(key: key, id: entryID, waiterID: waiterID) }
        }
    }

    package func invalidateAll() {
        generation &+= 1
        cached.removeAll()
    }

    private func finishInFlight(
        key: RequestKey,
        id: UInt64,
        result: Result<[String: HostProcessReader.Facts], any Error>,
        generation capturedGeneration: UInt64,
        cacheTTL: Duration?
    ) {
        guard let entry = inFlight[key], entry.id == id else { return }
        inFlight.removeValue(forKey: key)
        if case .success(let value) = result,
            capturedGeneration == generation,
            let ttl = cacheTTL,
            !value.isEmpty
        {
            store(value, for: key, ttl: ttl)
        }
        for continuation in entry.waiters.values {
            continuation.resume(with: result)
        }
    }

    private func cancelWaiter(key: RequestKey, id: UInt64, waiterID: UUID) {
        guard var entry = inFlight[key], entry.id == id else { return }
        let removed = entry.waiters.removeValue(forKey: waiterID)
        if entry.waiters.isEmpty {
            inFlight.removeValue(forKey: key)
            entry.task.cancel()
        } else {
            inFlight[key] = entry
        }
        removed?.resume(throwing: CancellationError())
    }

    private func store(
        _ value: [String: HostProcessReader.Facts],
        for key: RequestKey,
        ttl: Duration
    ) {
        let now = ContinuousClock.now
        cached[key] = CachedEntry(value: value, storedAt: now, ttl: ttl)
        guard cached.count > Self.maximumCachedEntries else { return }
        cached = cached.filter { _, entry in entry.storedAt.duration(to: now) <= entry.ttl }
        while cached.count > Self.maximumCachedEntries {
            guard let oldestKey = cached.min(by: { $0.value.storedAt < $1.value.storedAt })?.key else {
                break
            }
            cached.removeValue(forKey: oldestKey)
        }
    }
}
