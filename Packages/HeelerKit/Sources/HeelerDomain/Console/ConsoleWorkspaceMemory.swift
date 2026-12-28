import Foundation
import HeelerChatCore
import HeelerCore
import Observation

@MainActor
@Observable
package final class ConsoleWorkspaceMemory {
    private static let defaultsKey = "console-workspace-memory"

    private struct Listing: Codable, Equatable {
        let host: ChatAgentDirectory.HostIdentity
        var workspaces: [ConsoleWorkspace]?
        var branches: [String: CheckoutHead.Branch] = [:]
    }

    private var listings: [Host.ID: Listing]
    @ObservationIgnored private var agentsByHost: [Host.ID: [ConsoleAgent]] = [:]
    @ObservationIgnored private var terminalsByHost: [Host.ID: [ConsoleTerminal]] = [:]
    @ObservationIgnored private var branchReads: [Host.ID: Set<String>] = [:]
    @ObservationIgnored private let defaults: UserDefaults?

    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        let saved = defaults?.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([Listing].self, from: $0) } ?? []
        listings = Dictionary(saved.map { ($0.host.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    package func workspaces(on host: Host) -> [ConsoleWorkspace]? { listing(on: host)?.workspaces }
    package func agents(on hostID: Host.ID) -> [ConsoleAgent] { agentsByHost[hostID] ?? [] }
    package func terminals(on hostID: Host.ID) -> [ConsoleTerminal] { terminalsByHost[hostID] ?? [] }

    package func branch(on host: Host, atCheckoutPath path: String) -> CheckoutHead.Branch? {
        listing(on: host)?.branches[path]
    }

    package func record(
        _ workspaces: [ConsoleWorkspace], agents: [ConsoleAgent], terminals: [ConsoleTerminal], on host: Host
    ) {
        agentsByHost[host.id] = agents
        terminalsByHost[host.id] = terminals
        var listing = listing(on: host) ?? Listing(host: Self.identity(of: host))
        guard listing.workspaces != workspaces else { return }
        listing.workspaces = workspaces
        let read = branchReads[host.id] ?? []
        let listed = Set(
            workspaces.flatMap { [$0.checkout?.checkoutPath, $0.checkout?.repoRoot, $0.launchDirectory] }
                .compactMap { $0 })
        listing.branches = listing.branches.filter { read.contains($0.key) || listed.contains($0.key) }
        listings[host.id] = listing
        persist()
    }

    package func readBranch(
        on host: Host, atCheckoutPath path: String, isLinkedWorktree: Bool, using reader: SessionFileReader
    ) async {
        var head = (file: ".git/HEAD", directory: path)
        if isLinkedWorktree {
            guard let pointer = await Self.text(of: ".git", in: path, using: reader),
                let directory = Self.gitDirectory(inPointer: pointer)
            else { return }
            head = (file: "HEAD", directory: directory)
        }
        guard let text = await Self.text(of: head.file, in: head.directory, using: reader),
            let branch = Self.branch(inHead: text)
        else { return }
        branchReads[host.id, default: []].insert(path)
        var listing = listing(on: host) ?? Listing(host: Self.identity(of: host))
        guard listing.branches[path] != branch else { return }
        listing.branches[path] = branch
        listings[host.id] = listing
        persist()
    }

    package func forgetRows(on hostID: Host.ID) {
        agentsByHost[hostID] = nil
        terminalsByHost[hostID] = nil
        branchReads[hostID] = nil
    }

    package func forgetWorkspaces(on hostID: Host.ID) {
        agentsByHost[hostID] = nil
        terminalsByHost[hostID] = nil
        guard listings[hostID]?.workspaces != nil else { return }
        listings[hostID]?.workspaces = nil
        persist()
    }

    package func remove(_ hostID: Host.ID) {
        forgetRows(on: hostID)
        guard listings.removeValue(forKey: hostID) != nil else { return }
        persist()
    }

    private func listing(on host: Host) -> Listing? {
        guard let listing = listings[host.id], listing.host.admits(Self.identity(of: host)) else { return nil }
        return listing
    }

    private func persist() {
        guard let defaults else { return }
        let sorted = listings.values.sorted { $0.host.id.uuidString < $1.host.id.uuidString }
        guard let data = try? JSONEncoder().encode(sorted) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    private static func identity(of host: Host) -> ChatAgentDirectory.HostIdentity {
        ChatAgentDirectory.HostIdentity(host, hostKeys: [])
    }

    private nonisolated static func text(
        of file: String, in directory: String, using reader: SessionFileReader
    ) async -> String? {
        guard let range = RemoteFileRange(relativePath: file, within: directory, maxBytes: 4_096),
            let slice = try? await reader(range), slice.length != nil
        else { return nil }
        return String(decoding: slice.data, as: UTF8.self)
    }

    package nonisolated static func gitDirectory(inPointer text: String) -> String? {
        let prefix = "gitdir: "
        guard text.hasPrefix(prefix) else { return nil }
        let directory = text.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return directory.isEmpty ? nil : directory
    }

    package nonisolated static func branch(inHead text: String) -> CheckoutHead.Branch? {
        let head = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "ref: refs/heads/"
        if head.hasPrefix(prefix) {
            let name = String(head.dropFirst(prefix.count))
            return name.isEmpty ? nil : .named(name)
        }
        return head.count >= 40 && head.allSatisfy(\.isHexDigit) ? .detached : nil
    }
}
