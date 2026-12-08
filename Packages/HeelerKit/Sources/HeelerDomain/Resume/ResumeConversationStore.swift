import Foundation
import Observation
import HeelerCore
import HeelerChatCore

@MainActor
@Observable
package final class ResumeConversationStore {
    package enum Listing: Equatable {
        case loading
        case listed([ListedConversation])
        case failed(String)
    }

    package enum Availability: Equatable {
        case noHost
        case cannotStart(String)
        case notConnected
        case checking
        case unreadable
        case reads([ResumableProgram])
    }

    package enum ResumeState: Equatable {
        case idle
        case resuming(ListedConversation.ID)
        case confirmingDirectory(ListedConversation.ID, String)
        case failed(ListedConversation.ID, String)
        case started(ConsoleAgent.ID)
    }

    package struct ConversationGroup: Identifiable, Equatable {
        package enum Kind: Hashable {
            case directory(String)
            case antigravity
            case noDirectory
        }

        package let kind: Kind
        package let conversations: [ListedConversation]

        package var id: Kind { kind }

        package init(
            kind: Kind,
            conversations: [ListedConversation]
        ) {
            self.kind = kind
            self.conversations = conversations
        }
    }

    package struct PlatformKey: Hashable {
        package let hostID: Host.ID?
        package let isConnected: Bool

        package init(
            hostID: Host.ID?,
            isConnected: Bool
        ) {
            self.hostID = hostID
            self.isConnected = isConnected
        }
    }

    package struct LoadKey: Hashable {
        package let hostID: Host.ID?
        package let programs: [ResumableProgram]
        package let generation: Int

        package init(
            hostID: Host.ID?,
            programs: [ResumableProgram],
            generation: Int
        ) {
            self.hostID = hostID
            self.programs = programs
            self.generation = generation
        }
    }

    package let console: ConsoleStore
    package private(set) var hosts: [Host]
    @ObservationIgnored private let recents = RecentLaunchStore()

    package var selectedHostID: Host.ID? {
        didSet {
            guard selectedHostID != oldValue else { return }
            listings = [:]
            holders = [:]
            accountNames = [:]
            readTitles = [:]
            home = nil
            programFilter = nil
            resumeState = .idle
        }
    }

    package var searchText = ""
    package var programFilter: ResumableProgram?
    package private(set) var listings: [ResumableProgram: Listing] = [:]
    package private(set) var holders: [ResumableConversation.ID: ConsoleAgent] = [:]
    package private(set) var accountNames: [String: String] = [:]
    package private(set) var readTitles: [ResumableConversation.ID: String] = [:]
    package private(set) var isReadingTitles = false
    package private(set) var home: String?
    package private(set) var resumeState: ResumeState = .idle
    private var loadGeneration = 0
    private var checkedPlatforms: Set<Host.ID> = []

    package init(hosts: [Host], console: ConsoleStore) {
        self.hosts = hosts
        self.console = console
        let choices = LaunchHostChoice.grouped(hosts)
        selectedHostID =
            recents.preferredHostID(in: hosts) ?? (choices.count == 1 ? choices.first?.servers.first?.id : nil)
    }

    package var hostChoices: [LaunchHostChoice] { LaunchHostChoice.grouped(hosts) }

    package var selectedHostChoice: LaunchHostChoice? {
        guard let selectedHostID else { return nil }
        return hostChoices.first { choice in choice.servers.contains { $0.id == selectedHostID } }
    }

    package var serversForSelectedHost: [Host] { selectedHostChoice?.servers ?? [] }

    package var offersServerChoice: Bool { serversForSelectedHost.count > 1 }

    package var selectedHostConnection: HostMachine.Connection? {
        get { selectedHostChoice?.id }
        set {
            guard let newValue else {
                selectedHostID = nil
                return
            }
            guard let choice = hostChoices.first(where: { $0.id == newValue }), selectedHostChoice?.id != newValue
            else { return }
            selectedHostID = recents.preferredHostID(in: choice.servers) ?? choice.servers.first?.id
        }
    }

    package func updateHosts(_ next: [Host]) {
        guard next != hosts else { return }
        hosts = next
        if let selectedHostID, !next.contains(where: { $0.id == selectedHostID }) {
            self.selectedHostID = nil
        }
    }

    package var availability: Availability {
        guard let hostID = selectedHostID, let host = hosts.first(where: { $0.id == hostID }) else { return .noHost }
        let capabilities = console.capabilities(for: host)
        if let message = capabilities.rexAgentLaunchUnavailable { return .cannotStart(message) }
        guard capabilities.startsAgents else {
            return .cannotStart(String(localized: "This Host can't start Agents right now."))
        }
        let programs = ResumableProgram.allCases.filter { console.readsConversations(of: $0.chatProgram, on: hostID) }
        if !programs.isEmpty { return .reads(programs) }
        guard console.hostStatuses[hostID] == .connected else { return .notConnected }
        return console.knowsHostPlatform(hostID) || checkedPlatforms.contains(hostID) ? .unreadable : .checking
    }

    package var platformKey: PlatformKey {
        PlatformKey(hostID: selectedHostID, isConnected: selectedHostID.map { console.hostStatuses[$0] == .connected } ?? false)
    }

    package func checkPlatform() async {
        guard let hostID = selectedHostID, console.hostStatuses[hostID] == .connected else { return }
        await console.resolveHostPlatform(hostID)
        guard !Task.isCancelled else { return }
        checkedPlatforms.insert(hostID)
    }

    package var loadKey: LoadKey {
        let programs: [ResumableProgram] =
            switch availability {
            case .reads(let programs): programs
            case .noHost, .cannotStart, .notConnected, .checking, .unreadable: []
            }
        return LoadKey(hostID: selectedHostID, programs: programs, generation: loadGeneration)
    }

    package func load() async {
        guard let hostID = selectedHostID, case .reads(let programs) = availability else {
            listings = [:]
            return
        }
        listings = Dictionary(uniqueKeysWithValues: programs.map { ($0, Listing.loading) })
        let reader = HostConversationReader(files: console.chatHostFiles(for: hostID))
        let scanned = await reader.scannedConversations(of: programs)
        for (program, result) in scanned {
            finish(program, with: result, on: hostID)
        }
        guard !Task.isCancelled, selectedHostID == hostID else { return }
        await withTaskGroup(of: Void.self) { group in
            for program in programs where scanned[program] == nil {
                group.addTask { [weak self] in
                    let result: Result<[ListedConversation], any Error>
                    do {
                        result = .success(try await reader.conversations(of: program))
                    } catch {
                        result = .failure(error)
                    }
                    await self?.finish(program, with: result, on: hostID)
                }
            }
        }
    }

    private func finish(
        _ program: ResumableProgram, with result: Result<[ListedConversation], any Error>, on hostID: Host.ID
    ) {
        guard !Task.isCancelled, selectedHostID == hostID else { return }
        switch result {
        case .success(let conversations): listings[program] = .listed(conversations)
        case .failure(let error): listings[program] = .failed(Self.message(for: error))
        }
    }

    package func loadDetails() async {
        guard let hostID = selectedHostID else { return }
        let found = await console.conversationHolders(on: hostID)
        guard !Task.isCancelled, selectedHostID == hostID else { return }
        holders = found
        let home = try? await console.chatHostFiles(for: hostID).home()
        guard !Task.isCancelled, selectedHostID == hostID else { return }
        self.home = home
        let accounts = console.hostAccountsStore(for: hostID)
        try? await accounts.load()
        guard !Task.isCancelled, selectedHostID == hostID else { return }
        var names: [String: String] = [:]
        for program in ResumableProgram.allCases {
            for account in accounts.file.accounts(for: program.agentKind) {
                names[Self.trimmed(account.directory)] = account.name
            }
        }
        accountNames = names
    }

    package func reload() {
        loadGeneration += 1
    }

    private static func message(for error: any Error) -> String {
        if let failure = error as? TransportError { return failure.presentation.message }
        if let failure = error as? ChatSourceUnavailable { return failure.reason.explanation }
        return error.localizedDescription
    }

    private static func trimmed(_ directory: String) -> String {
        var directory = directory
        while directory.count > 1, directory.hasSuffix("/") { directory.removeLast() }
        return directory
    }

    package var isLoading: Bool { listings.values.contains(.loading) }

    package struct ProgramFailure: Identifiable, Equatable {
        package let program: ResumableProgram
        package let message: String

        package var id: ResumableProgram { program }

        package init(
            program: ResumableProgram,
            message: String
        ) {
            self.program = program
            self.message = message
        }
    }

    package var failures: [ProgramFailure] {
        ResumableProgram.allCases.compactMap { program in
            guard case .failed(let message) = listings[program] else { return nil }
            return ProgramFailure(program: program, message: message)
        }
    }

    package var programsWithConversations: [ResumableProgram] {
        ResumableProgram.allCases.filter { program in
            guard case .listed(let conversations) = listings[program] else { return false }
            return !conversations.isEmpty
        }
    }

    package var hasConversations: Bool { !programsWithConversations.isEmpty }

    package var groups: [ConversationGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = ResumableProgram.allCases
            .filter { programFilter == nil || programFilter == $0 }
            .flatMap { program -> [ListedConversation] in
                guard case .listed(let conversations) = listings[program] else { return [] }
                return conversations
            }
            .filter { query.isEmpty || matches($0, query) }
            .sorted { ($0.conversation.modified ?? .distantPast) > ($1.conversation.modified ?? .distantPast) }
        var order: [ConversationGroup.Kind] = []
        var members: [ConversationGroup.Kind: [ListedConversation]] = [:]
        for listed in shown {
            let kind = Self.groupKind(of: listed)
            if members[kind] == nil { order.append(kind) }
            members[kind, default: []].append(listed)
        }
        return order.map { ConversationGroup(kind: $0, conversations: members[$0] ?? []) }
    }

    private static func groupKind(of listed: ListedConversation) -> ConversationGroup.Kind {
        guard listed.conversation.program.keepsDirectory else { return .antigravity }
        guard let directory = listed.conversation.directory else { return .noDirectory }
        return .directory(trimmed(directory))
    }

    package func title(of listed: ListedConversation) -> String {
        if let title = listed.conversation.title, !title.isEmpty { return title }
        if let title = readTitles[listed.id], !title.isEmpty { return title }
        return ChatCandidateCopy.untitledConversation(listed.conversation.sessionID)
    }

    package func readTitle(of listed: ListedConversation) async {
        guard listed.conversation.title?.isEmpty != false, readTitles[listed.id] == nil,
            listed.conversation.program != .amp, let hostID = selectedHostID, let host = hosts.first(where: { $0.id == hostID }),
            let adapter = console.chatTranscriptAdapter(for: listed.conversation.program.chatProgram)
        else { return }
        let reference = ConversationReference(
            program: listed.conversation.program.chatProgram, sessionID: listed.conversation.sessionID)
        let title = await ChatSwitchList.readTitle(
            reference,
            cacheKey: ChatCacheKey(hostID: hostID, socketLocation: host.socketLocation, reference: reference),
            files: console.chatHostFiles(for: hostID), adapter: adapter, transcriptRoot: listed.root,
            directories: listed.conversation.directory.map { [$0] } ?? [], context: ChatProjectionContext(),
            now: { Date() })
        guard !Task.isCancelled, selectedHostID == hostID else { return }
        readTitles[listed.id] = title ?? ""
    }

    package var searchesUntitled: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isLoading
    }

    package func readUntitledTitles() async {
        guard searchesUntitled else {
            isReadingTitles = false
            return
        }
        var pending = ResumableProgram.allCases
            .flatMap { program -> [ListedConversation] in
                guard case .listed(let conversations) = listings[program] else { return [] }
                return conversations
            }
            .filter { $0.conversation.title?.isEmpty != false && readTitles[$0.id] == nil }[...]
        isReadingTitles = !pending.isEmpty
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<Self.concurrentTitleReads {
                guard let listed = pending.popFirst() else { break }
                group.addTask { await self.readTitle(of: listed) }
            }
            while await group.next() != nil, let listed = pending.popFirst() {
                group.addTask { await self.readTitle(of: listed) }
            }
        }
        if !Task.isCancelled { isReadingTitles = false }
    }

    private static let concurrentTitleReads = 4

    package func displayPath(_ path: String) -> String {
        RemoteHostPath.abbreviatingHome(path, home: home)
    }

    package func accountName(of listed: ListedConversation) -> String? {
        guard let directory = listed.conversation.accountDirectory else { return nil }
        return accountNames[Self.trimmed(directory)] ?? displayPath(directory)
    }

    package func holder(of listed: ListedConversation) -> ConsoleAgent? {
        holders[listed.id]
    }

    private func matches(_ listed: ListedConversation, _ query: String) -> Bool {
        [
            title(of: listed), listed.conversation.directory.map(displayPath), accountName(of: listed),
            listed.conversation.program.displayName, listed.conversation.sessionID,
        ]
        .compactMap { $0 }
        .contains { $0.localizedStandardContains(query) }
    }

    package func preview(_ listed: ListedConversation) async -> ChatCandidatePreview {
        let program = listed.conversation.program.chatProgram
        if program == .amp {
            return .unreadable(
                String(localized: "Heeler reads an Amp thread through the Amp that has it open, so this one shows once it resumes."))
        }
        guard let hostID = selectedHostID, let host = hosts.first(where: { $0.id == hostID }),
            let adapter = console.chatTranscriptAdapter(for: program)
        else { return .unreadable(String(localized: "Heeler can't read this conversation on this Host.")) }
        let reference = ConversationReference(program: program, sessionID: listed.conversation.sessionID)
        var files = console.chatHostFiles(for: hostID)
        if program == .opencode, let query = files.queryOpenCode {
            files.queryOpenCode = { sent in
                var closed = sent
                closed.readsClosedStore = true
                return try await query(closed)
            }
        }
        return await ChatCandidatePreview.read(
            reference,
            cacheKey: ChatCacheKey(hostID: hostID, socketLocation: host.socketLocation, reference: reference),
            files: files, adapter: adapter, transcriptRoot: listed.root,
            directories: listed.conversation.directory.map { [$0] } ?? [], context: ChatProjectionContext(),
            now: { Date() })
    }

    package var isResuming: Bool {
        if case .resuming = resumeState { return true }
        return false
    }

    package func placement(for listed: ListedConversation) -> ResumePlacement? {
        guard let selectedHostID else { return nil }
        return console.resumePlacement(for: listed.conversation, on: selectedHostID, home: home)
    }

    package var workspaces: [ConsoleWorkspace] {
        guard let selectedHostID else { return [] }
        return console.workspaces(for: selectedHostID)
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
    }

    package func workspaceLabel(_ id: String) -> String? {
        guard let selectedHostID else { return nil }
        return console.workspaces(for: selectedHostID).first { $0.id == id }?.label
    }

    package var defaultWorkspaceID: String? {
        guard let selectedHostID else { return nil }
        let ids = workspaces.map(\.id)
        if let remembered = recents.workspaceID(for: selectedHostID), ids.contains(remembered) { return remembered }
        return ids.first
    }

    package func cancelDirectoryRecreation() {
        guard case .confirmingDirectory = resumeState else { return }
        resumeState = .idle
    }

    private func directoryIsMissing(_ directory: String, on hostID: Host.ID) async -> Bool {
        do {
            return try await console.chatHostFiles(for: hostID).status(directory) == nil
        } catch {
            return false
        }
    }

    package func resume(
        _ listed: ListedConversation, inWorkspace workspaceID: String? = nil, recreatingDirectory: Bool = false
    ) async {
        guard let hostID = selectedHostID, !isResuming else { return }
        let kind = listed.conversation.program.agentKind
        resumeState = .resuming(listed.id)
        do {
            let placement: ResumePlacement
            if listed.conversation.program.keepsDirectory {
                guard let resolved = console.resumePlacement(for: listed.conversation, on: hostID, home: home) else {
                    resumeState = .idle
                    return
                }
                if let directory = resolved.directory {
                    if recreatingDirectory {
                        try await console.makeRemoteDirectory(at: directory, on: hostID)
                    } else if await directoryIsMissing(directory, on: hostID) {
                        guard resumeState == .resuming(listed.id), selectedHostID == hostID else { return }
                        resumeState = .confirmingDirectory(listed.id, directory)
                        return
                    }
                }
                placement = resolved
            } else if let workspaceID, let workspace = console.workspaces(for: hostID).first(where: { $0.id == workspaceID }) {
                placement = .workspace(id: workspaceID, directory: workspace.launchDirectory ?? workspace.checkoutPath)
            } else {
                placement = .newWorkspace(directory: try await console.remoteHomeDirectory(on: hostID))
            }
            let agent = try await console.resume(listed.conversation, at: placement, on: hostID)
            recents.rememberHost(hostID)
            if case .workspace(let id, _) = placement {
                recents.rememberWorkspace(id, for: hostID)
            } else {
                recents.rememberWorkspace(agent.workspaceID, for: hostID)
            }
            let startedID = ConsoleAgent.ID(hostID: hostID, paneID: agent.paneID)
            await console.waitForAgent(startedID)
            if let exit = console.programExit(of: startedID) {
                resumeState = .failed(
                    listed.id, StartAgentStore.launchFailureMessage(for: ProgramEndedAtLaunch(exit: exit), starting: kind))
            } else {
                resumeState = .started(startedID)
            }
        } catch {
            resumeState = .failed(listed.id, StartAgentStore.launchFailureMessage(for: error, starting: kind))
        }
    }
}
