import Foundation

@MainActor
package protocol TerminalByteSink: AnyObject {
    func receive(_ data: Data)
    func receiveTracked(_ data: Data)
    func adoptModes(_ modes: TerminalModeSource)
    func setBacklogHandler(_ handler: (@MainActor @Sendable (Bool) -> Void)?)
}

package extension TerminalByteSink {
    func receiveTracked(_ data: Data) {
        receive(data)
    }

    func adoptModes(_ modes: TerminalModeSource) {}

    func setBacklogHandler(_ handler: (@MainActor @Sendable (Bool) -> Void)?) {}
}

@MainActor
package final class TerminalModeSource {
    package init() {}

    package private(set) var tracker = TerminalModeTracker()
    package var onScrollModesChange: (() -> Void)?
    package var onReset: (() -> Void)?

    package func receive(_ data: Data) {
        change { $0.receive(data) }
    }

    package func reset() {
        onReset?()
        change { $0 = TerminalModeTracker() }
    }

    private func change(_ update: (inout TerminalModeTracker) -> Void) {
        let wasAlternateScreen = tracker.isAlternateScreen
        let didTrackMouse = tracker.tracksMouse
        update(&tracker)
        if tracker.isAlternateScreen != wasAlternateScreen
            || tracker.tracksMouse != didTrackMouse
        {
            onScrollModesChange?()
        }
    }
}

@MainActor
package final class TerminalByteFeed {
    package static let maximumBufferedBytes = 512 * 1_024
    package static let coalesceInterval: Duration = .milliseconds(6)
    package static let coalesceByteLimit = 64 * 1_024

    private struct ConsumedEntry {
        let bytes: Int
        let callback: @MainActor (Int) -> Void
    }

    package let modes = TerminalModeSource()
    private weak var sink: (any TerminalByteSink)?
    private var hasAttached = false
    private var buffered: [(data: Data, consumed: (@MainActor (Int) -> Void)?)] = []
    private var bufferedByteCount = 0
    private var isBurstWindowOpen = false
    private var burstWindowTask: Task<Void, Never>?
    private var coalescedData = Data()
    private var coalescedConsumed: [ConsumedEntry] = []
    private var isSinkBacklogged = false
    private var deferredConsumed: [ConsumedEntry] = []
    package private(set) var displayFacts: TerminalDisplayFacts?
    package var onDisplayFactsChange: ((TerminalDisplayFacts) -> Void)?

    package init() {
        modes.onReset = { [weak self] in
            self?.handleModesReset()
        }
    }

    package func attach(_ sink: any TerminalByteSink) {
        if let previous = self.sink, previous !== sink {
            previous.setBacklogHandler(nil)
        }
        self.sink = sink
        hasAttached = true
        isSinkBacklogged = false
        sink.adoptModes(modes)
        sink.setBacklogHandler { [weak self, weak sink] backlogged in
            guard let self else { return }
            if let sink {
                guard self.sink === sink else { return }
                self.handleBacklogChange(backlogged)
            } else if !backlogged {
                self.handleSinkDeallocated()
            }
        }
        flushDeferredConsumed()
        if !coalescedData.isEmpty {
            flushCoalesced(to: sink)
        }
        let pending = buffered
        buffered.removeAll(keepingCapacity: true)
        bufferedByteCount = 0
        if pending.count == 1, let entry = pending.first {
            let entries = entry.consumed.map { [ConsumedEntry(bytes: entry.data.count, callback: $0)] } ?? []
            deliverToSink(sink, data: entry.data, consumedEntries: entries)
        } else if !pending.isEmpty {
            var merged = Data()
            merged.reserveCapacity(pending.reduce(0) { $0 + $1.data.count })
            var entries: [ConsumedEntry] = []
            entries.reserveCapacity(pending.count)
            for entry in pending {
                merged.append(entry.data)
                if let consumed = entry.consumed {
                    entries.append(ConsumedEntry(bytes: entry.data.count, callback: consumed))
                }
            }
            deliverToSink(sink, data: merged, consumedEntries: entries)
        }
    }

    package func updateDisplayFacts(_ change: (inout TerminalDisplayFacts) -> Void) {
        var facts = displayFacts ?? TerminalDisplayFacts()
        change(&facts)
        guard facts != displayFacts else { return }
        displayFacts = facts
        onDisplayFactsChange?(facts)
    }

    package func isAttached(to candidate: any TerminalByteSink) -> Bool {
        sink === candidate
    }

    package func write(_ data: Data, consumed: (@MainActor (Int) -> Void)? = nil) {
        guard !data.isEmpty else { return }
        modes.receive(data)
        if let sink {
            if !isBurstWindowOpen && coalescedData.isEmpty && !isSinkBacklogged {
                let entries = consumed.map { [ConsumedEntry(bytes: data.count, callback: $0)] } ?? []
                deliverToSink(sink, data: data, consumedEntries: entries)
                openBurstWindow()
                return
            }
            coalescedData.append(data)
            if let consumed {
                coalescedConsumed.append(ConsumedEntry(bytes: data.count, callback: consumed))
            }
            if coalescedData.count >= Self.coalesceByteLimit && !isSinkBacklogged {
                flushCoalesced(to: sink)
                openBurstWindow()
            } else if burstWindowTask == nil {
                openBurstWindow()
            }
            return
        }
        guard !hasAttached else {
            isSinkBacklogged = false
            discardCoalescedAndReleaseCredit()
            flushDeferredConsumed()
            consumed?(data.count)
            return
        }
        if data.count >= Self.maximumBufferedBytes {
            for entry in buffered {
                entry.consumed?(entry.data.count)
            }
            buffered.removeAll(keepingCapacity: true)
            bufferedByteCount = 0
            let excess = data.count - Self.maximumBufferedBytes
            if excess > 0 {
                consumed?(excess)
                let kept = Data(data.suffix(Self.maximumBufferedBytes))
                buffered.append((kept, consumed))
                bufferedByteCount = kept.count
            } else {
                buffered.append((data, consumed))
                bufferedByteCount = data.count
            }
            return
        }
        buffered.append((data, consumed))
        bufferedByteCount += data.count
        var dropCount = 0
        while bufferedByteCount > Self.maximumBufferedBytes, dropCount < buffered.count - 1 {
            let entry = buffered[dropCount]
            bufferedByteCount -= entry.data.count
            entry.consumed?(entry.data.count)
            dropCount += 1
        }
        if dropCount > 0 {
            buffered.removeFirst(dropCount)
        }
    }

    private func openBurstWindow() {
        isBurstWindowOpen = true
        burstWindowTask?.cancel()
        burstWindowTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.coalesceInterval)
            guard !Task.isCancelled else { return }
            self?.finishBurstWindow()
        }
    }

    private func finishBurstWindow() {
        burstWindowTask = nil
        if let sink {
            if !coalescedData.isEmpty {
                flushCoalesced(to: sink)
            }
        } else {
            isSinkBacklogged = false
            discardCoalescedAndReleaseCredit()
            flushDeferredConsumed()
        }
        isBurstWindowOpen = false
    }

    private func flushCoalesced(to sink: any TerminalByteSink) {
        let batch = coalescedData
        let entries = coalescedConsumed
        coalescedData = Data()
        coalescedConsumed.removeAll(keepingCapacity: true)
        guard !batch.isEmpty else {
            releaseOrDeferConsumed(entries)
            return
        }
        deliverToSink(sink, data: batch, consumedEntries: entries)
    }

    private func discardCoalescedAndReleaseCredit() {
        let entries = coalescedConsumed
        coalescedData = Data()
        coalescedConsumed.removeAll(keepingCapacity: true)
        for entry in entries where entry.bytes > 0 {
            entry.callback(entry.bytes)
        }
    }

    private func deliverToSink(
        _ sink: any TerminalByteSink,
        data: Data,
        consumedEntries: [ConsumedEntry]
    ) {
        sink.receiveTracked(data)
        releaseOrDeferConsumed(consumedEntries)
    }

    private func releaseOrDeferConsumed(_ entries: [ConsumedEntry]) {
        guard !entries.isEmpty else { return }
        if isSinkBacklogged {
            deferredConsumed.append(contentsOf: entries)
        } else {
            flushDeferredConsumed()
            for entry in entries where entry.bytes > 0 {
                entry.callback(entry.bytes)
            }
        }
    }

    private func flushDeferredConsumed() {
        guard !deferredConsumed.isEmpty else { return }
        let entries = deferredConsumed
        deferredConsumed.removeAll(keepingCapacity: true)
        for entry in entries where entry.bytes > 0 {
            entry.callback(entry.bytes)
        }
    }

    private func handleBacklogChange(_ backlogged: Bool) {
        isSinkBacklogged = backlogged
        if !backlogged {
            flushDeferredConsumed()
            if let sink, coalescedData.count >= Self.coalesceByteLimit {
                flushCoalesced(to: sink)
            }
        }
    }

    private func handleSinkDeallocated() {
        guard sink == nil else { return }
        burstWindowTask?.cancel()
        burstWindowTask = nil
        isBurstWindowOpen = false
        isSinkBacklogged = false
        discardCoalescedAndReleaseCredit()
        flushDeferredConsumed()
    }

    private func handleModesReset() {
        burstWindowTask?.cancel()
        burstWindowTask = nil
        isBurstWindowOpen = false
        if let sink, !coalescedData.isEmpty {
            flushCoalesced(to: sink)
        } else {
            discardCoalescedAndReleaseCredit()
        }
        isSinkBacklogged = false
        flushDeferredConsumed()
    }
}
