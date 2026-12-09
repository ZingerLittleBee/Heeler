import Foundation
import Observation
import HeelerExtensionCore

@MainActor
@Observable
package final class WorktreeDetailStore {
    package enum BranchPresentation: Equatable {
        case loading
        case named(String)
        case detached
        case unavailable
    }

    package enum RemovalPhase: Equatable {
        case idle
        case removing
        case removed(WorktreeRemovalReceipt)
        case failed(String)
        case stale(String)
        case unconfirmed
    }

    package let request: WorktreeRemovalRequest
    package let workspaceLabel: String
    package let checkout: RepositoryCheckout

    package private(set) var branch: BranchPresentation = .loading
    package private(set) var confirmation: WorktreeRemovalConfirmation?
    package private(set) var removalPhase: RemovalPhase = .idle
    package private(set) var showsFeedback = false
    /// The refusal leaves uncommitted work possible, so its alert can offer
    /// Changes.
    package private(set) var refusalOffersChanges = false
    /// The command that forces the refused removal, for the alert's Copy
    /// Command.
    package private(set) var refusalCommand: String?

    /// Recovery commands target the same endpoint or session as the removal.
    private let sessionName: String
    private let endpoint: HerdrEndpoint?
    private let list: (String) async throws -> WorktreeListResponse
    private let remove: (WorktreeRemovalRequest) async throws -> WorktreeRemovalReceipt
    private let hasWorkingAgent: () -> Bool
    private let showChangesHandler: ((String) -> Void)?
    /// What removing would lose, read where a removal forces its way past it.
    /// Nil where nothing forces one: Herdr TUI Hosts refuse instead.
    private let readRemovalRisk: ((WorktreeRemovalRequest) async throws -> WorktreeRemovalRisk?)?
    private var removalRisk: WorktreeRemovalRisk?
    /// The other Workspaces on this checkout, whose Terminals a removal leaves
    /// running. Nil where a removal closes the checkout's one Workspace.
    private let otherWorkspaces: (() -> [String])?
    /// Remove waits while this holds, since a confirmation can only warn of what
    /// has been read.
    private var awaitsRemovalRisk: Bool
    private var didLoadBranch = false
    /// The confirmed request, captured synchronously by the confirmation action
    /// and consumed exactly once when its asynchronous removal task starts.
    private var pendingRemoval: WorktreeRemovalRequest?
    /// Set while the sheet is away, where its alert would reach nobody.
    private var reportAfterLeaving: ((String) -> Void)?

    package init(
        request: WorktreeRemovalRequest,
        workspaceLabel: String,
        checkout: RepositoryCheckout,
        sessionName: String,
        endpoint: HerdrEndpoint? = nil,
        list: @escaping (String) async throws -> WorktreeListResponse,
        remove: @escaping (WorktreeRemovalRequest) async throws -> WorktreeRemovalReceipt,
        hasWorkingAgent: @escaping () -> Bool,
        showChanges: ((String) -> Void)? = nil,
        readRemovalRisk: ((WorktreeRemovalRequest) async throws -> WorktreeRemovalRisk?)? = nil,
        otherWorkspaces: (() -> [String])? = nil
    ) {
        self.readRemovalRisk = readRemovalRisk
        self.otherWorkspaces = otherWorkspaces
        awaitsRemovalRisk = readRemovalRisk != nil
        self.request = request
        self.workspaceLabel = workspaceLabel
        self.checkout = checkout
        self.sessionName = sessionName
        self.endpoint = endpoint
        self.list = list
        self.remove = remove
        self.hasWorkingAgent = hasWorkingAgent
        showChangesHandler = showChanges
    }

    package var canRemove: Bool {
        checkout.isLinkedWorktree && removalPhase == .idle && !awaitsRemovalRisk
    }

    /// The Worktree's own directory, not the Agent's current directory.
    package var changesDirectory: String { checkout.checkoutPath }

    /// Show Changes is available except while a removal is in flight or done,
    /// and only when something can open Changes after the sheet dismisses.
    package var canShowChanges: Bool {
        guard showChangesHandler != nil else { return false }
        return switch removalPhase {
        case .removing, .removed: false
        case .idle, .failed, .stale, .unconfirmed: true
        }
    }

    /// Hands `changesDirectory` to the sheet owner, which dismisses first.
    /// Clears a refusal so the alert does not stay up over that dismissal.
    package func showChanges() {
        guard canShowChanges else { return }
        showsFeedback = false
        refusalOffersChanges = false
        refusalCommand = nil
        if case .failed = removalPhase {
            removalPhase = .idle
        }
        showChangesHandler?(changesDirectory)
    }

    package func loadBranchIfNeeded() async {
        guard !didLoadBranch else { return }
        didLoadBranch = true
        branch = .loading
        do {
            let response = try await list(request.identity.workspaceID)
            guard response.source.repoKey == request.identity.repoKey else {
                branch = .unavailable
                return
            }
            let entry = response.worktrees.first {
                $0.openWorkspaceID == request.identity.workspaceID
                    && $0.path == request.identity.checkoutPath
                    && $0.isLinkedWorktree
            }
            guard let entry else {
                branch = .unavailable
                return
            }
            if let name = entry.branch, !name.isEmpty {
                branch = .named(name)
            } else if entry.isDetached {
                branch = .detached
            } else {
                branch = .unavailable
            }
        } catch is CancellationError {
            didLoadBranch = false
            branch = .loading
        } catch TransportError.cancelled {
            didLoadBranch = false
            branch = .loading
        } catch {
            branch = .unavailable
        }
    }

    package func retryBranch() async {
        didLoadBranch = false
        await loadBranchIfNeeded()
    }

    /// A read that fails warns of nothing, and the removal then reads it again
    /// itself and stops at anything the confirmation did not name. A read its
    /// sheet's task left behind is made again by that sheet's next task.
    package func loadRemovalRiskIfNeeded() async {
        guard awaitsRemovalRisk, let readRemovalRisk else { return }
        let risk = try? await readRemovalRisk(request)
        guard !Task.isCancelled else { return }
        removalRisk = risk
        awaitsRemovalRisk = false
    }

    /// Captures one immutable request in the dialog. Final authorization is
    /// deliberately later, immediately before the wire begins writing.
    package func prepareConfirmation() {
        guard canRemove else { return }
        confirmation = WorktreeRemovalConfirmation.make(
            request: request,
            workspaceLabel: workspaceLabel,
            branch: confirmationBranch,
            hasWorkingAgent: hasWorkingAgent(),
            risk: removalRisk,
            otherWorkspaces: otherWorkspaces?() ?? [])
    }

    package func cancelConfirmation() {
        confirmation = nil
    }

    /// Captures and transitions the exact confirmed request synchronously.
    /// SwiftUI may clear the dialog binding immediately after this returns;
    /// the asynchronous dispatch no longer reads that mutable dialog state.
    package func beginRemoval() -> WorktreeRemovalRequest? {
        guard canRemove, let confirmation else { return nil }
        removalPhase = .removing
        self.confirmation = nil
        pendingRemoval = confirmation.request
        return confirmation.request
    }

    package func finishRemoval(_ request: WorktreeRemovalRequest) async {
        guard pendingRemoval == request else { return }
        pendingRemoval = nil
        do {
            removalPhase = .removed(try await remove(request))
        } catch WorktreeRemovalError.staleIdentity {
            removalPhase = .stale(WorktreeRemovalError.staleIdentity.message)
            showsFeedback = true
        } catch WorktreeRemovalError.outcomeUnconfirmed {
            removalPhase = .unconfirmed
            showsFeedback = true
        } catch is CancellationError {
            removalPhase = .idle
        } catch TransportError.cancelled {
            removalPhase = .idle
        } catch {
            let refusal = WorktreeRemovalRefusal(
                error, request: request, sessionName: sessionName, endpoint: endpoint)
            refusalOffersChanges = showChangesHandler != nil && refusal.offersChanges
            refusalCommand = refusal.command
            removalPhase = .failed(refusal.message)
            showsFeedback = true
            // The next confirmation has to warn of what stopped this one.
            if (error as? WorktreeRemovalError)?.isNewerThanConfirmation == true {
                awaitsRemovalRisk = readRemovalRisk != nil
                await loadRemovalRiskIfNeeded()
            }
        }
        handOverFeedback()
    }

    /// The sheet went away, perhaps with the link and with a failure on it. A
    /// failure from now on goes to `report`; with no `report` it stays here.
    package func didLeaveScreen(reportingTo report: ((String) -> Void)?) {
        reportAfterLeaving = report
        handOverFeedback()
    }

    package func didReturnToScreen() {
        reportAfterLeaving = nil
    }

    private func handOverFeedback() {
        guard let reportAfterLeaving, showsFeedback else { return }
        let message = feedbackMessage
        dismissFeedback()
        reportAfterLeaving(message)
    }

    package var feedbackMessage: String {
        switch removalPhase {
        case .failed(let message): message
        case .stale(let message): message
        case .unconfirmed: WorktreeRemovalError.outcomeUnconfirmed.message
        default: ""
        }
    }

    package func dismissFeedback() {
        showsFeedback = false
        refusalOffersChanges = false
        refusalCommand = nil
        if case .failed = removalPhase {
            removalPhase = .idle
        }
    }

    private var confirmationBranch: WorktreeRemovalConfirmation.Branch {
        switch branch {
        case .named(let name): .named(name)
        case .detached: .detached
        case .loading, .unavailable: .unavailable
        }
    }
}
