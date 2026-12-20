import Foundation
import Observation
import HeelerCore
import HeelerChatCore

/// The harness edits this device applied, per Host, for undoing them. It goes with
/// the Host and outlives its core and its Host Helper, since the edit is in the
/// harness's own file (ADR 0033).
@MainActor
@Observable
package final class HarnessConfigEditStore {
    private static let defaultsKey = "harness-config.applied-edits"

    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var loadedEntries: [Host.ID: [HarnessConfigAppliedEdit]] = [:]
    @ObservationIgnored private var pendingRetainedHosts: Set<Host.ID>?
    private var revision: UInt64 = 0

    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
    }

    private func ensureLoaded() {
        guard !isLoaded else { return }
        isLoaded = true
        loadedEntries =
            defaults?.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([Host.ID: [HarnessConfigAppliedEdit]].self, from: $0) } ?? [:]
        if let retainedHosts = pendingRetainedHosts {
            pendingRetainedHosts = nil
            let retained = loadedEntries.filter { retainedHosts.contains($0.key) }
            if retained != loadedEntries {
                loadedEntries = retained
                save()
            }
        }
    }

    package func edits(on hostID: Host.ID) -> [HarnessConfigAppliedEdit] {
        _ = revision
        ensureLoaded()
        return loadedEntries[hostID] ?? []
    }

    package func edit(_ editID: String, path: String, on hostID: Host.ID) -> HarnessConfigAppliedEdit? {
        _ = revision
        ensureLoaded()
        return loadedEntries[hostID]?.first { $0.editID == editID && $0.path == path }
    }

    package func edit(id: HarnessConfigAppliedEdit.ID, on hostID: Host.ID) -> HarnessConfigAppliedEdit? {
        _ = revision
        ensureLoaded()
        return loadedEntries[hostID]?.first { $0.id == id }
    }

    package func foldersInUse(on hostID: Host.ID, besides edit: HarnessConfigAppliedEdit.ID? = nil) -> Set<String> {
        Set(edits(on: hostID).filter { $0.id != edit }.compactMap(\.folder?.path))
    }

    package func note(_ edit: HarnessConfigAppliedEdit, on hostID: Host.ID) {
        ensureLoaded()
        var edits = loadedEntries[hostID] ?? []
        edits.removeAll { $0.editID == edit.editID && $0.path == edit.path }
        edits.append(edit)
        loadedEntries[hostID] = edits
        save()
        revision &+= 1
    }

    package func forget(_ edit: HarnessConfigAppliedEdit, on hostID: Host.ID) {
        ensureLoaded()
        guard var edits = loadedEntries[hostID] else { return }
        edits.removeAll { $0.id == edit.id }
        loadedEntries[hostID] = edits.isEmpty ? nil : edits
        save()
        revision &+= 1
    }

    package func undoEditsGoingWithTheHelper(on hostID: Host.ID, over services: any HarnessConfigFileAccess) async throws -> String? {
        var refusal: String?
        let openCode = edits(on: hostID).filter { $0.editID == OpenCodePluginEdit.id }
        let ordered =
            openCode.filter { !OpenCodePluginEdit.isMigratedInto($0.path) }
            + openCode.filter { OpenCodePluginEdit.isMigratedInto($0.path) }
        for edit in ordered {
            do {
                try await HarnessConfigEditor(
                    files: services, foldersInUse: foldersInUse(on: hostID, besides: edit.id)
                ).undo(edit)
                forget(edit, on: hostID)
            } catch let error as HarnessConfigEditError {
                let reason = HarnessConfigEditMessage.text(for: error)
                refusal =
                    error == .folderChangedDuringUndo
                    ? String(localized: "The Host Helper is gone. \(reason)")
                    : String(localized: "The Host Helper is gone, but its OpenCode edit stays in \(edit.path). \(reason)")
            }
        }
        return refusal
    }

    package func retainHosts(_ hostIDs: Set<Host.ID>) {
        guard isLoaded else {
            pendingRetainedHosts = hostIDs
            return
        }
        let retained = loadedEntries.filter { hostIDs.contains($0.key) }
        guard retained != loadedEntries else { return }
        loadedEntries = retained
        save()
        revision &+= 1
    }

    private func save() {
        guard let defaults, let data = try? JSONEncoder().encode(loadedEntries) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

/// One edit's walk from reading the file to the user's answer, for the place that
/// offers it or lists it. Nothing is written before `accept()` or `undo()`.
@MainActor
@Observable
package final class HarnessConfigEditFlow: Identifiable {
    package enum Phase: Equatable {
        /// Working out which file this offer is about, so it claims no edit yet.
        case locating
        case idle
        case reading
        case review(HarnessConfigPendingChange)
        case alreadyApplied(path: String)
        case refused(path: String, reason: String, manualInstruction: String?)
        case writing
        case failed(String)
    }

    /// What this flow answers for.
    private enum Subject {
        /// The one record a listing shows.
        case record(HarnessConfigAppliedEdit.ID)
        /// The file its Agent reads, once that is known. An edit of another file
        /// says nothing about this one.
        case offer(editID: String, path: String?)
    }

    package private(set) var phase: Phase
    /// True when the last failure was the file changing under an undo, and so
    /// forgetting the edit is what is left to offer.
    package private(set) var canForget = false

    private let hostID: Host.ID
    private var subject: Subject
    /// A write whose answer never came. It may be on the Host, and with no record
    /// Heeler would read its own edit as one the file already had.
    private var unconfirmedWrite: HarnessConfigPendingChange?
    private let store: HarnessConfigEditStore
    private let makeEdit: @MainActor @Sendable () async throws -> HarnessConfigEdit
    private let services: @MainActor @Sendable () async throws -> any HarnessConfigFileAccess

    /// An offer, which says nothing until `locate()` or `review()` knows its file.
    package init(
        hostID: Host.ID, editID: String, store: HarnessConfigEditStore,
        services: @escaping @MainActor @Sendable () async throws -> any HarnessConfigFileAccess,
        makeEdit: @escaping @MainActor @Sendable () async throws -> HarnessConfigEdit
    ) {
        self.hostID = hostID
        subject = .offer(editID: editID, path: nil)
        phase = .locating
        self.store = store
        self.services = services
        self.makeEdit = makeEdit
    }

    /// A listed edit, which can only be undone or forgotten.
    package init(
        hostID: Host.ID, listing edit: HarnessConfigAppliedEdit, store: HarnessConfigEditStore,
        services: @escaping @MainActor @Sendable () async throws -> any HarnessConfigFileAccess
    ) {
        self.hostID = hostID
        subject = .record(edit.id)
        phase = .idle
        self.store = store
        self.services = services
        makeEdit = { throw TransportError.cancelled }
    }

    package var applied: HarnessConfigAppliedEdit? {
        switch subject {
        case .record(let id): store.edit(id: id, on: hostID)
        case .offer(let editID, let path): path.flatMap { store.edit(editID, path: $0, on: hostID) }
        }
    }

    /// Finds the file this offer is about, for what to show first. One it can't find
    /// stays an offer: `review()` looks again, and says why if it still can't.
    package func locate() async {
        guard phase == .locating else { return }
        let found = try? await makeEdit()
        guard phase == .locating else { return }
        if found == nil, Task.isCancelled { return }
        remember(found)
        // The user can't have acted during this, since nothing is offered yet.
        phase = .idle
    }

    /// Reads the file and shows the change. Writes nothing.
    package func review() async {
        phase = .reading
        canForget = false
        await settleUnconfirmedWrite()
        do {
            let edit = try await makeEdit()
            remember(edit)
            if applied != nil {
                guard edit.folder != nil else {
                    phase = .idle
                    return
                }
                switch try await HarnessConfigEditor(files: try await services()).propose(edit) {
                case .change(let change) where !change.changesFile && change.writesFolderFiles:
                    phase = .review(change)
                default:
                    phase = .idle
                }
                return
            }
            switch try await HarnessConfigEditor(files: try await services()).propose(edit) {
            case .change(let change): phase = .review(change)
            case .alreadyApplied(let path): phase = .alreadyApplied(path: path)
            case .refused(let path, let reason, let manualInstruction):
                phase = .refused(path: path, reason: reason, manualInstruction: manualInstruction)
            }
        } catch where HarnessConfigEditMessage.isCancellation(error) {
            phase = .idle
        } catch {
            phase = .failed(HarnessConfigEditMessage.text(for: error))
        }
    }

    /// The user's word. Writes what was shown, or refuses.
    package func accept() async {
        guard case .review(let change) = phase else { return }
        phase = .writing
        do {
            let files = try await services()
            do {
                let written = try await HarnessConfigEditor(
                    files: files, foldersInUse: store.foldersInUse(on: hostID)
                ).apply(change)
                noteApplied(written, for: change)
                phase = .idle
            } catch let lost as TransportError {
                unconfirmedWrite = change
                let confirmed = await settleUnconfirmedWrite()
                phase = confirmed ? .idle : .failed(HarnessConfigEditMessage.text(for: lost))
            }
        } catch {
            phase = .failed(HarnessConfigEditMessage.text(for: error))
        }
    }

    @discardableResult
    private func settleUnconfirmedWrite() async -> Bool {
        guard let change = unconfirmedWrite else { return false }
        do {
            let written = try await HarnessConfigEditor(
                files: try await services(), foldersInUse: store.foldersInUse(on: hostID)
            ).record(ofWritten: change)
            unconfirmedWrite = nil
            if let written {
                noteApplied(written, for: change)
                return true
            }
            return false
        } catch {
            return false
        }
    }

    private func noteApplied(_ written: HarnessConfigAppliedEdit, for change: HarnessConfigPendingChange) {
        if !change.changesFile, var existing = applied {
            existing.folder = written.folder
            store.note(existing, on: hostID)
            return
        }
        store.note(written, on: hostID)
    }

    package func cancel() {
        phase = .idle
        canForget = false
    }

    package func undo() async {
        guard let applied else { return }
        phase = .writing
        do {
            try await HarnessConfigEditor(
                files: try await services(), foldersInUse: store.foldersInUse(on: hostID, besides: applied.id)
            ).undo(applied)
            store.forget(applied, on: hostID)
            phase = .idle
        } catch {
            canForget = error as? HarnessConfigEditError == .changedSinceWritten
            phase = .failed(HarnessConfigEditMessage.text(for: error))
        }
    }

    /// Stops listing an edit that can no longer be undone from here. The file stays.
    package func forget() {
        guard let applied else { return }
        store.forget(applied, on: hostID)
        cancel()
    }

    private func remember(_ edit: HarnessConfigEdit?) {
        guard let edit, case .offer(let editID, _) = subject else { return }
        subject = .offer(editID: editID, path: edit.path)
    }
}

/// What the user reads when an edit could not go ahead.
package enum HarnessConfigEditMessage {
    package static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || (error as? TransportError) == .cancelled
    }

    package static func text(for error: any Error) -> String {
        switch error {
        case let error as HarnessConfigEditError:
            error.errorDescription ?? String(localized: "Nothing was written.")
        case let error as TransportError:
            error.presentation.message
        case is ClaudeAnswerHooks.ScriptMissing:
            String(localized: "Update the Heeler plugin on this Host, then try again. Nothing was written.")
        default:
            String(localized: "Heeler couldn't reach the file, so nothing was written.")
        }
    }
}
