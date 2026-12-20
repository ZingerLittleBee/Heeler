import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerDomainTestSupport

@Suite("Host merge")
@MainActor
struct HostMergeTests {
    private let key = HostKeyFingerprint(digest: Data(repeating: 7, count: 32), algorithm: "ssh-ed25519")
    private let otherKey = HostKeyFingerprint(digest: Data(repeating: 9, count: 32), algorithm: "ssh-ed25519")

    private func lan(_ kind: ServerKind = .herdrTUI) -> Host {
        Host(name: "Studio", username: "me", serverKind: kind, routes: [HostRoute(address: "192.168.1.20")])
    }

    private func tailscale(_ kind: ServerKind = .herdrTUI, username: String = "me") -> Host {
        Host(name: "Studio (Tailscale)", username: username, serverKind: kind,
            routes: [HostRoute(address: "studio.tail1234.ts.net")])
    }

    private func trusted(_ pairs: [(Host, HostKeyFingerprint)]) -> [Host.ID: Set<HostKeyFingerprint>] {
        Dictionary(uniqueKeysWithValues: pairs.map { ($0.0.id, [$0.1]) })
    }

    @Test func hostsSharingATrustedKeyAndAccountAreProposed() {
        let first = lan()
        let second = tailscale()
        let proposals = HostMergeFinder.proposals(
            machines: HostMachine.grouped([first, second]), trustedKeys: trusted([(first, key), (second, key)]))
        #expect(proposals.count == 1)
        #expect(proposals.first?.keep.members.map(\.id) == [first.id])
        #expect(proposals.first?.fold.members.map(\.id) == [second.id])
    }

    @Test func differentKeysAccountsOrSignInsAreNotProposed() {
        let first = lan()
        let machines = { (second: Host) in HostMachine.grouped([first, second]) }
        let differentKey = tailscale()
        #expect(
            HostMergeFinder.proposals(
                machines: machines(differentKey), trustedKeys: trusted([(first, key), (differentKey, otherKey)]))
                .isEmpty)
        let differentAccount = tailscale(username: "root")
        #expect(
            HostMergeFinder.proposals(
                machines: machines(differentAccount),
                trustedKeys: trusted([(first, key), (differentAccount, key)])
            ).isEmpty)
        let noKeyYet = tailscale()
        #expect(
            HostMergeFinder.proposals(machines: machines(noKeyYet), trustedKeys: trusted([(first, key)])).isEmpty)
    }

    @Test func theHostWithANotificationKeyIsKept() {
        let first = lan()
        let second = tailscale()
        let proposals = HostMergeFinder.proposals(
            machines: HostMachine.grouped([first, second]), trustedKeys: trusted([(first, key), (second, key)]),
            hasNotificationKey: { $0 == second.id })
        #expect(proposals.first?.keep.members.map(\.id) == [second.id])
    }

    @Test func aDismissedPairIsNotProposedAgain() throws {
        let first = lan()
        let second = tailscale()
        let machines = HostMachine.grouped([first, second])
        let keys = trusted([(first, key), (second, key)])
        let proposal = try #require(HostMergeFinder.proposals(machines: machines, trustedKeys: keys).first)
        #expect(
            HostMergeFinder.proposals(machines: machines, trustedKeys: keys, dismissed: [proposal.dismissalKey])
                .isEmpty)
    }

    @Test func theSameServerFoldsAndANewServerIsAdopted() throws {
        let kept = lan()
        let folded = tailscale()
        let tmux = Host(
            name: "Studio (Tailscale)", username: "me", serverKind: .tmux,
            routes: [HostRoute(address: "studio.tail1234.ts.net")])
        let plan = HostMergePlan(
            keep: HostMachine(id: .init(kept), members: [kept]),
            fold: HostMachine(id: .init(folded), members: [folded, tmux]))
        #expect(plan.folds == [.init(from: folded.id, into: kept.id)])
        #expect(plan.survivors == [kept.id, tmux.id])
        #expect(plan.routes.map(\.address) == ["192.168.1.20", "studio.tail1234.ts.net"])
        #expect(plan.name == "Studio")
    }

    @Test func aRouteBothHostsHaveIsKeptOnce() {
        let kept = lan()
        let folded = Host(
            name: "Copy", username: "me", routes: [HostRoute(address: "192.168.1.20"), HostRoute(address: "box.local")])
        let plan = HostMergePlan(
            keep: HostMachine(id: .init(kept), members: [kept]),
            fold: HostMachine(id: .init(folded), members: [folded]))
        #expect(plan.routes.map(\.address) == ["192.168.1.20", "box.local"])
    }

    @Test func mergingLeavesOneHostWithBothRoutesAndMovesWhatTheFoldedHostKept() async throws {
        let first = lan()
        let second = tailscale()
        let store = HostStore(volatileHosts: [first, second])
        let knownHosts = InMemoryKnownHostsStore()
        for host in [first, second] {
            await knownHosts.replaceTrust(ofHost: host.id, with: [key])
        }
        let defaults = UserDefaults(suiteName: "host-merge-\(UUID().uuidString)")!
        let merge = HostMergeStore(store: store, defaults: defaults)
        var moved: [(Host.ID, Host.ID)] = []
        let dependencies = HostMergeDependencies(
            knownHosts: knownHosts, moveRecords: { moved.append(($0, $1)) })
        await merge.refresh(dependencies: dependencies)
        let proposal = try #require(merge.proposal)

        let didMerge = await merge.merge(proposal, dependencies: dependencies)

        #expect(didMerge)
        #expect(store.hosts.map(\.id) == [first.id])
        #expect(store.hosts.first?.routes.map(\.address) == ["192.168.1.20", "studio.tail1234.ts.net"])
        #expect(moved.count == 1 && moved[0].0 == second.id && moved[0].1 == first.id)
        #expect(merge.proposal == nil)
    }

    @Test func notNowIsRememberedAcrossRefreshes() async throws {
        let first = lan()
        let second = tailscale()
        let store = HostStore(volatileHosts: [first, second])
        let knownHosts = InMemoryKnownHostsStore()
        for host in [first, second] { await knownHosts.replaceTrust(ofHost: host.id, with: [key]) }
        let defaults = UserDefaults(suiteName: "host-merge-\(UUID().uuidString)")!
        let dependencies = HostMergeDependencies(knownHosts: knownHosts)
        let merge = HostMergeStore(store: store, defaults: defaults)
        await merge.refresh(dependencies: dependencies)
        merge.dismiss(try #require(merge.proposal))
        let again = HostMergeStore(store: store, defaults: defaults)
        await again.refresh(dependencies: dependencies)
        #expect(again.proposal == nil)
    }

    private static func document(_ key: ChatCacheKey, title: String) -> ChatCacheDocument {
        ChatCacheDocument(
            key: key, adapterRevision: 1, transcriptPath: "/tmp/t.jsonl", head: Data(), coverageStart: 0,
            coverageEnd: 10, reachedStart: true, title: title, entries: [], savedAt: Date())
    }

    @Test func pinsLayoutsAndDraftsMoveToTheKeptHost() throws {
        let from = UUID()
        let into = UUID()
        let defaults = UserDefaults(suiteName: "host-merge-\(UUID().uuidString)")!
        let pins = PinnedAgentsStore(defaults: defaults, isProtectedDataAvailable: { true })
        pins.togglePin(hostID: from, paneID: "w1:p1")
        pins.togglePin(hostID: into, paneID: "w1:p2")
        pins.moveHost(from: from, to: into)
        #expect(pins.pinnedPaneIDs(for: from).isEmpty)
        #expect(Set(pins.pinnedPaneIDs(for: into)) == ["w1:p1", "w1:p2"])

        let unsent = UnsentTextStore()
        let agent = ConsoleAgent.ID(hostID: from, paneID: "w1:p1")
        unsent.text(of: agent).keepDrafts([nil: .init(text: "hello")])
        unsent.moveHost(from: from, to: into)
        #expect(unsent.hostIDs == [into])
    }

    @Test func chatCacheDocumentsMoveWithoutOverwritingTheKeptHosts() async throws {
        let from = UUID()
        let into = UUID()
        let cache = VolatileChatTranscriptCache()
        let movedKey = ChatCacheKey(hostID: from, herdrSession: "", program: .claude, conversationID: "a")
        let sharedFrom = ChatCacheKey(hostID: from, herdrSession: "", program: .claude, conversationID: "b")
        let sharedInto = ChatCacheKey(hostID: into, herdrSession: "", program: .claude, conversationID: "b")
        await cache.save(Self.document(movedKey, title: "moved"))
        await cache.save(Self.document(sharedFrom, title: "from"))
        await cache.save(Self.document(sharedInto, title: "kept"))

        await cache.moveHost(from: from, to: into)

        let moved = await cache.load(ChatCacheKey(hostID: into, herdrSession: "", program: .claude, conversationID: "a"))
        let kept = await cache.load(sharedInto)
        guard case .hit(let movedDocument) = moved, case .hit(let keptDocument) = kept else {
            Issue.record("expected hits")
            return
        }
        #expect(movedDocument.title == "moved")
        #expect(keptDocument.title == "kept")
    }
}
