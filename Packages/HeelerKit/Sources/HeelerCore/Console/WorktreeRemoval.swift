import Foundation

/// Exact linked-worktree identity shown to the user. The workspace id alone
/// cannot authorize a destructive request because herdr may reuse it.
package struct WorktreeIdentity: Equatable, Hashable, Sendable {
    package let hostID: Host.ID
    package let workspaceID: String
    package let repoKey: String
    package let checkoutPath: String

    package init(hostID: Host.ID, workspaceID: String, checkout: RepositoryCheckout) {
        self.hostID = hostID
        self.workspaceID = workspaceID
        repoKey = checkout.repoKey
        checkoutPath = checkout.checkoutPath
    }

    package func matches(_ checkout: RepositoryCheckout) -> Bool {
        checkout.isLinkedWorktree
            && checkout.repoKey == repoKey
            && checkout.checkoutPath == checkoutPath
    }
}

/// Immutable request carried from confirmation through the Transport seam.
/// `id` keeps concurrent operations distinct even when their timing overlaps.
package struct WorktreeRemovalRequest: Equatable, Hashable, Sendable {
    package let id: UUID
    package let identity: WorktreeIdentity
    /// What the confirmation warned would be lost, which is all a forced removal
    /// may cover. Reading a risk does not set this; showing it does.
    package let toldRisk: WorktreeRemovalRisk?

    package init(id: UUID = UUID(), identity: WorktreeIdentity, toldRisk: WorktreeRemovalRisk? = nil) {
        self.id = id
        self.identity = identity
        self.toldRisk = toldRisk
    }
}

/// Stable post-removal state. The affected Agent ids are captured from the
/// validated snapshot, so a later missing selection is never matched by Host
/// or workspace id alone.
package struct WorktreeRemovalReceipt: Equatable, Sendable {
    package let request: WorktreeRemovalRequest
    package let affectedAgentIDs: Set<ConsoleAgent.ID>

    package init(request: WorktreeRemovalRequest, affectedAgentIDs: Set<ConsoleAgent.ID>) {
        self.request = request
        self.affectedAgentIDs = affectedAgentIDs
    }
}

package enum RemovedWorktreeSelection {
    package static func receipt(
        for selectedID: ConsoleAgent.ID,
        agents: [ConsoleAgent],
        receipts: [ConsoleAgent.ID: WorktreeRemovalReceipt]
    ) -> WorktreeRemovalReceipt? {
        guard let receipt = receipts[selectedID] else { return nil }
        guard let live = agents.first(where: { $0.id == selectedID }) else {
            return receipt
        }
        let identity = receipt.request.identity
        guard live.agent.workspaceID == identity.workspaceID,
            live.repositoryCheckout.map(identity.matches) == true
        else { return nil }
        return receipt
    }
}

package enum WorktreeRemovalError: Error, Equatable, Sendable {
    case staleIdentity
    case alreadyInProgress
    case outcomeUnconfirmed
    /// A Terminal of the Workspace may still run, so the checkout stayed.
    case terminalsNotEnded
    /// The checkout now holds what the confirmation did not warn about.
    case changedSinceConfirmation
    /// The Terminals ended, and the checkout then held what the confirmation did
    /// not warn about, so it stayed.
    case changedWhileTerminalsEnded
    /// git could not say what the checkout holds, before anything ended.
    case riskUnread(String)
    /// The connection failed while the checkout was read, before anything ended.
    case connectionFailedBeforeEnding
    case removeRefused(String)
    case removeUnconfirmed(path: String)

    /// The next confirmation has to warn of what stopped this removal.
    package var isNewerThanConfirmation: Bool {
        self == .changedSinceConfirmation || self == .changedWhileTerminalsEnded
    }

    package var message: String {
        switch self {
        case .staleIdentity:
            String(localized: "This is no longer the same linked worktree. Nothing was removed.")
        case .alreadyInProgress:
            String(localized: "This worktree already has a removal in progress.")
        case .outcomeUnconfirmed:
            String(localized: "The Host did not confirm whether removal completed. Close this sheet, wait for the Console to refresh, then reopen Worktree Details.")
        case .terminalsNotEnded:
            String(localized: "A Terminal in this worktree could not be confirmed ended, so the checkout was not removed. Others may have ended. Check the Host, then try again.")
        case .changedSinceConfirmation:
            String(localized: "This worktree changed since you confirmed, and nothing was removed. Removing it again deletes what it holds now.")
        case .changedWhileTerminalsEnded:
            String(localized: "The worktree's Terminals have ended, but it changed since you confirmed, so the checkout was not removed. Removing it again deletes what it holds now.")
        case .riskUnread(let reason):
            String(localized: "git could not read this worktree, so this attempt ended no Terminal and did not remove the checkout: \(reason)")
        case .connectionFailedBeforeEnding:
            String(localized: "The connection to the Host failed before any Terminal ended, so nothing was removed. Try again once the Host is connected.")
        case .removeRefused(let reason):
            String(localized: "The worktree's Terminals have ended, but git did not remove the checkout: \(reason)")
        case .removeUnconfirmed(let path):
            String(localized: "The worktree's Terminals have ended, but the Host did not confirm the removal. Check whether \(path) is still on the Host before trying again.")
        }
    }
}

/// What removing a core Host's Worktree would lose, which is what forces it.
/// Herdr TUI Hosts refuse these removals instead, and have none.
package struct WorktreeRemovalRisk: Equatable, Hashable, Sendable {
    package let hasChanges: Bool
    package let hasSubmodules: Bool

    package var requiresForce: Bool { hasChanges || hasSubmodules }

    /// Whether the user heard about all of this.
    package func isCovered(by told: WorktreeRemovalRisk?) -> Bool {
        (!hasChanges || told?.hasChanges == true) && (!hasSubmodules || told?.hasSubmodules == true)
    }

    package init(hasChanges: Bool, hasSubmodules: Bool) {
        self.hasChanges = hasChanges
        self.hasSubmodules = hasSubmodules
    }
}

package struct WorktreeRemovalConfirmation: Equatable, Sendable {
    package enum Branch: Equatable, Sendable {
        case named(String)
        case detached
        case unavailable
    }

    package let request: WorktreeRemovalRequest
    package let title: String
    package let message: String

    package static func make(
        request: WorktreeRemovalRequest,
        workspaceLabel: String,
        branch: Branch,
        hasWorkingAgent: Bool,
        risk: WorktreeRemovalRisk? = nil,
        otherWorkspaces: [String] = []
    ) -> WorktreeRemovalConfirmation {
        var sentences = [
            String(localized: "This deletes \(request.identity.checkoutPath) and closes the whole workspace, ending every Agent and closing every Pane in it.")
        ]
        switch branch {
        case .named(let name):
            sentences.append(String(localized: "The local branch \(name) is kept."))
        case .detached:
            break
        case .unavailable:
            sentences.append(String(localized: "Any local branch is kept."))
        }
        if hasWorkingAgent {
            sentences.append(String(localized: "An Agent is still working in this worktree."))
        }
        if risk?.hasChanges == true {
            sentences.append(String(localized: "Its uncommitted changes will be lost."))
        }
        if risk?.hasSubmodules == true {
            sentences.append(String(localized: "Its submodules go with it, with any commits in them that were not pushed."))
        }
        if let names = otherWorkspaces.first.map({ _ in otherWorkspaces.joined(separator: ", ") }) {
            sentences.append(
                otherWorkspaces.count == 1
                    ? String(localized: "The workspace \(names) also uses this checkout. Its Terminals keep running in the deleted folder, so close them first.")
                    : String(localized: "The workspaces \(names) also use this checkout. Their Terminals keep running in the deleted folder, so close them first.")
            )
        }
        sentences.append(String(localized: "This can't be undone."))
        return WorktreeRemovalConfirmation(
            request: WorktreeRemovalRequest(
                id: request.id, identity: request.identity, toldRisk: risk),
            title: String(localized: "Remove \(workspaceLabel) worktree?"),
            message: sentences.joinedAsSentences())
    }

    package init(request: WorktreeRemovalRequest, title: String, message: String) {
        self.request = request
        self.title = title
        self.message = message
    }
}

/// How Worktree Details explains a removal that failed.
package struct WorktreeRemovalRefusal {
    package let message: String
    /// The Worktree may hold uncommitted work, so the alert offers Changes.
    package let offersChanges: Bool
    /// The herdr command that forces the removal, for the user to run on the
    /// Host.
    package let command: String?

    /// herdr's code for a removal that only `--force` can do.
    private static let forceRequiredCode = "dirty_worktree_requires_force"
    /// git's refusal for a Worktree with checked-out submodules, which herdr
    /// also sends under `forceRequiredCode` since 0.9.1. herdr finds it in
    /// git's message ignoring case (`is_dirty_worktree_remove_error`), and so
    /// does this. It is matched against git's output, so it is never localized.
    private static let submodulesRefusal =
        "working trees containing submodules cannot be moved or removed"

    /// The endpoint overrides the Host's session, as it does for API requests.
    package init(
        _ error: any Error, request: WorktreeRemovalRequest, sessionName: String,
        endpoint: HerdrEndpoint? = nil
    ) {
        switch error {
        case let removal as WorktreeRemovalError:
            self.init(
                message: removal.message, offersChanges: removal.isNewerThanConfirmation)
        case let api as HerdrAPIError:
            self.init(
                code: api.code, serverMessage: api.message,
                request: request, sessionName: sessionName, endpoint: endpoint)
        case let TransportError.apiRejected(code, message):
            self.init(
                code: code, serverMessage: message,
                request: request, sessionName: sessionName, endpoint: endpoint)
        case TransportError.sshUnreachable:
            self.init(message: String(localized: "The Host is not connected."))
        case TransportError.timedOut:
            self.init(message: String(localized: "The Host did not answer in time."))
        case TransportError.cancelled:
            self.init(message: String(localized: "Worktree removal was cancelled."))
        case TransportError.herdrCoreTerminalGone:
            self.init(message: TransportError.herdrCoreTerminalGone.presentation.message)
        case let transport as TransportError:
            self.init(message: String(localized: "Removing the worktree failed. \(transport.presentation.message)"))
        default:
            self.init(message: String(localized: "Removing the worktree failed. \(error.localizedDescription)"))
        }
    }

    private init(message: String, offersChanges: Bool = false, command: String? = nil) {
        self.message = message
        self.offersChanges = offersChanges
        self.command = command
    }

    private init(
        code: String, serverMessage: String,
        request: WorktreeRemovalRequest, sessionName: String, endpoint: HerdrEndpoint?
    ) {
        switch code {
        case Self.forceRequiredCode
        where serverMessage.range(of: Self.submodulesRefusal, options: .caseInsensitive) != nil:
            let workspaceID = request.identity.workspaceID
            let checkoutPath = request.identity.checkoutPath
            if HerdrCommandLine.readsAsGlobalOption(workspaceID) {
                // herdr would take this id as its own option, so no command
                // can hand it to `--workspace`.
                self.init(
                    message: String(localized: "Herdr couldn't remove this worktree because it has checked-out submodules. Forcing the removal deletes \(checkoutPath) and any uncommitted changes in it, so check its Changes first."),
                    offersChanges: true)
            } else {
                let command = HerdrCommandLine.render(
                    session: sessionName, endpoint: endpoint,
                    arguments: ["worktree", "remove", "--workspace", workspaceID, "--force"])
                self.init(
                    message: String(localized: "Herdr couldn't remove this worktree because it has checked-out submodules. Forcing the removal deletes \(checkoutPath) and any uncommitted changes in it, so check its Changes first. To force it, run on the Host: \(command)"),
                    offersChanges: true,
                    command: command)
            }
        case Self.forceRequiredCode:
            self.init(
                message: String(localized: "Herdr couldn't remove this worktree because it has modified or untracked files. Commit or discard those changes on the Host, then retry."),
                offersChanges: true)
        case "not_linked_worktree":
            self.init(message: String(localized: "Herdr couldn't remove this worktree because the workspace is not a linked worktree."))
        case "workspace_not_found":
            self.init(message: String(localized: "Herdr couldn't remove this worktree because the workspace is no longer on the Host."))
        default:
            self.init(message: String(localized: "Herdr couldn't remove this worktree: \(serverMessage)"))
        }
    }
}

/// Sequences Show Changes so the Worktree sheet finishes dismissing before
/// Changes opens. Back builds a new handoff with nothing pending, and the
/// sheet state is created with Agent detail, so the sheet stays closed.
package final class WorktreeChangesHandoff {
    /// The Worktree directory waiting for the sheet to finish dismissing.
    package private(set) var pendingDirectory: String?

    package init() {}

    /// Remembers `directory` and reports that the sheet is no longer
    /// presented. Does not open Changes; the sheet's `onDismiss` does.
    package func stage(_ directory: String) -> Bool {
        pendingDirectory = directory
        return false
    }

    /// The sheet's `onDismiss`. Opens Changes only for a directory staged
    /// by Show Changes, then forgets it. Done, a swipe, or a completed
    /// removal opens nothing.
    package func openChangesAfterDismissal(open: (String) -> Void) {
        guard let directory = pendingDirectory else { return }
        pendingDirectory = nil
        open(directory)
    }
}
