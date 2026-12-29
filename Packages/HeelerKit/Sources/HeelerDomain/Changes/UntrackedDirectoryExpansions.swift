import Foundation
import Observation
import HeelerCore

/// Which untracked directories are expanded, and what their listing returned.
/// A successful Changes read drops every listing still in flight. Collapsing
/// one directory drops only that directory's listing.
@MainActor
@Observable
package final class UntrackedDirectoryExpansions {
    package enum Expansion: Equatable {
        case loading
        case loaded(UntrackedDirectoryListing)
        case failed(String)
    }

    @ObservationIgnored private let list:
        @Sendable (UntrackedDirectoryRequest) async throws -> UntrackedDirectoryListing
    @ObservationIgnored private var nextRequestID = 0
    /// The listing each directory is waiting on. Nil after that directory
    /// collapses, so a late result cannot fill a newer open.
    @ObservationIgnored private var requestIDs: [Data: Int] = [:]
    @ObservationIgnored private var tasks: [Data: Task<UntrackedDirectoryListing, any Error>] = [:]
    package private(set) var expansions: [Data: Expansion] = [:]

    package init(
        list: @escaping @Sendable (UntrackedDirectoryRequest) async throws ->
            UntrackedDirectoryListing
    ) {
        self.list = list
    }

    deinit {
        for task in tasks.values { task.cancel() }
    }

    package func expansion(for directory: Data) -> Expansion? {
        expansions[directory]
    }

    /// Drops every expansion. A listing that then lands is ignored.
    package func collapseAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        expansions = [:]
        requestIDs = [:]
    }

    /// Expands `directory`, or collapses it when it is already open.
    /// Collapsing this directory leaves every other listing alone.
    package func toggle(_ directory: Data, topLevel: Data) async {
        if expansions[directory] != nil {
            tasks.removeValue(forKey: directory)?.cancel()
            expansions.removeValue(forKey: directory)
            requestIDs[directory] = nil
            return
        }
        nextRequestID += 1
        let requestID = nextRequestID
        requestIDs[directory] = requestID
        expansions[directory] = .loading
        let request = UntrackedDirectoryRequest(topLevel: topLevel, directory: directory)
        let task = Task { [list] in try await list(request) }
        tasks[directory] = task
        defer {
            if requestIDs[directory] == requestID { tasks[directory] = nil }
        }
        do {
            let listing = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
            guard requestIDs[directory] == requestID else { return }
            expansions[directory] = .loaded(listing)
        } catch is CancellationError, TransportError.cancelled {
            guard requestIDs[directory] == requestID else { return }
            expansions.removeValue(forKey: directory)
        } catch {
            guard requestIDs[directory] == requestID else { return }
            expansions[directory] = .failed(Self.message(for: error))
        }
    }

    private static func message(for error: any Error) -> String {
        if let error = error as? ChangesReadError { return error.message }
        if let error = error as? TransportError { return error.presentation.explanation }
        return error.localizedDescription
    }
}

extension ChangesStore {
    /// Lists the files inside an untracked directory, or collapses it.
    package func toggleDirectory(_ file: ChangedFile) async {
        guard let topLevel = checkout?.topLevel else { return }
        await untrackedDirectories.toggle(file.path, topLevel: topLevel)
    }
}
