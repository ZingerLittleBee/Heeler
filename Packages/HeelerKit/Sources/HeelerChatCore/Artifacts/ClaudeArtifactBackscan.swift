import Foundation
import HeelerCore

package struct ClaudeArtifactBackscan: Sendable {
    package struct Limits: Sendable, Equatable {
        package var chunkBytes = 256 << 10
        package var bytesPerTick = 1 << 20
        package var totalBudget = 64 << 20
        package var lineCap = 8 << 20
        package var backoff: [TimeInterval] = [2, 4, 8, 16, 30]

        package init() {}
    }

    package struct Status: Equatable, Sendable {
        package var found: [ChatArtifact]
        package var isScanning: Bool
        package var coverageStart: UInt64?
        package var hitBudgetCap: Bool

        package init(found: [ChatArtifact] = [], isScanning: Bool = false, coverageStart: UInt64? = nil, hitBudgetCap: Bool = false) {
            self.found = found
            self.isScanning = isScanning
            self.coverageStart = coverageStart
            self.hitBudgetCap = hitBudgetCap
        }
    }

    private struct RawFrameLink: Decodable {
        var type: String?
        var frameUrl: String?
        var title: String?
        var path: String?
        var timestamp: String?

        private enum CodingKeys: String, CodingKey {
            case type, frameUrl, title, path, timestamp
        }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            type = try? c.decodeIfPresent(String.self, forKey: .type)
            frameUrl = try? c.decodeIfPresent(String.self, forKey: .frameUrl)
            title = try? c.decodeIfPresent(String.self, forKey: .title)
            path = try? c.decodeIfPresent(String.self, forKey: .path)
            timestamp = try? c.decodeIfPresent(String.self, forKey: .timestamp)
        }
    }

    private static let frameLinkMarker = Data("\"frame-link\"".utf8)

    private var trackedPath: String?
    private var end: UInt64 = 0
    private var spent = 0
    private var pending = Data()
    private var skipping = false
    private var foundByURL: [String: ChatArtifact] = [:]
    private var isActive = false
    private var isFinished = false
    private var hitBudgetCap = false
    private var isHalted = false
    private var failures = 0
    private var nextLook: Date?

    package init() {}

    package var currentStatus: Status {
        Status(
            found: Array(foundByURL.values),
            isScanning: isActive && !isFinished && !isHalted,
            coverageStart: trackedPath != nil ? end : nil,
            hitBudgetCap: hitBudgetCap)
    }

    package mutating func reset() {
        trackedPath = nil
        end = 0
        spent = 0
        pending = Data()
        skipping = false
        foundByURL = [:]
        isActive = false
        isFinished = false
        hitBudgetCap = false
        isHalted = false
        failures = 0
        nextLook = nil
    }

    package mutating func poll(
        path: String,
        windowStart: UInt64,
        expectedCount: Int?,
        knownFrameURLs: Set<String>,
        priorCoverageStart: UInt64?,
        forceRefresh: Bool,
        files: ChatHostFiles,
        limits: Limits = Limits(),
        at date: Date,
        isCancellation: (any Error) -> Bool
    ) async -> Status {
        guard let expectedCount, expectedCount > 0, windowStart > 0 else {
            if trackedPath != path {
                reset()
            } else {
                isActive = false
            }
            return currentStatus
        }

        if trackedPath != path {
            reset()
            trackedPath = path
            end = min(windowStart, priorCoverageStart ?? windowStart)
        } else if end > windowStart {
            end = windowStart
            pending = Data()
            skipping = false
        }

        if forceRefresh {
            isHalted = false
            failures = 0
            nextLook = nil
        }

        let resolvedURLs = knownFrameURLs.union(foundByURL.keys)
        if resolvedURLs.count >= expectedCount || end == 0 {
            isActive = false
            isFinished = true
            return currentStatus
        }

        if isHalted || spent >= limits.totalBudget {
            isActive = false
            hitBudgetCap = spent >= limits.totalBudget && end > 0 && resolvedURLs.count < expectedCount
            return currentStatus
        }

        if !forceRefresh, let nextLook, date < nextLook {
            isActive = true
            return currentStatus
        }

        isActive = true
        isFinished = false
        let safeFiles = files.finishingEachRequest
        var bytesThisTick = 0
        var resolved = resolvedURLs

        do {
            while end > 0,
                spent < limits.totalBudget,
                bytesThisTick < limits.bytesPerTick,
                resolved.count < expectedCount
            {
                let remainingBudget = limits.totalBudget - spent
                let remainingTick = limits.bytesPerTick - bytesThisTick
                let wanted = UInt64(min(limits.chunkBytes, min(remainingBudget, remainingTick)))
                guard wanted > 0 else { break }
                let start = end > wanted ? end - wanted : 0
                let length = Int(end - start)
                let slice = try await safeFiles.read(RemoteFileRange(path: path, offset: start, maxBytes: length))
                guard slice.data.count == length else {
                    isActive = false
                    isFinished = true
                    return currentStatus
                }
                consume(slice.data, at: start, lineCap: limits.lineCap, expectedCount: expectedCount, resolved: &resolved)
                bytesThisTick += length
            }
            failures = 0
            nextLook = nil
            if resolved.count >= expectedCount || end == 0 {
                isActive = false
                isFinished = true
                hitBudgetCap = false
            } else if spent >= limits.totalBudget {
                isActive = false
                isFinished = true
                hitBudgetCap = true
            }
        } catch {
            if isCancellation(error) {
                return currentStatus
            }
            let mapped = HostFilesFailure(error)
            switch mapped {
            case .unavailable, .denied:
                isHalted = true
                isActive = false
                nextLook = nil
            default:
                let delay = limits.backoff.isEmpty ? 0 : limits.backoff[min(failures, limits.backoff.count - 1)]
                failures += 1
                nextLook = date.addingTimeInterval(delay)
            }
        }

        return currentStatus
    }

    private mutating func consume(
        _ chunk: Data,
        at start: UInt64,
        lineCap: Int,
        expectedCount: Int,
        resolved: inout Set<String>
    ) {
        end = start
        spent += chunk.count
        let data: Data
        if skipping {
            guard let newline = chunk.lastIndex(of: 0x0A) else { return }
            data = Data(chunk[chunk.startIndex...newline])
            skipping = false
        } else {
            data = Data(chunk) + pending
        }
        pending = Data()
        var cursor = data.count
        while cursor > 0, resolved.count < expectedCount {
            let newline = cursor - 1
            guard let previous = data[..<newline].lastIndex(of: 0x0A) else { break }
            feed(data[(previous + 1)..<newline], offset: start + UInt64(previous + 1), resolved: &resolved)
            cursor = previous + 1
        }
        guard resolved.count < expectedCount, cursor > 0 else { return }
        if start == 0 {
            feed(data[..<(cursor - 1)], offset: 0, resolved: &resolved)
        } else if cursor > lineCap {
            skipping = true
        } else {
            pending = Data(data[..<cursor])
        }
    }

    private mutating func feed(_ line: Data.SubSequence, offset: UInt64, resolved: inout Set<String>) {
        guard line.range(of: Self.frameLinkMarker) != nil else { return }
        let bytes = Data(line)
        guard let raw = try? JSONDecoder().decode(RawFrameLink.self, from: bytes),
            raw.type == "frame-link",
            let urlString = raw.frameUrl,
            let url = TerminalLinkPolicy.url(for: urlString)
        else { return }

        let key = url.absoluteString
        resolved.insert(key)
        if let existing = foundByURL[key], let existingOffset = existing.sourceOffset, existingOffset >= offset {
            return
        }
        let validSourcePath = raw.path.flatMap { RemoteFilePath.isAcceptable($0) ? $0 : nil }
        let cleanTitle = raw.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (cleanTitle?.isEmpty == false ? cleanTitle : nil) ?? url.host ?? String(localized: "Published Page")
        let subtitle = validSourcePath.map(RemoteHostPath.lastComponent(of:)) ?? url.host
        foundByURL[key] = ChatArtifact(
            id: ChatArtifact.webURLID(for: url),
            title: title,
            subtitle: subtitle,
            kind: .page,
            target: .webURL(url: url, sourcePath: validSourcePath),
            source: .transcript,
            sourceOffset: offset,
            updatedAt: ClaudeTranscriptProjection.date(raw.timestamp),
            displayPath: validSourcePath)
    }
}
