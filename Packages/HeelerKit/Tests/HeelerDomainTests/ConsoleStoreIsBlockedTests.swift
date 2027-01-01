import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport
import HeelerExtensionCore

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ConsoleStoreIsBlockedTests {
    private let host = Host(address: "box.example", username: "dev", serverKind: .herdrCore)

    private static func report(_ state: String) -> JSONValue {
        .object(["state": .string(state), "app": .string("codex")])
    }

    private static func codex(_ address: String, state: String) -> JSONValue {
        .object([
            "address": .string(address), "cwd": .string("/work/app"), "state": .string("live"),
            "argv": .array([.string("/bin/zsh")]), "keep": .bool(false), "title": .string(""),
            "cols": .number(80), "rows": .number(24), "pid": .number(7), "name": .null, "reason": .null,
            "labels": .object([:]), "turn": .number(0), "reported": .bool(true),
            "foreground": .object([
                "pid": .number(40), "name": .string("codex"), "argv": .array([.string("codex")]),
                "cwd": .string("/work/app"),
            ]),
            "status": report(state),
        ])
    }

    private final class Sequence {
        var last = 1
    }

    private let sequence = Sequence()

    private func status(_ terminal: String, _ state: String) -> Data {
        sequence.last += 1
        return (try? JSONEncoder().encode(JSONValue.object([
            "jsonrpc": .string("2.0"), "method": .string("event"),
            "params": .object([
                "seq": .number(Double(sequence.last)), "type": .string("status"), "terminal": .string(terminal),
                "data": .object(["status": Self.report(state), "records": .object([:]), "reported": .bool(true)]),
            ]),
        ]))) ?? Data()
    }

    private func waitUntil(_ what: String, _ condition: @MainActor () -> Bool) async throws {
        var budget = PollBudget(.seconds(15))
        while budget.hasTimeLeft {
            if condition() { return }
            try await budget.nextPoll()
        }
        if condition() { return }
        Issue.record("Timed out waiting for \(what)")
    }

    private func isBlocked(_ store: ConsoleStore, _ paneID: String) async -> Bool {
        await store.codexRequestHosting(hostID: host.id, paneID: paneID).isBlocked()
    }

    @Test func theHostingAPaneReadsWithAsksWhetherItsOwnAgentIsBlocked() async throws {
        let transport = ScriptedCoreTransport(subscribeResults: [
            .object([
                "seq": .number(1), "channel": .number(1),
                "terminals": .array([Self.codex("t1", state: "blocked"), Self.codex("t2", state: "working")]),
            ])
        ])
        let store = ConsoleStore(
            makeCoreSession: { _ in HerdrCoreHostSession(connect: { transport }, keepalive: nil) },
            coreHostMemory: HerdrCoreHostMemory())
        store.setHosts([host])
        defer { store.setHosts([]) }
        await store.resume()
        try await waitUntil("the first snapshot") { !store.hostsAwaitingSnapshot.contains(host.id) }

        #expect(await isBlocked(store, "t1"))
        #expect(await !isBlocked(store, "t2"))
        #expect(await !isBlocked(store, "gone"))

        await transport.deliver(status("t1", "working"))
        try await waitUntil("t1 working") { store.agents.first { $0.agent.paneID == "t1" }?.agent.status == .working }
        #expect(await !isBlocked(store, "t1"))
        await transport.deliver(status("t2", "blocked"))
        try await waitUntil("t2 blocked") { store.agents.first { $0.agent.paneID == "t2" }?.agent.status == .blocked }
        #expect(await isBlocked(store, "t2"))
    }
}
