import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerTransport
import HeelerCoreTestSupport

@Suite("Remembered Host facts")
struct RememberedHostFactsTests {
    /// Each connection's settings are built afresh from the Host, so the
    /// facts must come from one place that outlives them.
    @Test("settings for one account's herdr endpoint share its facts")
    func settingsShareFactsPerEndpoint() {
        let registry = RememberedHostFactsRegistry()
        let host = Host(address: "box.example", username: "dev")
        let facts = Self.settings(host, registry).rememberedFacts

        #expect(facts != nil)
        #expect(Self.settings(host, registry).rememberedFacts === facts)
        // Another catalog entry for the same account and endpoint.
        #expect(Self.settings(Host(address: "box.example", username: "dev"), registry).rememberedFacts === facts)
    }

    @Test("another account, machine or herdr session keeps facts of its own")
    func otherEndpointsKeepTheirOwnFacts() {
        let registry = RememberedHostFactsRegistry()
        let facts = Self.settings(Host(address: "box.example", username: "dev"), registry).rememberedFacts

        for other in [
            Host(address: "box.example", username: "ops"),
            Host(address: "other.example", username: "dev"),
            Host(address: "box.example", username: "dev", sessionName: "work"),
        ] {
            #expect(Self.settings(other, registry).rememberedFacts !== facts)
        }
    }

    /// Two requests can start from the same remembered home and both miss
    /// its socket. The first reads the home again and remembers it; the late
    /// miss of the second must not erase that newer read of the same path.
    @Test("a late miss cannot erase a later read of the same home")
    func lateMissKeepsALaterReadOfTheSameHome() throws {
        let facts = RememberedHostFacts(home: "/home/dev")
        let first = try #require(facts.rememberedHome)
        let second = try #require(facts.rememberedHome)

        facts.forget(first)
        #expect(facts.home == nil)
        facts.remember(home: "/home/dev")
        facts.forget(second)
        #expect(facts.home == "/home/dev")
    }

    /// A plugin list that names no enabled Heeler plugin ends the remembered
    /// id, unless another connection has since found a newer one.
    @Test("a plugin id is forgotten only while it is the one observed")
    func pluginIDIsForgottenOnlyWhileObserved() {
        let facts = RememberedHostFacts()
        facts.remember(pluginID: "heeler")
        facts.forget(pluginID: "herdr-mobile.pairing")
        #expect(facts.pluginID == "heeler")
        facts.forget(pluginID: "heeler")
        #expect(facts.pluginID == nil)
    }

    private static func settings(_ host: Host, _ registry: RememberedHostFactsRegistry) -> SSHTransportSettings {
        SSHTransportSettings(
            host: host, credentials: .password("unused"),
            hostKeyPolicy: HostKeyPolicy(knownHosts: InMemoryKnownHostsStore()) { _ in false },
            rememberedFacts: registry)
    }
}
