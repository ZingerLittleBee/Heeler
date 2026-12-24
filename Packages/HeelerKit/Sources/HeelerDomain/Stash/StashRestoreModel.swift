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
        if let serverID = stash.serverID,
            store.serversForSelectedHost.contains(where: { $0.id == serverID })
        {
            store.selectedServerID = serverID
        }
        await store.load()
        await store.loadDetails()
        for agent in stash.agents {
            guard let conversation = agent.conversation else {
                outcomes[stash.id]?[agent.id] = .failed(String(localized: "Heeler can't resume this program."))
                continue
            }
            outcomes[stash.id]?[agent.id] = .restoring
            let listed = listedConversation(for: agent, fallback: conversation, in: store)
            guard let hostID = store.selectedServerID else {
                outcomes[stash.id]?[agent.id] = .failed(String(localized: "The Host isn't connected."))
                continue
            }
            if await isOpenOnHost(listed.id, servers: store.serversForSelectedHost) {
                outcomes[stash.id]?[agent.id] = .alreadyOpen
                continue
            }
            if case .missing = await store.preview(listed) {
                outcomes[stash.id]?[agent.id] = .missing
                continue
            }
            store.resetResumeState()
            if listed.conversation.program.keepsDirectory {
                await store.resume(listed)
            } else if let directory = [agent.directory, listed.conversation.directory]
                .compactMap({ $0 })
                .first(where: { !$0.isEmpty })
            {
                switch console.resumePlacement(forDirectory: directory, on: hostID, home: store.home) {
                case .workspace(let workspaceID, _):
                    await store.resume(listed, inWorkspace: workspaceID)
                case .newWorkspace(let targetDirectory):
                    await store.resume(listed, newWorkspaceDirectory: targetDirectory)
                }
            } else {
                await store.resume(listed)
            }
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

    private func listedConversation(
        for agent: StashedAgent, fallback conversation: ResumableConversation, in store: ResumeConversationStore
    ) -> ListedConversation {
        if case .listed(let rows) = store.listings[conversation.program],
            let matched = rows.first(where: { $0.id == agent.id })
        {
            return matched
        }
        let root =
            ConsoleStore.resumeTranscriptRoot(
                for: conversation.program.chatProgram, accountDirectory: conversation.accountDirectory) ?? ""
        return ListedConversation(conversation: conversation, root: root)
    }

    private func isOpenOnHost(_ id: ResumableConversation.ID, servers: [Host]) async -> Bool {
        for server in servers {
            if await console.conversationHolders(on: server.id)[id] != nil {
                return true
            }
        }
        return false
    }

    package func readTitles(of stashes: [Stash]) async {
        var stores: [HostMachine.Connection: ResumeConversationStore] = [:]
        for stash in stashes {
            let untitled = stash.agents.filter { $0.title?.isEmpty != false && $0.conversation != nil }
            guard !untitled.isEmpty else { continue }
            let store: ResumeConversationStore
            if let known = stores[stash.hostConnection] {
                store = known
            } else {
                store = ResumeConversationStore(hosts: hosts, console: console)
                store.selectedHostConnection = stash.hostConnection
                await store.load()
                stores[stash.hostConnection] = store
            }
            var found: [ResumableConversation.ID: String] = [:]
            for agent in untitled {
                guard let conversation = agent.conversation else { continue }
                let listed = listedConversation(for: agent, fallback: conversation, in: store)
                if let title = listed.conversation.title, !title.isEmpty {
                    found[agent.id] = title
                    continue
                }
                await store.readTitle(of: listed)
                if let title = store.readTitles[listed.id], !title.isEmpty { found[agent.id] = title }
            }
            console.stashes.setTitles(found, in: stash.id)
        }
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
