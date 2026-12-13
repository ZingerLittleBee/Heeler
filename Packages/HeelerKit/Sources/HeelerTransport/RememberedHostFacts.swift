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
    private let onHomeChange: (@Sendable (String?) -> Void)?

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
        let previous = state.withLock { state in
            let previous = state.home?.path
            state.homeReads &+= 1
            state.home = RememberedHome(path: home, read: state.homeReads)
            return previous
        }
        if previous != home { onHomeChange?(home) }
    }

    /// Forgets `home` unless a connection has read the home again since,
    /// whatever path that read returned.
    package func forget(_ home: RememberedHome) {
        let forgot = state.withLock { state in
            guard state.home == home else { return false }
            state.home = nil
            return true
        }
        if forgot { onHomeChange?(nil) }
    }

    package func remember(pluginID: String) {
        state.withLock { $0.pluginID = pluginID }
    }

    /// Forgets `pluginID` unless another connection has since found a newer one.
    package func forget(pluginID: String) {
        state.withLock { if $0.pluginID == pluginID { $0.pluginID = nil } }
    }

    package init(home: String? = nil, onHomeChange: (@Sendable (String?) -> Void)? = nil) {
        self.onHomeChange = onHomeChange
        if let home {
            state.withLock { state in
                state.homeReads &+= 1
                state.home = RememberedHome(path: home, read: state.homeReads)
            }
        }
    }
}

/// Every Host endpoint's facts. Catalog entries
/// for one account on one machine share them while they also name the same
/// server and herdr endpoint, whose config the plugin directory belongs to.
package final class RememberedHostFactsRegistry: Sendable {
    package static let shared = RememberedHostFactsRegistry(defaults: .standard)

    private static let persistedHomesKey = "rememberedHostFacts.homes"
    private static let maxPersistedHomes = 64

    private struct Key: Hashable {
        let connection: HostMachine.Connection
        let serverKind: ServerKind
        let socket: HerdrSocketLocation
        let endpoint: HerdrEndpoint?
    }

    private struct PersistedHome: Codable {
        let host: HostMachine.Connection
        let home: String
    }

    private struct State {
        var byEndpoint: [Key: RememberedHostFacts] = [:]
        var homes: [HostMachine.Connection: String]?
    }

    private let state = Mutex<State>(State())
    private nonisolated(unsafe) let defaults: UserDefaults?

    package func facts(for host: HeelerCore.Host) -> RememberedHostFacts {
        let connection = HostMachine.Connection(host)
        let key = Key(
            connection: connection, serverKind: host.serverKind,
            socket: host.socketLocation, endpoint: host.herdrEndpoint)
        return state.withLock { state in
            if let facts = state.byEndpoint[key] { return facts }
            let facts: RememberedHostFacts
            if defaults == nil {
                facts = RememberedHostFacts()
            } else {
                let homes = state.homes ?? loadPersistedHomes()
                state.homes = homes
                facts = RememberedHostFacts(home: homes[connection]) { [weak self] home in
                    self?.persist(home, for: connection)
                }
            }
            state.byEndpoint[key] = facts
            return facts
        }
    }

    private func loadPersistedHomes() -> [HostMachine.Connection: String] {
        guard let data = defaults?.data(forKey: Self.persistedHomesKey),
            let entries = try? JSONDecoder().decode([PersistedHome].self, from: data)
        else { return [:] }
        var homes: [HostMachine.Connection: String] = [:]
        for entry in entries where RemoteShellPath.isQuotableAbsolute(entry.home) {
            homes[entry.host] = entry.home
        }
        return homes
    }

    private func persist(_ home: String?, for connection: HostMachine.Connection) {
        guard let defaults else { return }
        let entries: [PersistedHome]? = state.withLock { state in
            var homes = state.homes ?? loadPersistedHomes()
            guard homes[connection] != home else { return nil }
            homes[connection] = home
            state.homes = homes
            return homes.prefix(Self.maxPersistedHomes).map { PersistedHome(host: $0.key, home: $0.value) }
        }
        guard let entries else { return }
        if entries.isEmpty {
            defaults.removeObject(forKey: Self.persistedHomesKey)
        } else if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.persistedHomesKey)
        }
    }

    package init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
    }
}
