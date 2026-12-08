import Foundation
import HeelerCore
import Synchronization

/// What earlier connections to one Host read from it, for the next connection
/// to start from.
///
/// The app closes a Host's connection soon after it goes to the background,
/// so each return opens a new one. A Transport that kept these answers to
/// itself made every new connection ask the Host again before its first
/// request. Neither is trusted on its own: a connection uses the home only to
/// reach the herdr socket, which confirms it by answering and sends it back to
/// the Host when it does not, and uses the plugin id only to ask for that
/// plugin's config dir sooner, never in place of asking.
package final class RememberedHostFacts: Sendable {
    private let state = Mutex<State>(State())

    private struct State {
        var home: RememberedHome?
        var homeReads: UInt64 = 0
        var pluginID: String?
    }

    /// One read of the Host's home. Each read is its own observation, even
    /// of the same path, so a request that found the socket missing forgets
    /// only the read it started from.
    package struct RememberedHome: Sendable, Equatable {
        package let path: String
        fileprivate let read: UInt64
    }

    /// The POSIX home directory a connection last read from the Host.
    package var home: String? { state.withLock { $0.home?.path } }

    /// The last read of the home, for a request to start from and, if its
    /// socket is missing there, to forget.
    package var rememberedHome: RememberedHome? { state.withLock { $0.home } }

    /// The Heeler plugin id the Host's plugin list last named.
    package var pluginID: String? { state.withLock { $0.pluginID } }

    package func remember(home: String) {
        state.withLock { state in
            state.homeReads &+= 1
            state.home = RememberedHome(path: home, read: state.homeReads)
        }
    }

    /// Forgets `home` unless a connection has read the home again since,
    /// whatever path that read returned.
    package func forget(_ home: RememberedHome) {
        state.withLock { if $0.home == home { $0.home = nil } }
    }

    package func remember(pluginID: String) {
        state.withLock { $0.pluginID = pluginID }
    }

    /// Forgets `pluginID` unless another connection has since found a newer one.
    package func forget(pluginID: String) {
        state.withLock { if $0.pluginID == pluginID { $0.pluginID = nil } }
    }

    package init(home: String? = nil) {
        if let home { remember(home: home) }
    }
}

/// Every Host endpoint's facts, for as long as the app runs. Catalog entries
/// for one account on one machine share them while they also name the same
/// server and herdr endpoint, whose config the plugin directory belongs to.
package final class RememberedHostFactsRegistry: Sendable {
    package static let shared = RememberedHostFactsRegistry()

    private struct Key: Hashable {
        let connection: HostMachine.Connection
        let serverKind: ServerKind
        let socket: HerdrSocketLocation
        let endpoint: HerdrEndpoint?
    }

    private let byEndpoint = Mutex<[Key: RememberedHostFacts]>([:])

    package func facts(for host: HeelerCore.Host) -> RememberedHostFacts {
        let key = Key(
            connection: HostMachine.Connection(host), serverKind: host.serverKind,
            socket: host.socketLocation, endpoint: host.herdrEndpoint)
        return byEndpoint.withLock { known in
            if let facts = known[key] { return facts }
            let facts = RememberedHostFacts()
            known[key] = facts
            return facts
        }
    }

    package init() {}
}
