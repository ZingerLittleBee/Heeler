import Foundation
import Observation

/// One exact HTTP(S) target observed during the current Attach.
package struct AttachLink: Identifiable, Equatable {
    package let target: String
    package let url: URL

    package var id: String { target }
    package var host: String { url.host ?? "" }

    package init(target: String, url: URL) {
        self.target = target
        self.url = url
    }
}

@MainActor
@Observable
package final class AttachLinkIndex {
    private enum StreamCommand: Sendable {
        case chunk(Data, generation: UInt64)
        case finish(generation: UInt64)
        case reset(generation: UInt64)
    }

    private static let maximumLinkCount = 20

    private static let maximumFilePathCount = 20

    package private(set) var links: [AttachLink] = []
    package private(set) var filePaths: [String] = []

    @ObservationIgnored private var streamObservedTargets: Set<String> = []
    @ObservationIgnored private var viewportOnlyTargets: Set<String> = []
    @ObservationIgnored private var knownTargets: Set<String> = []
    @ObservationIgnored private var streamGeneration: UInt64 = 0
    @ObservationIgnored private var streamRevision: UInt64 = 0
    @ObservationIgnored private var lastScannedViewportText: String?
    @ObservationIgnored private var lastScannedStreamRevision: UInt64 = 0
    @ObservationIgnored private let streamContinuation: AsyncStream<StreamCommand>.Continuation
    @ObservationIgnored private var pendingStream: AsyncStream<StreamCommand>?

    package init() {
        let (stream, continuation) = AsyncStream.makeStream(of: StreamCommand.self)
        pendingStream = stream
        streamContinuation = continuation
    }

    deinit {
        streamContinuation.finish()
    }

    package func receive(_ data: Data) {
        guard !data.isEmpty else { return }
        startStreamWorkerIfNeeded()
        streamContinuation.yield(.chunk(data, generation: streamGeneration))
    }

    package func receiveViewportText(_ text: String, columns: Int? = nil) {
        guard text != lastScannedViewportText || lastScannedStreamRevision != streamRevision else {
            return
        }
        lastScannedViewportText = text
        lastScannedStreamRevision = streamRevision
        recordFilePaths(TerminalFilePaths.paths(in: text, columns: columns))
        guard Self.mayContainLinkOrOSC(text) else { return }
        var viewportScanner = AttachLinkScanner()
        viewportScanner.receive(text.utf8) { target in
            recordViewportTarget(target)
        }
        viewportScanner.finishOutput { target in
            recordViewportTarget(target)
        }
    }

    private static func mayContainLinkOrOSC(_ text: String) -> Bool {
        let utf8 = text.utf8
        let matched = utf8.withContiguousStorageIfAvailable { buffer -> Bool in
            let count = buffer.count
            var index = 0
            while index < count {
                let byte = buffer[index]
                if byte == 0x1B || byte == 0x9D {
                    return true
                }
                if byte == 0x3A, index + 2 < count, buffer[index + 1] == 0x2F, buffer[index + 2] == 0x2F {
                    return true
                }
                index += 1
            }
            return false
        }
        if let matched {
            return matched
        }
        var previous: UInt8 = 0
        var beforePrevious: UInt8 = 0
        for byte in utf8 {
            if byte == 0x1B || byte == 0x9D {
                return true
            }
            if byte == 0x2F && previous == 0x2F && beforePrevious == 0x3A {
                return true
            }
            beforePrevious = previous
            previous = byte
        }
        return false
    }

    package func finishOutput() {
        guard pendingStream == nil else { return }
        streamContinuation.yield(.finish(generation: streamGeneration))
    }

    package func clear() {
        streamGeneration &+= 1
        streamRevision &+= 1
        lastScannedViewportText = nil
        lastScannedStreamRevision = 0
        if pendingStream == nil {
            streamContinuation.yield(.reset(generation: streamGeneration))
        }
        streamObservedTargets.removeAll(keepingCapacity: false)
        viewportOnlyTargets.removeAll(keepingCapacity: false)
        knownTargets.removeAll(keepingCapacity: false)
        links.removeAll(keepingCapacity: false)
        filePaths.removeAll(keepingCapacity: false)
    }

    private func recordFilePaths(_ found: [String]) {
        var updated = filePaths
        for path in found where !updated.contains(path) {
            updated.removeAll { path.hasPrefix($0) }
            guard !updated.contains(where: { $0.hasPrefix(path) }) else { continue }
            updated.insert(path, at: 0)
        }
        updated = Array(updated.prefix(Self.maximumFilePathCount))
        if updated != filePaths {
            filePaths = updated
        }
    }

    private func startStreamWorkerIfNeeded() {
        guard let stream = pendingStream else { return }
        pendingStream = nil
        let initialGeneration = streamGeneration
        Task.detached(priority: .utility) { [weak self] in
            var scanner = AttachLinkScanner()
            var activeGeneration = initialGeneration
            for await command in stream {
                var batch: [String] = []
                let deliveryGeneration: UInt64
                switch command {
                case .reset(let generation):
                    activeGeneration = generation
                    scanner = AttachLinkScanner()
                    continue
                case .chunk(let data, let generation):
                    guard generation == activeGeneration else { continue }
                    deliveryGeneration = generation
                    scanner.receive(data) { batch.append($0) }
                case .finish(let generation):
                    guard generation == activeGeneration else { continue }
                    deliveryGeneration = generation
                    scanner.finishOutput { batch.append($0) }
                }
                guard !batch.isEmpty else { continue }
                let discovered = batch
                await MainActor.run {
                    self?.applyStreamTargets(discovered, generation: deliveryGeneration)
                }
            }
        }
    }

    private func applyStreamTargets(_ targets: [String], generation: UInt64) {
        guard generation == streamGeneration else { return }
        streamRevision &+= 1
        for target in targets {
            recordStreamTarget(target)
        }
    }

    private func recordStreamTarget(_ target: String) {
        guard let url = TerminalLinkPolicy.url(for: target) else { return }
        removeViewportOnlyPrefixes(of: target)
        guard record(target, url: url) else { return }
        streamObservedTargets.insert(target)
        viewportOnlyTargets.remove(target)
    }

    private func recordViewportTarget(_ target: String) {
        guard let url = TerminalLinkPolicy.url(for: target) else { return }
        guard
            !links.contains(where: {
                $0.target != target && $0.target.hasPrefix(target)
            })
        else {
            return
        }
        removeViewportOnlyPrefixes(of: target)
        guard record(target, url: url, moveExistingToFront: false) else { return }
        if !streamObservedTargets.contains(target) {
            viewportOnlyTargets.insert(target)
        }
    }

    private func removeViewportOnlyPrefixes(of target: String) {
        guard !viewportOnlyTargets.isEmpty else { return }
        let prefixes = viewportOnlyTargets.filter {
            $0 != target && target.hasPrefix($0)
        }
        guard !prefixes.isEmpty else { return }
        links.removeAll { prefixes.contains($0.target) }
        knownTargets.subtract(prefixes)
        viewportOnlyTargets.subtract(prefixes)
    }

    @discardableResult
    private func record(
        _ target: String,
        url: URL,
        moveExistingToFront: Bool = true
    ) -> Bool {
        if links.first?.target == target {
            return true
        }
        let isDistinct = !knownTargets.contains(target)
        if !moveExistingToFront, !isDistinct {
            return true
        }
        let link = AttachLink(target: target, url: url)
        if !isDistinct {
            links.removeAll { $0.target == link.target }
        }
        links.insert(link, at: 0)
        knownTargets.insert(target)
        if links.count > Self.maximumLinkCount {
            let dropped = links[Self.maximumLinkCount...]
            for item in dropped {
                knownTargets.remove(item.target)
                streamObservedTargets.remove(item.target)
                viewportOnlyTargets.remove(item.target)
            }
            links.removeLast(links.count - Self.maximumLinkCount)
        }
        return true
    }
}

private struct AttachLinkScanner: Sendable {
    private enum State: Equatable {
        case text
        case escape
        case escapeSequence
        case csi
        case osc
        case oscEscape
        case stringControl
        case stringControlEscape
    }

    private var state = State.text
    private var plain = PlainAttachLinkScanner()
    private var osc = OSC8Accumulator()
    private var isOSC8LabelActive = false
    private var utf8BytesOwed = 0

    mutating func receive(_ data: Data, record: (String) -> Void) {
        data.withUnsafeBytes { buffer in
            for byte in buffer {
                receive(byte, record: record)
            }
        }
    }

    mutating func receive(_ utf8: String.UTF8View, record: (String) -> Void) {
        let scanned = utf8.withContiguousStorageIfAvailable { buffer -> Bool in
            for byte in buffer {
                receive(byte, record: record)
            }
            return true
        }
        if scanned == nil {
            for byte in utf8 {
                receive(byte, record: record)
            }
        }
    }

    mutating func finishOutput(record: (String) -> Void) {
        if state != .text {
            finishPlainCandidate(record: record)
        } else if !isOSC8LabelActive, let target = plain.finishOutput() {
            record(target)
        }
        state = .text
        osc.reset()
        isOSC8LabelActive = false
        utf8BytesOwed = 0
    }

    private mutating func receive(_ byte: UInt8, record: (String) -> Void) {
        let continuesCharacter = continuesUTF8Character(byte)
        switch state {
        case .text:
            if continuesCharacter {
                receivePrintable(byte, record: record)
            } else {
                receiveText(byte, record: record)
            }

        case .escape:
            receiveAfterEscape(byte, record: record)

        case .escapeSequence:
            if (0x30...0x7E).contains(byte) {
                state = .text
            } else if byte == 0x1B {
                state = .escape
            }

        case .csi:
            if (0x40...0x7E).contains(byte) {
                if byte != 0x6D {
                    finishPlainCandidate(record: record)
                }
                state = .text
            } else if byte == 0x1B {
                finishPlainCandidate(record: record)
                state = .escape
            }

        case .osc:
            if byte == 0x07 || (byte == 0x9C && !continuesCharacter) {
                finishOSC(record: record)
            } else if byte == 0x1B {
                state = .oscEscape
            } else {
                osc.receive(byte)
            }

        case .oscEscape:
            if byte == 0x5C {
                finishOSC(record: record)
            } else {
                osc.invalidate()
                state = byte == 0x1B ? .oscEscape : .osc
            }

        case .stringControl:
            if byte == 0x9C, !continuesCharacter {
                state = .text
            } else if byte == 0x1B {
                state = .stringControlEscape
            }

        case .stringControlEscape:
            state = byte == 0x5C ? .text : .stringControl
        }
    }

    private mutating func receiveText(_ byte: UInt8, record: (String) -> Void) {
        switch byte {
        case 0x1B:
            state = .escape
        case 0x9B:
            state = .csi
        case 0x9D:
            osc.reset()
            state = .osc
        case 0x90, 0x98, 0x9E, 0x9F:
            finishPlainCandidate(record: record)
            state = .stringControl
        case 0x80...0x9F:
            finishPlainCandidate(record: record)
        default:
            receivePrintable(byte, record: record)
        }
    }

    private mutating func receivePrintable(_ byte: UInt8, record: (String) -> Void) {
        guard !isOSC8LabelActive else { return }
        plain.receive(byte, record: record)
    }

    /// Whether `byte` continues the UTF-8 character in progress. A lead byte
    /// starts counting the bytes its character still owes; any other byte
    /// ends the character, so a lone C1 byte stays a control.
    private mutating func continuesUTF8Character(_ byte: UInt8) -> Bool {
        if utf8BytesOwed > 0, (0x80...0xBF).contains(byte) {
            utf8BytesOwed -= 1
            return true
        }
        switch byte {
        case 0xC2...0xDF: utf8BytesOwed = 1
        case 0xE0...0xEF: utf8BytesOwed = 2
        case 0xF0...0xF4: utf8BytesOwed = 3
        default: utf8BytesOwed = 0
        }
        return false
    }

    private mutating func receiveAfterEscape(
        _ byte: UInt8,
        record: (String) -> Void
    ) {
        switch byte {
        case 0x5B:
            state = .csi
        case 0x5D:
            osc.reset()
            state = .osc
        case 0x50, 0x58, 0x5E, 0x5F:
            finishPlainCandidate(record: record)
            state = .stringControl
        case 0x20...0x2F:
            finishPlainCandidate(record: record)
            state = .escapeSequence
        default:
            finishPlainCandidate(record: record)
            state = .text
        }
    }

    private mutating func finishOSC(record: (String) -> Void) {
        defer {
            osc.reset()
            state = .text
        }
        guard let hyperlink = osc.hyperlink else {
            finishPlainCandidate(record: record)
            return
        }

        finishPlainCandidate(record: record)
        switch hyperlink {
        case .close:
            isOSC8LabelActive = false
        case .open(let target):
            isOSC8LabelActive = true
            if let target {
                record(target)
            }
        }
    }

    private mutating func finishPlainCandidate(record: (String) -> Void) {
        guard !isOSC8LabelActive, let target = plain.finishOutput() else { return }
        record(target)
    }
}

private struct OSC8Accumulator: Sendable {
    enum Hyperlink {
        case open(String?)
        case close
    }

    private enum Field: Equatable {
        case command
        case parameters
        case target
        case ignored
    }

    private enum CommandMatch: Equatable {
        case empty
        case matchedEight
        case invalid
    }

    private static let maximumTargetBytes = 32 * 1024

    private var field = Field.command
    private var commandMatch = CommandMatch.empty
    private var target = Data()
    private var isTargetOversized = false

    var hyperlink: Hyperlink? {
        guard field == .target else { return nil }
        guard !target.isEmpty else { return .close }
        guard !isTargetOversized,
            let target = String(data: target, encoding: .utf8)
        else {
            return .open(nil)
        }
        return .open(target)
    }

    mutating func receive(_ byte: UInt8) {
        switch field {
        case .command:
            if byte == 0x3B {
                field = commandMatch == .matchedEight ? .parameters : .ignored
            } else if commandMatch == .empty, byte == 0x38 {
                commandMatch = .matchedEight
            } else {
                commandMatch = .invalid
                field = .ignored
            }

        case .parameters:
            if byte == 0x3B {
                field = .target
            }

        case .target:
            guard !isTargetOversized else { return }
            guard target.count < Self.maximumTargetBytes else {
                target.removeAll(keepingCapacity: false)
                isTargetOversized = true
                return
            }
            target.append(byte)

        case .ignored:
            break
        }
    }

    mutating func invalidate() {
        field = .ignored
        commandMatch = .empty
        target.removeAll(keepingCapacity: false)
        isTargetOversized = false
    }

    mutating func reset() {
        field = .command
        commandMatch = .empty
        target.removeAll(keepingCapacity: true)
        isTargetOversized = false
    }
}

private struct PlainAttachLinkScanner: Sendable {
    private static let maximumTargetBytes = 32 * 1024
    private static let httpsScheme: UInt64 = 0x6874_7470_733A_2F2F
    private static let httpScheme: UInt64 = 0x0068_7474_703A_2F2F
    private static let httpMask: UInt64 = 0x00FF_FFFF_FFFF_FFFF

    private var recentRaw: UInt64 = 0
    private var recentLower: UInt64 = 0
    private var recentCount = 0
    private var candidate: [UInt8] = []
    private var isOversized = false

    mutating func receive(_ data: Data, record: (String) -> Void) {
        data.withUnsafeBytes { buffer in
            for byte in buffer {
                receive(byte, record: record)
            }
        }
    }

    mutating func receive(_ byte: UInt8, record: (String) -> Void) {
        if Self.isBoundary(byte) {
            if let target = finishCandidate() {
                record(target)
            }
            recentRaw = 0
            recentLower = 0
            recentCount = 0
            return
        }

        if !candidate.isEmpty || isOversized {
            appendToCandidate(byte)
            return
        }

        recentRaw = (recentRaw << 8) | UInt64(byte)
        recentLower = (recentLower << 8) | UInt64(Self.lowercasedASCII(byte))
        if recentCount < 8 {
            recentCount += 1
        }
        guard byte == 0x2F else { return }
        let schemeLength: Int
        if recentCount >= 8, recentLower == Self.httpsScheme {
            schemeLength = 8
        } else if recentCount >= 7, (recentLower & Self.httpMask) == Self.httpScheme {
            schemeLength = 7
        } else {
            return
        }
        candidate.removeAll(keepingCapacity: true)
        candidate.reserveCapacity(schemeLength + 32)
        for shift in stride(from: (schemeLength - 1) * 8, through: 0, by: -8) {
            candidate.append(UInt8(truncatingIfNeeded: recentRaw >> shift))
        }
        recentRaw = 0
        recentLower = 0
        recentCount = 0
    }

    mutating func finishOutput() -> String? {
        defer {
            recentRaw = 0
            recentLower = 0
            recentCount = 0
        }
        return finishCandidate()
    }

    private mutating func appendToCandidate(_ byte: UInt8) {
        guard !isOversized else { return }
        guard candidate.count < Self.maximumTargetBytes else {
            candidate.removeAll(keepingCapacity: false)
            isOversized = true
            return
        }
        candidate.append(byte)
    }

    private mutating func finishCandidate() -> String? {
        defer {
            candidate.removeAll(keepingCapacity: true)
            isOversized = false
        }
        guard !isOversized, let text = String(bytes: candidate, encoding: .utf8) else {
            return nil
        }
        let target = Self.removingSurroundingPunctuation(from: text)
        return target.isEmpty ? nil : target
    }

    private static func lowercasedASCII(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
    }

    private static func isTrailingSentencePunctuation(_ character: Character) -> Bool {
        switch character {
        case ".", ",", ";", ":", "!":
            true
        default:
            false
        }
    }

    private static func removingSurroundingPunctuation(from text: String) -> String {
        guard let lastByte = text.utf8.last else { return text }
        switch lastByte {
        case 0x2E, 0x2C, 0x3B, 0x3A, 0x21, 0x29, 0x5D, 0x7D:
            break
        default:
            return text
        }
        var target = text
        var removedCharacter = true
        while removedCharacter, let last = target.last {
            removedCharacter = false
            if isTrailingSentencePunctuation(last) {
                target.removeLast()
                removedCharacter = true
                continue
            }
            for (opening, closing) in [("(", ")"), ("[", "]"), ("{", "}")] {
                guard last == Character(closing) else { continue }
                let openingCount = target.reduce(into: 0) {
                    if $1 == Character(opening) { $0 += 1 }
                }
                let closingCount = target.reduce(into: 0) {
                    if $1 == Character(closing) { $0 += 1 }
                }
                if closingCount > openingCount {
                    target.removeLast()
                    removedCharacter = true
                }
                break
            }
        }
        return target
    }

    private static func isBoundary(_ byte: UInt8) -> Bool {
        byte <= 0x20 || byte == 0x7F
            || byte == 0x22 || byte == 0x27
            || byte == 0x3C || byte == 0x3E
    }
}
