import Foundation
import HeelerCore

package struct AgySideQuestionFollower: Sendable {
    package static let stuckInterval: TimeInterval = AgySwarmParser.stuckInterval

    package struct Limits: Sendable, Equatable {
        package var journalFollower = WorkflowJournalFollower.Limits(
            lineCap: 256 << 10, prefixCap: 16 << 10, maximumBytes: 16 << 20)
        package var annotationMaxBytes = AgyAnnotation.maximumAnnotationBytes
        package var itemBudget = 64 << 10
        package var callBudget = 256 << 10
        package var itemsPerCall = 4
        package var inactiveAnnotationInterval: TimeInterval = 10
        package var unchangedAnnotationInterval: TimeInterval = 2
        package var unchangedSideFileInterval: TimeInterval = 2
        package var backoff: [TimeInterval] = [2, 4, 8, 16, 30]

        package init(
            journalFollower: WorkflowJournalFollower.Limits = WorkflowJournalFollower.Limits(
                lineCap: 256 << 10, prefixCap: 16 << 10, maximumBytes: 16 << 20),
            annotationMaxBytes: Int = AgyAnnotation.maximumAnnotationBytes,
            itemBudget: Int = 64 << 10,
            callBudget: Int = 256 << 10,
            itemsPerCall: Int = 4,
            inactiveAnnotationInterval: TimeInterval = 10,
            unchangedAnnotationInterval: TimeInterval = 2,
            unchangedSideFileInterval: TimeInterval = 2,
            backoff: [TimeInterval] = [2, 4, 8, 16, 30]
        ) {
            self.journalFollower = journalFollower
            self.annotationMaxBytes = annotationMaxBytes
            self.itemBudget = itemBudget
            self.callBudget = callBudget
            self.itemsPerCall = itemsPerCall
            self.inactiveAnnotationInterval = inactiveAnnotationInterval
            self.unchangedAnnotationInterval = unchangedAnnotationInterval
            self.unchangedSideFileInterval = unchangedSideFileInterval
            self.backoff = backoff
        }
    }

    private struct StatFingerprint: Equatable, Sendable {
        var path: String
        var size: UInt64?
        var modificationTime: UInt32?
    }

    private enum ThreadFollower: Sendable {
        case compact(WorkflowJournalFollower)
        case full(TranscriptFollower)

        var modificationTime: UInt32? {
            switch self {
            case .compact(let follower): follower.modificationTime
            case .full(let follower): follower.modificationTime
            }
        }

        var isCaughtUp: Bool {
            switch self {
            case .compact(let follower): follower.isCaughtUp
            case .full(let follower): !follower.hasUnreadRecords
            }
        }
    }

    private struct Summary: Sendable {
        private var seenSteps: Set<Int> = []
        private var lineCount = 0
        private var highestStepIndex = -1
        private var firstPromptStepIndex: Int?
        private(set) var isTurnEnded = false
        private(set) var firstPromptTitle: String?
        private(set) var latestPreview: String?
        private(set) var question: String?
        private(set) var latestReply: String?
        private(set) var latestError: String?
        private(set) var lastStepDate: Date?
        var modificationDate: Date?

        var hasSteps: Bool { lineCount > 0 }

        var lastActivityAt: Date? {
            switch (lastStepDate, modificationDate) {
            case (let step?, let mtime?): max(step, mtime)
            case (let step?, nil): step
            case (nil, let mtime?): mtime
            case (nil, nil): nil
            }
        }

        mutating func apply(_ lines: [ChatLine]) {
            for line in lines {
                guard let step = AgyStep.decode(line) else { continue }
                if let index = step.stepIndex {
                    if step.rewindsEarlierSteps, highestStepIndex >= 0, index <= highestStepIndex {
                        let dropped = seenSteps.filter { $0 >= index }.count
                        seenSteps = seenSteps.filter { $0 < index }
                        lineCount = max(0, lineCount - dropped)
                        highestStepIndex = index
                        isTurnEnded = false
                        latestPreview = nil
                        latestReply = nil
                        latestError = nil
                        if let firstPromptStepIndex, firstPromptStepIndex >= index {
                            self.firstPromptStepIndex = nil
                            firstPromptTitle = nil
                            question = nil
                        }
                    }
                    guard seenSteps.insert(index).inserted else { continue }
                    highestStepIndex = max(highestStepIndex, index)
                }
                lineCount += 1
                if let createdAt = step.createdAt {
                    lastStepDate = lastStepDate.map { max($0, createdAt) } ?? createdAt
                }
                switch step.kind {
                case .userInput:
                    isTurnEnded = false
                    latestReply = nil
                    latestError = nil
                    if let text = step.request?.text {
                        if firstPromptTitle == nil, let title = Self.firstLine(text, maxLength: 80) {
                            firstPromptTitle = title
                            firstPromptStepIndex = step.stepIndex
                            question = Self.capped(text, maxLength: Self.questionCap)
                        }
                        if latestPreview == nil, let preview = Self.oneLine(text, maxLength: 140) {
                            latestPreview = preview
                        }
                    }
                case .plannerResponse:
                    if step.isPlannerError {
                        isTurnEnded = true
                        latestReply = nil
                        if let content = step.content, let preview = Self.oneLine(content, maxLength: 140) {
                            latestPreview = preview
                        } else if let err = step.trimmedError, let preview = Self.oneLine(err, maxLength: 140) {
                            latestPreview = preview
                        }
                        if let content = Self.reply(step.content) {
                            latestReply = content
                        } else if let err = step.trimmedError {
                            latestError = Self.capped(err, maxLength: Self.questionCap)
                        }
                    } else {
                        isTurnEnded = step.calls.isEmpty
                        if let content = step.content, let preview = Self.oneLine(content, maxLength: 140) {
                            latestPreview = preview
                        }
                        latestReply = step.calls.isEmpty ? Self.reply(step.content) : nil
                        latestError = nil
                    }
                case .errorMessage:
                    isTurnEnded = true
                    latestReply = nil
                    if let err = step.trimmedError, let preview = Self.oneLine(err, maxLength: 140) {
                        latestPreview = preview
                    }
                    if let err = step.trimmedError {
                        latestError = Self.capped(err, maxLength: Self.questionCap)
                    }
                case .toolResult:
                    isTurnEnded = false
                    latestError = nil
                case .systemMessage, .checkpoint, .ephemeral, .unknown:
                    break
                }
            }
        }

        private static let questionCap = ChatSideQuestionRules.recordedQuestionCap
        private static let replyCap = 32000

        private static func reply(_ content: String?) -> String? {
            guard let content else { return nil }
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return capped(trimmed, maxLength: replyCap)
        }

        private static func capped(_ text: String, maxLength: Int) -> String {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count > maxLength else { return trimmed }
            return String(trimmed.prefix(maxLength - 1)) + "…"
        }

        private static func firstLine(_ text: String, maxLength: Int) -> String? {
            for line in text.split(whereSeparator: \.isNewline) {
                if let cleaned = oneLine(String(line), maxLength: maxLength) {
                    return cleaned
                }
            }
            return nil
        }

        private static func oneLine(_ text: String, maxLength: Int) -> String? {
            let cleaned = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !cleaned.isEmpty else { return nil }
            guard cleaned.count > maxLength else { return cleaned }
            return String(cleaned.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
        }
    }

    private struct FollowedThread: Sendable {
        let id: String
        let compactPath: String
        var fullPath: String?
        var follower: ThreadFollower
        var summary = Summary()
        var lastLook = 0
        var failures = 0
        var emptyCaughtUpPolls = 0
        var nextLook: Date?
        var isUnreadable = false
        var hasCaughtUpOnce = false
    }

    private var trackedRoot: String?
    private var trackedParentID: String?
    private var lastParentOffset: UInt64?
    private var annotation: AgyAnnotation?
    private var settledAnnotationStat: StatFingerprint?
    private var annotationFailures = 0
    private var nextAnnotationLook: Date?
    private var threads: [String: FollowedThread] = [:]
    private var pollCount = 0
    private var lastPollDate: Date?

    package init() {}

    package mutating func wake() {
        if annotationFailures == 0 {
            nextAnnotationLook = nil
        }
        settledAnnotationStat = nil
        for id in threads.keys where threads[id]?.failures == 0 {
            threads[id]?.nextLook = nil
        }
    }

    package mutating func reset() {
        trackedRoot = nil
        trackedParentID = nil
        lastParentOffset = nil
        annotation = nil
        settledAnnotationStat = nil
        annotationFailures = 0
        nextAnnotationLook = nil
        threads = [:]
        pollCount = 0
        lastPollDate = nil
    }

    package mutating func poll(
        root: String,
        parentID rawParentID: String,
        parentOffset: UInt64,
        files: ChatHostFiles,
        limits: Limits = Limits(),
        expectingActivity: Bool = false,
        at date: Date,
        isCancellation: (any Error) -> Bool
    ) async -> AgySideQuestionSnapshot? {
        var limits = limits
        if expectingActivity {
            limits.inactiveAnnotationInterval = min(
                limits.inactiveAnnotationInterval, limits.unchangedAnnotationInterval)
        }
        guard let parentID = ConversationReference.canonicalUUID(rawParentID) else {
            reset()
            return nil
        }
        if trackedRoot != root || trackedParentID != parentID {
            reset()
            trackedRoot = root
            trackedParentID = parentID
        }
        let parentGrew = lastParentOffset.map { parentOffset != $0 } ?? false
        lastParentOffset = parentOffset
        if parentGrew, annotationFailures == 0 {
            nextAnnotationLook = nil
        }

        let annotationPath = Self.annotationPath(in: root, id: parentID)
        guard RemoteFilePath.isAcceptable(root), RemoteFilePath.isAcceptable(annotationPath) else {
            return snapshot(isLive: true, at: date)
        }

        let clockAdvanced = lastPollDate.map { date > $0 } ?? false
        lastPollDate = date
        pollCount += 1

        if nextAnnotationLook.map({ date >= $0 }) ?? true {
            let ok = await pollAnnotation(
                atPath: annotationPath, clockAdvanced: clockAdvanced,
                files: files, limits: limits, at: date, isCancellation: isCancellation)
            if !ok { return snapshot(isLive: true, at: date) }
        }

        guard let annotation, !annotation.sideQuestionCascadeIDs.isEmpty else {
            threads = [:]
            return nil
        }

        syncThreads(activeIDs: annotation.sideQuestionCascadeIDs, in: root, limits: limits)

        let dueThreads = threads
            .filter { _, followed in
                !followed.isUnreadable && (followed.nextLook.map { date >= $0 } ?? true)
            }
            .sorted { lhs, rhs in
                if lhs.value.lastLook != rhs.value.lastLook {
                    return lhs.value.lastLook < rhs.value.lastLook
                }
                return lhs.key < rhs.key
            }
            .prefix(limits.itemsPerCall)

        var budget = limits.callBudget
        for (id, var followed) in dueThreads where budget > 0 {
            followed.lastLook = pollCount
            do {
                var wasUnchanged = false
                switch followed.follower {
                case .compact(var compact):
                    let before = compact.readOffset
                    let change = try await compact.poll(files, budget: min(budget, limits.itemBudget))
                    let consumed = compact.readOffset >= before ? compact.readOffset - before : compact.readOffset
                    budget -= Int(min(UInt64(budget), consumed))
                    followed.follower = .compact(compact)
                    switch change {
                    case .unchanged:
                        wasUnchanged = true
                    case .appended(let lines):
                        followed.summary.apply(lines)
                    case .restarted(let lines):
                        followed.summary = Summary()
                        followed.summary.apply(lines)
                    case .missing:
                        var openedFull = false
                        if let fullPath = followed.fullPath, budget > 0 {
                            var full = TranscriptFollower(
                                path: fullPath, limits: Self.fullFollowerLimits(from: limits))
                            do {
                                if let lines = try await full.open(files) {
                                    let readBytes = full.windowStart.map {
                                        full.readOffset >= $0 ? full.readOffset - $0 : 0
                                    } ?? min(full.readOffset, UInt64(full.limits.tailWindow))
                                    budget -= Int(min(UInt64(budget), readBytes))
                                    followed.follower = .full(full)
                                    followed.summary = Summary()
                                    followed.summary.apply(lines)
                                    followed.hasCaughtUpOnce = false
                                    followed.emptyCaughtUpPolls = 0
                                    wasUnchanged = lines.isEmpty
                                    openedFull = true
                                }
                            } catch {
                                if isCancellation(error) { return snapshot(isLive: true, at: date) }
                            }
                        }
                        if !openedFull {
                            followed.emptyCaughtUpPolls = 0
                            Self.backOff(
                                failures: &followed.failures, nextLook: &followed.nextLook,
                                delays: limits.backoff, at: date)
                            threads[id] = followed
                            continue
                        }
                    case .tooLarge:
                        followed.isUnreadable = true
                    }
                case .full(var full):
                    var compact = WorkflowJournalFollower(path: followed.compactPath, limits: limits.journalFollower)
                    let compactChange = try await compact.poll(files, budget: min(budget, limits.itemBudget))
                    budget -= Int(min(UInt64(budget), compact.readOffset))
                    switch compactChange {
                    case .appended(let lines), .restarted(let lines):
                        followed.follower = .compact(compact)
                        followed.hasCaughtUpOnce = false
                        followed.emptyCaughtUpPolls = 0
                        followed.summary = Summary()
                        followed.summary.apply(lines)
                    case .tooLarge:
                        followed.follower = .compact(compact)
                        followed.hasCaughtUpOnce = false
                        followed.emptyCaughtUpPolls = 0
                        followed.isUnreadable = true
                    case .missing, .unchanged:
                        let before = full.readOffset
                        do {
                            let fullChange = try await full.poll(files)
                            let consumed = full.readOffset >= before
                                ? full.readOffset - before
                                : UInt64(full.limits.tailWindow)
                            budget -= Int(min(UInt64(budget), consumed))
                            switch fullChange {
                            case .unchanged:
                                followed.follower = .full(full)
                                wasUnchanged = true
                            case .appended(let lines):
                                followed.follower = .full(full)
                                followed.summary.apply(lines)
                            case .reset(let lines, _), .skippedAhead(let lines):
                                followed.follower = .full(full)
                                followed.summary = Summary()
                                followed.summary.apply(lines)
                            case .missing:
                                followed.follower = .compact(
                                    WorkflowJournalFollower(
                                        path: followed.compactPath, limits: limits.journalFollower))
                                followed.emptyCaughtUpPolls = 0
                                Self.backOff(
                                    failures: &followed.failures, nextLook: &followed.nextLook,
                                    delays: limits.backoff, at: date)
                                threads[id] = followed
                                continue
                            }
                        } catch {
                            if isCancellation(error) { return snapshot(isLive: true, at: date) }
                            followed.follower = .compact(
                                WorkflowJournalFollower(
                                    path: followed.compactPath, limits: limits.journalFollower))
                            followed.emptyCaughtUpPolls = 0
                            Self.backOff(
                                failures: &followed.failures, nextLook: &followed.nextLook,
                                delays: limits.backoff, at: date)
                            threads[id] = followed
                            continue
                        }
                    }
                }
                followed.failures = 0
                if wasUnchanged, followed.follower.isCaughtUp, !followed.summary.hasSteps {
                    followed.emptyCaughtUpPolls += 1
                } else {
                    followed.emptyCaughtUpPolls = 0
                }
                if wasUnchanged, followed.hasCaughtUpOnce, clockAdvanced {
                    followed.nextLook = date.addingTimeInterval(limits.unchangedSideFileInterval)
                } else {
                    followed.nextLook = nil
                }
                followed.summary.modificationDate = followed.follower.modificationTime.map {
                    Date(timeIntervalSince1970: TimeInterval($0))
                }
                if followed.follower.isCaughtUp {
                    followed.hasCaughtUpOnce = true
                }
            } catch {
                if isCancellation(error) { return snapshot(isLive: true, at: date) }
                if case .hostFileUnreadable? = error as? TransportError {
                    followed.isUnreadable = true
                } else {
                    followed.emptyCaughtUpPolls = 0
                    Self.backOff(
                        failures: &followed.failures, nextLook: &followed.nextLook,
                        delays: limits.backoff, at: date)
                }
            }
            threads[id] = followed
        }

        return snapshot(isLive: true, at: date)
    }

    package func snapshot(isLive: Bool, at date: Date) -> AgySideQuestionSnapshot? {
        guard let annotation, !annotation.sideQuestionCascadeIDs.isEmpty else { return nil }
        let items = annotation.sideQuestionCascadeIDs.map { id -> AgySideQuestionSnapshot.Item in
            let followed = threads[id]
            let title = annotation.sideQuestionTitles[id]
                ?? followed?.summary.firstPromptTitle
                ?? String(localized: "Side Question")
            var status: AgySideQuestionSnapshot.Status
            if !isLive {
                status = .idle
            } else if let followed {
                if followed.isUnreadable {
                    status = .idle
                } else if followed.summary.hasSteps {
                    status = followed.summary.isTurnEnded ? .idle : .working
                } else {
                    status = followed.failures >= 3 || followed.emptyCaughtUpPolls >= 3 ? .idle : .working
                }
            } else {
                status = .idle
            }
            if status == .working,
                let lastActivityAt = followed?.summary.lastActivityAt,
                date.timeIntervalSince(lastActivityAt) > Self.stuckInterval
            {
                status = .idle
            }
            let summary = followed?.summary
            let isEnded = summary?.isTurnEnded == true
            return AgySideQuestionSnapshot.Item(
                id: id,
                title: title,
                status: status,
                previewText: summary?.latestPreview,
                lastActivityAt: summary?.lastActivityAt,
                question: summary?.question,
                answer: isEnded ? summary?.latestReply : nil,
                failure: isEnded && summary?.latestReply == nil ? summary?.latestError : nil)
        }
        return AgySideQuestionSnapshot(items: items, isLive: isLive)
    }

    package static func annotationPath(in root: String, id: String) -> String {
        RemoteFilePath.join(root, "annotations", "\(id).pbtxt")
    }

    private mutating func pollAnnotation(
        atPath path: String,
        clockAdvanced: Bool,
        files: ChatHostFiles,
        limits: Limits,
        at date: Date,
        isCancellation: (any Error) -> Bool
    ) async -> Bool {
        do {
            guard let status = try await files.status(path) else {
                annotationFailures = 0
                annotation = nil
                settledAnnotationStat = nil
                threads = [:]
                nextAnnotationLook = date.addingTimeInterval(limits.inactiveAnnotationInterval)
                return true
            }
            annotationFailures = 0
            let currentStat = StatFingerprint(
                path: path, size: status.size, modificationTime: status.modificationTime)
            let hasActive = annotation.map { !$0.sideQuestionCascadeIDs.isEmpty } ?? false
            let interval = hasActive ? limits.unchangedAnnotationInterval : limits.inactiveAnnotationInterval

            if settledAnnotationStat == currentStat {
                if clockAdvanced {
                    nextAnnotationLook = date.addingTimeInterval(interval)
                }
                return true
            }
            if let size = status.size, size > UInt64(limits.annotationMaxBytes) {
                annotation = nil
                threads = [:]
                settledAnnotationStat = Self.isStatSettled(status, at: date) ? currentStat : nil
                nextAnnotationLook = date.addingTimeInterval(limits.inactiveAnnotationInterval)
                return true
            }
            let slice = try await files.read(
                RemoteFileRange(path: path, offset: 0, maxBytes: limits.annotationMaxBytes + 1))
            guard let length = slice.length else {
                annotation = nil
                threads = [:]
                settledAnnotationStat = nil
                nextAnnotationLook = date.addingTimeInterval(limits.inactiveAnnotationInterval)
                return true
            }
            if length > UInt64(limits.annotationMaxBytes) {
                annotation = nil
                threads = [:]
                settledAnnotationStat = Self.isStatSettled(status, at: date) ? currentStat : nil
                nextAnnotationLook = date.addingTimeInterval(limits.inactiveAnnotationInterval)
                return true
            }
            guard UInt64(slice.data.count) == length else {
                throw TransportError.channelFailed(detail: "incomplete annotation read")
            }
            if let parsed = AgyAnnotation.parse(slice.data) {
                annotation = parsed
                let activeNow = !parsed.sideQuestionCascadeIDs.isEmpty
                let nextInterval = activeNow ? limits.unchangedAnnotationInterval : limits.inactiveAnnotationInterval
                settledAnnotationStat = Self.isStatSettled(status, at: date) ? currentStat : nil
                nextAnnotationLook = clockAdvanced ? date.addingTimeInterval(nextInterval) : nil
            } else {
                annotation = nil
                threads = [:]
                settledAnnotationStat = Self.isStatSettled(status, at: date) ? currentStat : nil
                nextAnnotationLook = date.addingTimeInterval(limits.inactiveAnnotationInterval)
            }
            return true
        } catch {
            if isCancellation(error) { return false }
            Self.backOff(
                failures: &annotationFailures, nextLook: &nextAnnotationLook, delays: limits.backoff, at: date)
            return true
        }
    }

    private mutating func syncThreads(activeIDs: [String], in root: String, limits: Limits) {
        let valid = Set(activeIDs)
        threads = threads.filter { valid.contains($0.key) }
        for id in activeIDs {
            guard let compactPath = AgySwarmFollower.compactTranscriptPath(in: root, conversationID: id) else {
                continue
            }
            let fullPath = AgySwarmFollower.fullTranscriptPath(in: root, conversationID: id)
            if threads[id] == nil || threads[id]?.compactPath != compactPath {
                threads[id] = FollowedThread(
                    id: id,
                    compactPath: compactPath,
                    fullPath: fullPath,
                    follower: .compact(
                        WorkflowJournalFollower(path: compactPath, limits: limits.journalFollower)))
            } else {
                threads[id]?.fullPath = fullPath
            }
        }
    }

    private static func fullFollowerLimits(from limits: Limits) -> TranscriptFollower.Limits {
        TranscriptFollower.Limits(
            tailWindow: max(limits.itemBudget, 1 << 20),
            readChunk: limits.journalFollower.readChunk,
            pollBudget: limits.itemBudget,
            lineCap: limits.journalFollower.lineCap,
            prefixCap: limits.journalFollower.prefixCap,
            skim: .agy)
    }

    private static func isStatSettled(_ status: RemoteFileStatus, at date: Date) -> Bool {
        guard let mtime = status.modificationTime else { return false }
        let nowSeconds = max(0, Int64(date.timeIntervalSince1970))
        return Int64(mtime) + 2 <= nowSeconds
    }

    private static func backOff(
        failures: inout Int, nextLook: inout Date?, delays: [TimeInterval], at date: Date
    ) {
        let delay = delays.isEmpty ? 0 : delays[min(failures, delays.count - 1)]
        failures += 1
        nextLook = date.addingTimeInterval(delay)
    }
}
