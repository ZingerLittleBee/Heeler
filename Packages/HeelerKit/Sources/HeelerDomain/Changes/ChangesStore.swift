import Foundation
import Observation
import HeelerCore
#if canImport(UIKit)
import UIKit
#endif

/// One Checkout's Changes document: the Checkout containing an Agent's
/// current directory, read over the Transport seam. The Agents list keeps a
/// store per Agent for its row's totals while the Agent is in the catalog
/// (`AgentRowChanges`); open Changes get a store of their own that closing
/// discards. Status edges refresh the list; lazy file reads stay
/// independent.
@MainActor
@Observable
package final class ChangesStore {
    package enum Phase: Equatable {
        /// No read has completed yet.
        case loading
        case loaded(CheckoutChanges)
        /// The Agent's directory is not inside a git working tree.
        case notAGitWorkingTree
        /// An unclassified failure; carries git's first error line.
        case failed(String)
        case gitMissing
        case gitTooOld(String)
        case notOwnedByAccount
        case directoryMissing
        case incomplete
        case timedOut

        /// A display-ready explanation keeps git knowledge out of views.
        package var failure: (title: String, message: String, symbol: String)? {
            switch self {
            case .loading, .loaded:
                nil
            case .notAGitWorkingTree:
                (String(localized: "Not a Git Working Tree"), ChangesReadError.notAGitWorkingTree.message, "folder.badge.questionmark")
            case .failed(let message):
                (String(localized: "Couldn't Read Changes"), message, "exclamationmark.triangle")
            case .gitMissing:
                (String(localized: "Git Not Found"), ChangesReadError.gitMissing.message, "folder.badge.questionmark")
            case .gitTooOld(let version):
                (String(localized: "Git Version Too Old"), ChangesReadError.gitTooOld(version).message, "arrow.up.circle")
            case .notOwnedByAccount:
                (String(localized: "Checkout Ownership Protected"), ChangesReadError.notOwnedByAccount.message, "lock.shield")
            case .directoryMissing:
                (String(localized: "Directory No Longer Exists"), ChangesReadError.directoryMissing.message, "folder.badge.questionmark")
            case .incomplete:
                (String(localized: "Incomplete Changes"), ChangesReadError.incomplete.message, "exclamationmark.triangle")
            case .timedOut:
                (String(localized: "Reading Changes Timed Out"), String(localized:"The Host took too long to read Changes. Pull to try again."), "clock")
            }
        }
    }

    package static let cleanMessage = String(localized: "No uncommitted changes")
    package static let freshSeedAge: TimeInterval = 5

    package private(set) var phase: Phase = .loading
    /// A read is running while content from an earlier read stays on screen.
    package private(set) var isRefreshing = false
    /// Where the Agent's directory sits inside the Checkout, raw bytes,
    /// from the latest successful read; empty at the top level.
    package private(set) var directoryPrefix = Data()
    /// A timed-out refresh keeps the last document, identity and scroll position.
    package private(set) var timedOutKeepingContent = false
    package private(set) var readAt: Date?
    @ObservationIgnored package let autoRefresh: ChangesAutoRefresh
    @ObservationIgnored private let gate: GitExecGate?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let announce: @MainActor (String) -> Void
    @ObservationIgnored package var activeRead: Task<Void, Never>?
    @ObservationIgnored package var readID = UUID()
    /// The read that has entered the Transport, which an Agent leaving the
    /// catalog lets finish rather than stacking another git process.
    @ObservationIgnored package var dispatchedReadID: UUID?
    /// Monotonic `@MainActor` sequence when the latest loaded read entered the
    /// Transport, used to check whether a sibling read started after a refresh
    /// trigger or Working period on another row.
    @ObservationIgnored package private(set) var readDispatchedSequence: UInt64 = 0
    @ObservationIgnored private var activeReadIsAutomatic = false
    @ObservationIgnored private var activeReadRequestedSequence: UInt64 = 0
    @ObservationIgnored private static var eventSequence: UInt64 = 0

    package static func nextEventSequence() -> UInt64 {
        eventSequence &+= 1
        return eventSequence
    }
    /// The list's current following, so a stale one never stops it.
    @ObservationIgnored package var rowFollowID: UUID?
    /// Gates "Checkout Changes updated."; false for a list row's store,
    /// whose totals VoiceOver reads with the row rather than hearing about.
    @ObservationIgnored package var announcesAutomaticUpdates = true
    /// True while this store's automatic reads should wait: for a list
    /// row's store, while no row shows the Agent, or while open Changes of
    /// the Checkout it would read are reading it in its place. A waiting
    /// read runs once the row shows again or those Changes close.
    @ObservationIgnored package var defersAutomaticRefresh: (@MainActor () -> Bool)?
    @ObservationIgnored package var shouldDeferAutomaticApply: (@MainActor () -> Bool)?
    @ObservationIgnored package var yieldBeforeAutomaticApply: (@MainActor () async -> Void)?
    /// Told of each document this store takes, from its own read or from
    /// another store's.
    @ObservationIgnored package var onLoaded: (@MainActor (CheckoutChanges) -> Void)?
    /// Invoked after a successful read finishes so `AgentRowChanges` can share
    /// the fresh snapshot with sibling rows on the same Host and Checkout.
    @ObservationIgnored package var onReadCompleted: (@MainActor (ChangesStore) -> Void)?

    package var freshness: ChangesFreshness? {
        guard case .loaded = phase, let readAt,
            autoRefresh.status == .working || autoRefresh.readWasWhileWorking
        else { return nil }
        return ChangesFreshness(readAt: readAt)
    }

    /// The Checkout the document describes. Views key their content on it,
    /// so a read resolving another Checkout replaces the document wholesale.
    package var checkout: CheckoutLocation? {
        if case .loaded(let changes) = phase { changes.checkout } else { nil }
    }

    /// Expanded untracked directories. A successful read collapses them; a
    /// failed read keeps them until the next success.
    package let untrackedDirectories: UntrackedDirectoryExpansions

    @ObservationIgnored private let directory: @MainActor () -> String?
    @ObservationIgnored private let read:
        @Sendable (ChangesReadRequest) async throws -> CheckoutChangesRead
    @ObservationIgnored private var lastDirectory: String?
    /// The directory whose read the loaded document is.
    @ObservationIgnored private var readDirectory: String?
    @ObservationIgnored private var hasRead = false

    package let fileDiff: FileDiffPresenter
    package let history: CommitHistoryStore

    @ObservationIgnored package var insertReference: (@MainActor (String) -> Void)?
    @ObservationIgnored package var copyToPasteboard: (@MainActor (String) -> Void)?
    @ObservationIgnored package var referencesFollowAgentDirectory = true
    @ObservationIgnored package var refreshAgentDirectory: (@MainActor () async -> Void)?

    /// `directory` is asked on every read, so an Agent that moved to another
    /// Checkout is read where it is now.
    package init(
        directory: @escaping @MainActor () -> String?,
        read: @escaping @Sendable (ChangesReadRequest) async throws -> CheckoutChangesRead,
        readPatch: @escaping @Sendable (FilePatchRequest) async throws -> FilePatch = { _ in
            throw ChangesReadError.unavailable
        },
        listUntrackedDirectory: @escaping @Sendable (UntrackedDirectoryRequest) async throws
            -> UntrackedDirectoryListing = { _ in throw ChangesReadError.unavailable },
        readCommitLog: @escaping @Sendable (CommitLogRequest) async throws -> CommitLogPage = { _ in
            throw ChangesReadError.unavailable
        },
        readCommit: @escaping @Sendable (CommitDetailRequest) async throws -> CommitDetail = { _ in
            throw ChangesReadError.unavailable
        },
        gate: GitExecGate? = nil,
        agentStatus: (@MainActor () -> AsyncStream<ConsoleStore.AgentStatusUpdate>)? = nil,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        now: @escaping @MainActor () -> Date = { Date() },
        announce: @escaping @MainActor (String) -> Void = { message in
            #if canImport(UIKit)
            UIAccessibility.post(notification: .announcement, argument: message)
            #else
            _ = message
            #endif
        }
    ) {
        self.directory = directory
        self.read = read
        self.gate = gate
        self.now = now
        self.announce = announce
        self.autoRefresh = ChangesAutoRefresh(agentStatus: agentStatus, sleep: sleep)
        self.fileDiff = FileDiffPresenter(
            read: GitExecGate.wrapping(gate, priority: .interactive, operation: readPatch), now: now)
        self.untrackedDirectories = UntrackedDirectoryExpansions(
            list: GitExecGate.wrapping(gate, priority: .interactive, operation: listUntrackedDirectory))
        self.history = CommitHistoryStore(
            readLog: GitExecGate.wrapping(gate, priority: .interactive, operation: readCommitLog),
            readDetail: GitExecGate.wrapping(gate, priority: .interactive, operation: readCommit),
            readPatch: GitExecGate.wrapping(gate, priority: .interactive, operation: readPatch))
    }

    package var isFreshForSeed: Bool {
        guard !timedOutKeepingContent,
            case .loaded = phase,
            let readAt,
            !autoRefresh.readWasWhileWorking,
            autoRefresh.status != .working
        else { return false }
        let age = now().timeIntervalSince(readAt)
        return age >= 0 && age < Self.freshSeedAge
    }

    package func appear() async {
        startFollowingAgentStatus()
        await applyBufferedOpeningStatus()
        guard !hasRead else { return }
        if isFreshForSeed, readDirectory == directory() {
            hasRead = true
            return
        }
        await refresh()
    }

    /// Reads the Checkout again, keeping the current document on screen.
    package func refresh() async {
        await refresh(automatic: false)
        guard let refreshAgentDirectory, !Task.isCancelled else { return }
        let readFrom = lastDirectory
        await refreshAgentDirectory()
        guard !Task.isCancelled, let current = directory(), current != readFrom else { return }
        await refresh(automatic: false)
    }

    package func refresh(automatic: Bool, requestedSequence: UInt64? = nil) async {
        guard let task = startRead(automatic: automatic, requestedSequence: requestedSequence)
        else { return }
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private struct DeferredReadOutcome: Sendable {
        let directory: String
        let id: UUID
        let automatic: Bool
        let dispatchedSequence: UInt64
        let result: Result<CheckoutChangesRead, any Error>
    }

    @discardableResult
    package func startRead(automatic: Bool = false, requestedSequence: UInt64? = nil) -> Task<Void, Never>? {
        guard activeRead == nil, !Task.isCancelled else { return nil }
        guard let directory = directory() ?? lastDirectory else {
            phase = .failed(String(localized: "This Agent has no working directory."))
            return nil
        }
        lastDirectory = directory
        let id = UUID()
        readID = id
        activeReadIsAutomatic = automatic
        activeReadRequestedSequence = requestedSequence ?? Self.nextEventSequence()
        let nextRefreshing = phase != .loading
        if isRefreshing != nextRefreshing {
            isRefreshing = nextRefreshing
        }
        let task = Task { [weak self, gate] in
            guard let self else { return }
            var deferred: DeferredReadOutcome?
            do {
                if let gate {
                    deferred = try await gate.run(priority: automatic ? .normal : .interactive) {
                        await self.readAndApply(directory: directory, id: id, automatic: automatic)
                    }
                } else {
                    deferred = await self.readAndApply(directory: directory, id: id, automatic: automatic)
                }
            } catch {
            }
            if let deferred {
                await self.yieldBeforeAutomaticApply?()
                if !Task.isCancelled {
                    self.applyReadOutcome(deferred)
                }
            }
            guard self.readID == id else { return }
            self.activeRead = nil
            if self.isRefreshing {
                self.isRefreshing = false
            }
            if !Task.isCancelled { self.runPendingAutomaticRefresh() }
        }
        activeRead = task
        return task
    }

    private func readAndApply(directory: String, id: UUID, automatic: Bool) async -> DeferredReadOutcome? {
        guard !Task.isCancelled, readID == id else { return nil }
        autoRefresh.readSawWorking = autoRefresh.status == .working
        dispatchedReadID = id
        let dispatchedSequence = Self.nextEventSequence()
        let trace = PerfTrace.beginInterval("changes.read", "automatic=\(automatic)")
        defer { PerfTrace.endInterval(trace) }
        let readResult: Result<CheckoutChangesRead, any Error>
        do {
            let result = try await read(ChangesReadRequest(directory: directory))
            try Task.checkCancellation()
            readResult = .success(result)
        } catch is CancellationError, TransportError.cancelled {
            return nil
        } catch {
            readResult = .failure(error)
        }
        guard readID == id, !Task.isCancelled else { return nil }
        let outcome = DeferredReadOutcome(
            directory: directory,
            id: id,
            automatic: automatic,
            dispatchedSequence: dispatchedSequence,
            result: readResult)
        if automatic, shouldDeferAutomaticApply?() == true {
            return outcome
        }
        applyReadOutcome(outcome)
        return nil
    }

    private func applyReadOutcome(_ outcome: DeferredReadOutcome) {
        guard readID == outcome.id, !Task.isCancelled else { return }
        switch outcome.result {
        case .success(let result):
            let span = PerfTrace.begin("changes.apply")
            defer { PerfTrace.end(span) }
            let previous = phase
            let hadRead = hasRead
            untrackedDirectories.collapseAll()
            phase = .loaded(result.changes)
            readDirectory = outcome.directory
            directoryPrefix = result.directoryPrefix
            timedOutKeepingContent = false
            hasRead = true
            readAt = now()
            readDispatchedSequence = outcome.dispatchedSequence
            autoRefresh.readWasWhileWorking = autoRefresh.readSawWorking || autoRefresh.status == .working
            fileDiff.listDidRefresh(result.changes)
            history.noteChanges(result.changes)
            onLoaded?(result.changes)
            onReadCompleted?(self)
            if outcome.automatic, hadRead, announcesAutomaticUpdates {
                let previousFiles: [ChangedFile]?
                if case .loaded(let old) = previous { previousFiles = old.files } else { previousFiles = nil }
                if previousFiles != result.changes.files { announce(String(localized: "Checkout Changes updated.")) }
            }
        case .failure(let error):
            if let error = error as? ChangesReadError {
                dropPendingAutomaticRefresh()
                hasRead = true
                directoryPrefix = Data()
                timedOutKeepingContent = false
                if error == .notAGitWorkingTree || error == .directoryMissing {
                    fileDiff.close()
                }
                if error == .notAGitWorkingTree {
                    phase = .notAGitWorkingTree
                } else if error == .gitMissing {
                    phase = .gitMissing
                } else if case .gitTooOld(let version) = error {
                    phase = .gitTooOld(version)
                } else if error == .notOwnedByAccount {
                    phase = .notOwnedByAccount
                } else if error == .directoryMissing {
                    phase = .directoryMissing
                } else if error == .incomplete {
                    phase = .incomplete
                } else {
                    phase = .failed(error.message)
                }
            } else if let error = error as? TransportError {
                dropPendingAutomaticRefresh()
                hasRead = true
                if error == .gitTimedOut, case .loaded = phase {
                    timedOutKeepingContent = true
                } else {
                    timedOutKeepingContent = false
                    directoryPrefix = Data()
                    phase = error == .gitTimedOut ? .timedOut : .failed(error.presentation.explanation)
                }
            } else {
                dropPendingAutomaticRefresh()
                hasRead = true
                timedOutKeepingContent = false
                directoryPrefix = Data()
                phase = .failed(error.localizedDescription)
            }
        }
    }

    package func cancelRead() {
        readID = UUID()
        activeRead?.cancel()
        activeRead = nil
        isRefreshing = false
    }

    /// Whether the running read has already entered the Transport.
    package var isReadDispatched: Bool {
        activeRead != nil && dispatchedReadID == readID
    }

    /// Whether this store's next read lands in the Checkout `other` shows:
    /// for a store following an Agent, the Checkout the Agent is in now
    /// rather than when this store last read. Only git's answer counts, as
    /// a path inside a Checkout's top level can belong to a repository
    /// nested in it: `other` read the very directory this store reads, or
    /// this store's own read of it found the same Checkout. Otherwise this
    /// store reads for itself.
    package func readsSameCheckout(as other: ChangesStore) -> Bool {
        guard let checkout = other.checkout, let directory = directory() ?? lastDirectory
        else { return false }
        if other.readDirectory == directory { return true }
        guard case .loaded(let own) = phase, readDirectory == directory else { return false }
        return own.checkout.topLevel == checkout.topLevel
    }

    /// Closing Changes hands their read to the list row's store. When it is
    /// a newer successful read of the Checkout this store would read now,
    /// this store takes the document, whatever it showed before, keeping its
    /// own directory prefix when reading a different subdirectory: the totals
    /// are the whole Checkout's either way.
    package func adoptNewerRead(of other: ChangesStore) {
        guard case .loaded(let changes) = other.phase, let otherReadAt = other.readAt,
            otherReadAt > readAt ?? .distantPast, readsSameCheckout(as: other)
        else { return }
        let ownDirectory = directory() ?? lastDirectory
        untrackedDirectories.collapseAll()
        phase = .loaded(changes)
        // Preserve this store's own directory so future `readsSameCheckout`
        // checks keep matching `readDirectory == directory()` when adopting
        // from a sibling store in another subdirectory of the same Checkout.
        // When both stores read the same directory, copy `directoryPrefix` so
        // seeding Changes from an initially unread row keeps relative paths.
        readDirectory = ownDirectory ?? other.readDirectory
        if let ownDirectory, other.readDirectory == ownDirectory {
            directoryPrefix = other.directoryPrefix
        }
        readAt = otherReadAt
        readDispatchedSequence = max(readDispatchedSequence, other.readDispatchedSequence)
        hasRead = true
        timedOutKeepingContent = false
        let selfWasWorkingDuringRead =
            autoRefresh.status == .working
            || (other.readDispatchedSequence > 0
                && autoRefresh.lastWorkingSequence >= other.readDispatchedSequence)
        autoRefresh.readWasWhileWorking =
            other.autoRefresh.readWasWhileWorking || selfWasWorkingDuringRead
        fileDiff.listDidRefresh(changes)
        history.noteChanges(changes)
        onLoaded?(changes)
    }

    /// Adopts a fresh read just completed by a sibling row on the same Host
    /// and Checkout, cancelling any queued-but-undispatched automatic read or
    /// pending refresh that was requested before the sibling read started.
    package func adoptFreshSiblingRead(of other: ChangesStore) {
        guard other !== self else { return }
        let beforeReadAt = readAt
        adoptNewerRead(of: other)
        guard readAt != beforeReadAt else { return }
        let otherDispatched = other.readDispatchedSequence
        let satisfiesQueuedRead = otherDispatched > activeReadRequestedSequence
        let satisfiesPendingRefresh = otherDispatched > autoRefresh.refreshRequestedSequence
        if satisfiesPendingRefresh {
            dropPendingAutomaticRefresh()
        }
        if activeRead != nil, !isReadDispatched, activeReadIsAutomatic, satisfiesQueuedRead {
            cancelRead()
            if !satisfiesPendingRefresh {
                runPendingAutomaticRefresh()
            }
        }
    }

    package func seed(from other: ChangesStore) {
        guard phase == .loading, activeRead == nil, !other.timedOutKeepingContent,
            case .loaded(let changes) = other.phase, let otherReadAt = other.readAt,
            let otherDirectory = other.readDirectory, otherDirectory == directory()
        else { return }
        phase = .loaded(changes)
        readDirectory = otherDirectory
        directoryPrefix = other.directoryPrefix
        readAt = otherReadAt
        readDispatchedSequence = other.readDispatchedSequence
        autoRefresh.readWasWhileWorking = other.autoRefresh.readWasWhileWorking
        history.noteChanges(changes)
    }
}
