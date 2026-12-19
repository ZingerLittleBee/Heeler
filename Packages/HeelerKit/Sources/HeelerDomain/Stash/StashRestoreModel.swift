import Foundation
import Observation
import HeelerCore

@MainActor
@Observable
package final class StashRestoreModel {
    package enum Outcome: Equatable {
        case restoring
        case restored(workspace: String?)
        case alreadyOpen
        case missing
        case failed(String)
    }

    package let console: ConsoleStore
    private let hosts: [Host]
    package private(set) var outcomes: [UUID: [ResumableConversation.ID: Outcome]] = [:]
    package private(set) var restoringID: UUID?

    package init(hosts: [Host], console: ConsoleStore) {
        self.hosts = hosts
        self.console = console
    }

    package func restoredCount(in stash: Stash) -> Int {
        stash.agents.filter { outcomes[stash.id]?[$0.id].map(Self.isBack) == true }.count
    }

    package func attempted(_ stash: Stash) -> Bool {
        !(outcomes[stash.id] ?? [:]).isEmpty && restoringID != stash.id
    }

    private static func isBack(_ outcome: Outcome) -> Bool {
        switch outcome {
        case .restored, .alreadyOpen: true
        default: false
        }
    }

    package func restoreAll(_ stash: Stash) async {
        guard restoringID == nil else { return }
        restoringID = stash.id
        defer { restoringID = nil }
        outcomes[stash.id] = [:]
        let store = ResumeConversationStore(hosts: hosts, console: console)
        store.selectedHostConnection = stash.hostConnection
        await store.load()
        for agent in stash.agents {
            guard let conversation = agent.conversation else {
                outcomes[stash.id]?[agent.id] = .failed(String(localized: "Heeler can't resume this program."))
                continue
            }
            outcomes[stash.id]?[agent.id] = .restoring
            let listed = ListedConversation(conversation: conversation, root: conversation.accountDirectory ?? "")
            guard let hostID = store.selectedServerID else {
                outcomes[stash.id]?[agent.id] = .failed(String(localized: "The Host isn't connected."))
                continue
            }
            if await console.conversationHolders(on: hostID)[listed.id] != nil {
                outcomes[stash.id]?[agent.id] = .alreadyOpen
                continue
            }
            if case .missing = await store.preview(listed) {
                outcomes[stash.id]?[agent.id] = .missing
                continue
            }
            store.resetResumeState()
            await store.resume(listed)
            switch store.resumeState {
            case .started(let id):
                let workspace = console.agents.first { $0.id == id }?.workspaceLabel
                outcomes[stash.id]?[agent.id] = .restored(workspace: workspace)
            case .failed(_, let message):
                outcomes[stash.id]?[agent.id] = .failed(message)
            case .confirmingDirectory(_, let directory):
                store.cancelDirectoryRecreation()
                outcomes[stash.id]?[agent.id] = .failed(
                    String(localized: "Its folder \(directory) is no longer on the Host."))
            default:
                outcomes[stash.id]?[agent.id] = .failed(String(localized: "Couldn't resume this conversation."))
            }
        }
        store.resetResumeState()
    }

    package func remove(_ agent: StashedAgent, from stash: Stash) {
        console.stashes.removeAgents([agent.id], from: stash.id)
        outcomes[stash.id]?[agent.id] = nil
    }

    package func delete(_ stash: Stash) {
        console.stashes.remove(stash.id)
        outcomes[stash.id] = nil
    }
}
