import Foundation
import OSLog
import Observation
import HeelerExtensionCore
import HeelerCore
#if canImport(UIKit)
import UIKit
#endif

package enum HostStoreError: Error, Equatable {
    /// `update`/`remove` addressed a Host id the catalog does not contain.
    case unknownHost
    /// `update` was handed a Host of another Server Kind, or a confirmation
    /// named no kind (ADR 0031).
    case serverKindChanged
    /// The Host's Server Kind is already confirmed, and stays as it is.
    case serverKindAlreadyConfirmed
    /// The kind's server would refuse the Host's session name, for this reason.
    case sessionNameRefused(reason: String)
    /// Persisted bytes could not be decoded. They are deliberately left
    /// untouched so a later write cannot turn a recoverable catalog into loss.
    case catalogUnreadable
}

/// Owns the Host catalog: add/edit/remove plus persistence. Host records go
/// to UserDefaults (no secrets in them); passwords go straight to the
/// injected `SecretStore` (the Keychain in the app), keyed by Host id.
///
/// The catalog is stored in parts of one shape. Herdr TUI Hosts and Hosts not
/// yet confirmed stay in the shared one every build reads. herdr-core Hosts live
/// in a second one, tmux Hosts in a third and Rex Hosts in a fourth, each with
/// the merged Host order, that builds before its kind never read, so such a
/// build can neither show one nor re-save it as another kind (ADRs 0031, 0044
/// and 0049).
@MainActor
@Observable
package final class HostStore {
    private static let defaultsKey = "hosts"
    private static let sortOrderKey = "hostsSortOrder"
    private static let manualOrderKey = "hostsManualOrder"
    private static let catalogVersion = 1
    private static let catalogInitializedKey = "hostsCatalogInitialized"
    private static let sharedCatalogInitializedKey = "hostsSharedCatalogInitialized"
    private static let log = Logger(subsystem: "dev.bybee.heeler", category: "HostStore")

    /// A Server Kind whose confirmed Hosts live outside the shared catalog. The
    /// order is the one a Host found in several is read in, and the reverse of
    /// the one their saved orders are believed in: the kind added last is
    /// written by the newest builds only, so its order names the most Hosts.
    private enum KindCatalog: CaseIterable {
        case core, tmux, rex

        var kind: ServerKind {
            switch self {
            case .core: .herdrCore
            case .tmux: .tmux
            case .rex: .rex
            }
        }

        var defaultsKey: String {
            switch self {
            case .core: "herdrCoreHosts"
            case .tmux: "tmuxHosts"
            case .rex: "rexHosts"
            }
        }

        init?(_ kind: ServerKind) {
            switch kind {
            case .herdrCore: self = .core
            case .tmux: self = .tmux
            case .rex: self = .rex
            case .herdrTUI, .unconfirmed: return nil
            }
        }
    }

    /// Decodes each Host through its own decoder so a future authentication
    /// method, Server Kind, or herdr endpoint this build cannot read hides only that
    /// Host from an older build. Other malformed Host data still fails the
    /// catalog instead of being discarded silently. The unrecognized future
    /// entries survive later writes from this build.
    private struct PersistedHosts: Codable {
        enum Entry {
            case known(Host)
            case unknown(JSONValue)

            var knownHost: Host? {
                guard case .known(let host) = self else { return nil }
                return host
            }

            var knownHostID: Host.ID? { knownHost?.id }

            var unknownHostID: Host.ID? {
                guard case .unknown(let rawHost) = self, let id = rawHost["id"]?.stringValue else {
                    return nil
                }
                return Host.ID(uuidString: id)
            }
        }

        let entries: [Entry]
        var values: [Host] { entries.compactMap(\.knownHost) }

        init(entries: [Entry]) {
            self.entries = entries
        }

        init(from decoder: any Decoder) throws {
            var container = try decoder.unkeyedContainer()
            var entries: [Entry] = []
            while !container.isAtEnd {
                let rawHost = try container.decode(JSONValue.self)
                guard rawHost["authMethod"]?.stringValue != nil else {
                    throw HostStoreError.catalogUnreadable
                }
                if ConfigurationHostsSnapshot.hasUnrecognizedShape(rawHost) {
                    entries.append(.unknown(rawHost))
                    continue
                }
                let data = try JSONEncoder().encode(rawHost)
                entries.append(.known(try JSONDecoder().decode(Host.self, from: data)))
            }
            self.entries = entries
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.unkeyedContainer()
            for entry in entries {
                switch entry {
                case .known(let host):
                    try container.encode(host)
                case .unknown(let rawHost):
                    try container.encode(rawHost)
                }
            }
        }
    }

    private struct PersistedCatalog: Codable {
        let version: Int
        let hosts: PersistedHosts
        /// The merged Host order, kept with each kind's own catalog. Ids it lacks
        /// follow it, in another catalog's order where one names them and else in
        /// the shared catalog's, which is how a Host added since, here or by an
        /// older build, stays last.
        var order: [Host.ID]?
    }

    /// Fast single-pass shape for the common case where every persisted Host is
    /// known to this build. Falls back to `PersistedCatalog` whenever an entry
    /// carries an unrecognized `authMethod`, `serverKind`, or `herdrEndpoint`.
    private struct FastPersistedCatalog: Decodable {
        let version: Int
        let hosts: [Host]
        var order: [Host.ID]?

        func asPersistedCatalog() -> PersistedCatalog {
            PersistedCatalog(
                version: version,
                hosts: PersistedHosts(entries: hosts.map(PersistedHosts.Entry.known)),
                order: order)
        }
    }

    package private(set) var hosts: [Host]
    package private(set) var sortOrder: HostSortOrder = .manual
    /// The shared catalog could not be read, so no Host is shown or written.
    package private(set) var catalogLoadError: HostStoreError?
    /// Protected data was unavailable when the process started (for example a
    /// background launch before first unlock), so loading was deferred until
    /// protected data becomes available.
    package private(set) var isAwaitingProtectedData = false
    /// Whether the Host catalog is currently unavailable (unreadable or waiting
    /// on protected data) and must neither show first-run state nor accept writes.
    package var isCatalogUnavailable: Bool { isAwaitingProtectedData || catalogLoadError != nil }
    /// The kinds whose own catalog could not be read. The other Hosts carry on
    /// from their own keys; nothing goes to such a catalog, whose bytes stay as
    /// they are.
    private var kindCatalogLoadErrors: [KindCatalog: HostStoreError] = [:]
    package var coreCatalogLoadError: HostStoreError? { kindCatalogLoadErrors[.core] }
    package var tmuxCatalogLoadError: HostStoreError? { kindCatalogLoadErrors[.tmux] }
    package var rexCatalogLoadError: HostStoreError? { kindCatalogLoadErrors[.rex] }
    // UserDefaults is documented thread-safe; Sendable modulo that promise.
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults?
    @ObservationIgnored private let secrets: any SecretStore
    @ObservationIgnored private let isProtectedDataAvailable: @MainActor () -> Bool
    @ObservationIgnored private var catalogHosts: [Host] = []
    @ObservationIgnored private var manualOrder: [Host.ID] = []
    @ObservationIgnored private var catalogEntries: [PersistedHosts.Entry]
    @ObservationIgnored private var kindCatalogEntries: [KindCatalog: [PersistedHosts.Entry]] = [:]
    /// Catalog keys this instance observed on disk or wrote itself, so a store
    /// that saw an absent key at launch refuses to overwrite data that appears
    /// later.
    @ObservationIgnored private var observedPersistedKeys: Set<String> = []

    package init(
        defaults: UserDefaults = .standard,
        secrets: any SecretStore = KeychainSecretStore(service: "dev.bybee.heeler.ssh"),
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = {
            #if canImport(UIKit)
            UIApplication.shared.isProtectedDataAvailable
            #else
            true
            #endif
        }
    ) {
        self.defaults = defaults
        self.secrets = secrets
        self.isProtectedDataAvailable = isProtectedDataAvailable
        hosts = []
        catalogEntries = []
        if isProtectedDataAvailable() {
            loadCatalog(from: defaults)
        } else {
            isAwaitingProtectedData = true
            Self.log.info("Host catalog load deferred (hosts=0, reason=protectedDataUnavailable)")
        }
    }

    /// Loads the persisted catalog once protected data becomes available after
    /// a deferred launch. Returns `true` when loading ran.
    @discardableResult
    package func reloadIfAwaitingProtectedData() -> Bool {
        guard isAwaitingProtectedData, let defaults, isProtectedDataAvailable() else { return false }
        isAwaitingProtectedData = false
        loadCatalog(from: defaults)
        return true
    }

    private func loadCatalog(from defaults: UserDefaults) {
        let wasCatalogInitialized = defaults.bool(forKey: Self.catalogInitializedKey)
        let wasSharedInitialized = defaults.bool(forKey: Self.sharedCatalogInitializedKey)
        let hasSharedObject = defaults.object(forKey: Self.defaultsKey) != nil
        var presentKeys: Set<String> = hasSharedObject ? [Self.defaultsKey] : []
        for catalog in KindCatalog.allCases where defaults.object(forKey: catalog.defaultsKey) != nil {
            presentKeys.insert(catalog.defaultsKey)
        }
        observedPersistedKeys = presentKeys
        do {
            if !hasSharedObject && wasSharedInitialized {
                Self.log.info("Host catalog missing shared key after prior save (hosts=0, reason=missingSharedKey)")
                throw HostStoreError.catalogUnreadable
            }
            if presentKeys.isEmpty && wasCatalogInitialized {
                Self.log.info("Host catalog missing all keys after prior save (hosts=0, reason=missingCatalogKeys)")
                throw HostStoreError.catalogUnreadable
            }
            var shared = try Self.loadSharedEntries(from: defaults)
            var kinds: [KindCatalog: PersistedCatalog] = [:]
            var errors: [KindCatalog: HostStoreError] = [:]
            for catalog in KindCatalog.allCases {
                do {
                    kinds[catalog] = try Self.loadKindCatalog(catalog, from: defaults)
                } catch {
                    errors[catalog] = .catalogUnreadable
                }
            }
            // A Host found in the shared catalog and a kind's own is that kind's.
            // Its shared copy goes now, so an older build cannot show it and
            // removing the Host cannot bring it back as another kind.
            let kindIDs = Set(kinds.values.flatMap { $0.hosts.entries.compactMap(\.knownHostID) })
            let sharedCount = shared.count
            shared.removeAll { $0.knownHostID.map(kindIDs.contains) == true }
            if shared.count != sharedCount {
                defaults.set(try Self.encodedCatalog(entries: shared), forKey: Self.defaultsKey)
            }
            let entries = kinds.mapValues(\.hosts.entries)
            catalogHosts = Self.mergedHosts(
                shared: shared,
                kinds: KindCatalog.allCases.flatMap { entries[$0] ?? [] },
                orders: KindCatalog.allCases.reversed().compactMap { kinds[$0]?.order })
            sortOrder = Self.loadSortOrder(from: defaults)
            manualOrder = Self.loadManualOrder(from: defaults)
            catalogEntries = shared
            kindCatalogEntries = entries
            kindCatalogLoadErrors = errors
            catalogLoadError = nil
            if !presentKeys.isEmpty {
                if !wasCatalogInitialized {
                    defaults.set(true, forKey: Self.catalogInitializedKey)
                }
                if hasSharedObject && !wasSharedInitialized {
                    defaults.set(true, forKey: Self.sharedCatalogInitializedKey)
                }
            }
            labelServersAndRefreshHosts()
            if hosts.isEmpty && errors.isEmpty {
                let reason = presentKeys.isEmpty ? "freshInstall" : "decodedEmpty"
                let outOfSightCount = hostsOutOfSight?.count ?? 0
                Self.log.info(
                    "Host catalog loaded empty (hosts=0, outOfSight=\(outOfSightCount, privacy: .public), reason=\(reason, privacy: .public))"
                )
            }
        } catch {
            hosts = []
            catalogHosts = []
            sortOrder = .manual
            manualOrder = []
            catalogEntries = []
            kindCatalogEntries = [:]
            kindCatalogLoadErrors = [:]
            catalogLoadError = .catalogUnreadable
            Self.log.info("Host catalog unreadable (hosts=0, reason=unreadable)")
        }
    }

    private static func loadSharedEntries(
        from defaults: UserDefaults
    ) throws -> [PersistedHosts.Entry] {
        guard defaults.object(forKey: defaultsKey) != nil else { return [] }
        guard let data = defaults.data(forKey: defaultsKey) else {
            throw HostStoreError.catalogUnreadable
        }
        let decoder = JSONDecoder()
        if let fast = try? decoder.decode(FastPersistedCatalog.self, from: data) {
            guard fast.version == catalogVersion else {
                throw HostStoreError.catalogUnreadable
            }
            return fast.hosts.map(PersistedHosts.Entry.known)
        }
        if let catalog = try? decoder.decode(PersistedCatalog.self, from: data) {
            guard catalog.version == catalogVersion else {
                throw HostStoreError.catalogUnreadable
            }
            return catalog.hosts.entries
        }
        // Version 0 was the bare Host array. Decode it once, then
        // immediately persist the versioned envelope.
        let legacyHosts = try decoder.decode(PersistedHosts.self, from: data)
        defaults.set(try encodedCatalog(entries: legacyHosts.entries), forKey: defaultsKey)
        return legacyHosts.entries
    }

    private static func loadKindCatalog(
        _ catalog: KindCatalog, from defaults: UserDefaults
    ) throws -> PersistedCatalog? {
        guard defaults.object(forKey: catalog.defaultsKey) != nil else { return nil }
        guard let data = defaults.data(forKey: catalog.defaultsKey) else {
            throw HostStoreError.catalogUnreadable
        }
        let decoder = JSONDecoder()
        if let fast = try? decoder.decode(FastPersistedCatalog.self, from: data) {
            guard fast.version == catalogVersion else {
                throw HostStoreError.catalogUnreadable
            }
            return fast.asPersistedCatalog()
        }
        let decoded = try decoder.decode(PersistedCatalog.self, from: data)
        guard decoded.version == catalogVersion else {
            throw HostStoreError.catalogUnreadable
        }
        return decoded
    }

    /// Hosts never trade places, so every saved order agrees on the Hosts it
    /// names, and a Host an order lacks was added after that order was saved.
    /// Each order in turn therefore places the Hosts the ones before it lack.
    private static func mergedHosts(
        shared: [PersistedHosts.Entry], kinds: [PersistedHosts.Entry], orders: [[Host.ID]]
    ) -> [Host] {
        var seen: Set<Host.ID> = []
        var remaining = (shared + kinds).compactMap(\.knownHost).filter { seen.insert($0.id).inserted }
        var merged: [Host] = []
        for order in orders {
            let positions = Dictionary(
                order.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
            merged += remaining.filter { positions[$0.id] != nil }
                .sorted { (positions[$0.id] ?? 0) < (positions[$1.id] ?? 0) }
            remaining.removeAll { positions[$0.id] != nil }
        }
        return merged + remaining
    }

    /// A process-local catalog for previews and development compositions.
    /// Mutations remain in memory, and secrets use process-local storage.
    package init(volatileHosts: [Host]) {
        defaults = nil
        secrets = VolatileSecretStore()
        isProtectedDataAvailable = { true }
        catalogHosts = volatileHosts
        hosts = volatileHosts
        sortOrder = .manual
        manualOrder = []
        catalogEntries = volatileHosts.filter { KindCatalog($0.serverKind) == nil }
            .map(PersistedHosts.Entry.known)
        for catalog in KindCatalog.allCases {
            kindCatalogEntries[catalog] = volatileHosts.filter { $0.serverKind == catalog.kind }
                .map(PersistedHosts.Entry.known)
        }
        catalogLoadError = nil
        isAwaitingProtectedData = false
        labelServersAndRefreshHosts()
    }

    package func setSortOrder(_ order: HostSortOrder) {
        guard !isCatalogUnavailable, sortOrder != order else { return }
        sortOrder = order
        persistSortOrder()
        refreshHosts()
    }

    package func moveMachines(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !isCatalogUnavailable else { return }
        var ordered = machines
        let validSource = IndexSet(source.filter { ordered.indices.contains($0) })
        guard !validSource.isEmpty else { return }
        let clampedDestination = min(max(destination, 0), ordered.count)
        let moved = validSource.map { ordered[$0] }
        let adjustedDestination = clampedDestination - validSource.count(in: 0..<clampedDestination)
        for index in validSource.reversed() {
            ordered.remove(at: index)
        }
        ordered.insert(contentsOf: moved, at: adjustedDestination)
        let knownIDs = Set(catalogHosts.map(\.id))
        let retainedHidden = hostsOutOfSight ?? Set(manualOrder).subtracting(knownIDs)
        let preservedHidden = manualOrder.filter { !knownIDs.contains($0) && retainedHidden.contains($0) }
        manualOrder = ordered.flatMap { $0.members.map(\.id) } + preservedHidden
        sortOrder = .manual
        persistSortOrder()
        persistManualOrder()
        refreshHosts()
    }

    /// Adds a Host, storing `password` in the secret store when given.
    package func add(_ host: Host, password: String? = nil) throws {
        try ensureCatalogIsWritable()
        var host = host
        let previousCatalogMachines = HostMachine.grouped(catalogHosts)
        let connection = HostMachine.Connection(host)
        let joined = previousCatalogMachines.first(where: { $0.id == connection })
        if let joined {
            host.icon = joined.icon
        }
        let own = KindCatalog(host.serverKind)
        if let own {
            try ensureIsWritable(own)
            try ensureNoUnexpectedPersistedData(for: own)
        } else {
            try ensureNoUnexpectedPersistedSharedData()
        }
        try applyPassword(password, to: host)
        catalogHosts.append(host)
        if !manualOrder.isEmpty {
            if let joined {
                if let anchor = manualOrder.lastIndex(where: { joined.contains($0) }),
                    !manualOrder.contains(host.id)
                {
                    manualOrder.insert(host.id, at: anchor + 1)
                    persistManualOrder()
                }
            } else if !manualOrder.contains(host.id) {
                let existingIDs = Set(manualOrder)
                let missingExisting = previousCatalogMachines
                    .flatMap { $0.members.map(\.id) }
                    .filter { !existingIDs.contains($0) }
                manualOrder.append(contentsOf: missingExisting)
                manualOrder.append(host.id)
                persistManualOrder()
            }
        }
        labelServersAndRefreshHosts()
        if let own {
            kindCatalogEntries[own, default: []].append(.known(host))
            try persist(own)
        } else {
            catalogEntries.append(.known(host))
            try persistSharedCatalog()
        }
    }

    /// Replaces the stored Host with the same id, which must keep its Server
    /// Kind (ADR 0031). `password` nil leaves any stored password untouched, so
    /// editing unrelated fields never requires re-entering it.
    package func update(_ host: Host, password: String? = nil) throws {
        try ensureCatalogIsWritable()
        guard let index = catalogHosts.firstIndex(where: { $0.id == host.id }) else {
            throw HostStoreError.unknownHost
        }
        guard catalogHosts[index].serverKind == host.serverKind else {
            throw HostStoreError.serverKindChanged
        }
        try applyPassword(password, to: host)
        try replaceEntry(of: host, at: index)
    }

    /// Writes `host` over its entry, in whichever catalog holds it.
    private func replaceEntry(of host: Host, at index: Int) throws {
        catalogHosts[index] = host
        labelServersAndRefreshHosts()
        if let own = KindCatalog.allCases.first(where: { holds(host.id, in: $0) }),
            let entryIndex = kindCatalogEntries[own]?.firstIndex(where: { $0.knownHostID == host.id })
        {
            kindCatalogEntries[own]?[entryIndex] = .known(host)
            try persist(own)
        } else if let entryIndex = catalogEntries.firstIndex(where: { $0.knownHostID == host.id }) {
            catalogEntries[entryIndex] = .known(host)
            try persistSharedCatalog()
        } else {
            throw HostStoreError.catalogUnreadable
        }
    }

    /// Confirms a Host added unconfirmed, once. A kind with a catalog of its own
    /// has that entry written before the shared one goes: a Host found in both
    /// loads as that kind, so an interrupted confirmation is still a confirmation.
    ///
    /// `sessionName` replaces the typed one, for a kind whose detection offered
    /// the name, as a tmux Host's socket is. `tmuxPaths` is what that detection
    /// resolved, kept only by a tmux Host (ADR 0044), and `rexSocket` the socket
    /// it found, kept only by a Rex Host (ADR 0049).
    @discardableResult
    package func confirmServerKind(
        _ kind: ServerKind, for id: Host.ID, sessionName: String? = nil, tmuxPaths: TmuxPaths? = nil,
        rexSocket: RexSocket? = nil
    ) throws -> Host {
        try ensureCatalogIsWritable()
        guard let index = catalogHosts.firstIndex(where: { $0.id == id }) else {
            throw HostStoreError.unknownHost
        }
        guard catalogHosts[index].serverKind == .unconfirmed else {
            throw HostStoreError.serverKindAlreadyConfirmed
        }
        guard kind.isConfirmed else {
            throw HostStoreError.serverKindChanged
        }
        let own = KindCatalog(kind)
        if let own {
            try ensureIsWritable(own)
            try ensureNoUnexpectedPersistedData(for: own)
        }
        let name = sessionName ?? catalogHosts[index].sessionName
        if let reason = kind.sessionNameRefusal(name) {
            throw HostStoreError.sessionNameRefused(reason: reason)
        }
        guard let entryIndex = catalogEntries.firstIndex(where: { $0.knownHostID == id }) else {
            throw HostStoreError.catalogUnreadable
        }
        var confirmed = catalogHosts[index]
        confirmed.serverKind = kind
        confirmed.sessionName = kind.storedSessionName(name)
        confirmed.tmuxPaths = kind == .tmux ? tmuxPaths : nil
        confirmed.rexSocket = kind == .rex ? rexSocket : nil
        catalogHosts[index] = confirmed
        labelServersAndRefreshHosts()
        if let own {
            kindCatalogEntries[own, default: []].append(.known(confirmed))
            try persist(own)
            catalogEntries.remove(at: entryIndex)
        } else {
            catalogEntries[entryIndex] = .known(confirmed)
        }
        try persistSharedCatalog()
        return catalogHosts[index]
    }

    /// Stores what a tmux Host's login shell last resolved, for its next
    /// connections to run without asking that shell again (ADR 0044). Paths the
    /// Host already holds write nothing.
    package func noteTmuxPaths(_ paths: TmuxPaths, for id: Host.ID) throws {
        try ensureCatalogIsWritable()
        guard let index = catalogHosts.firstIndex(where: { $0.id == id }) else {
            throw HostStoreError.unknownHost
        }
        guard catalogHosts[index].serverKind == .tmux else {
            throw HostStoreError.serverKindChanged
        }
        guard catalogHosts[index].tmuxPaths != paths else { return }
        var host = catalogHosts[index]
        host.tmuxPaths = paths
        try replaceEntry(of: host, at: index)
    }

    /// Stores the socket a lookup found for a Rex Host that stored none, as
    /// when its stored path did not read (ADR 0049). A Host that already holds
    /// a socket keeps it.
    package func noteRexSocket(_ socket: RexSocket, for id: Host.ID) throws {
        try ensureCatalogIsWritable()
        guard let index = catalogHosts.firstIndex(where: { $0.id == id }) else {
            throw HostStoreError.unknownHost
        }
        guard catalogHosts[index].serverKind == .rex else {
            throw HostStoreError.serverKindChanged
        }
        guard catalogHosts[index].rexSocket == nil else { return }
        var host = catalogHosts[index]
        host.rexSocket = socket
        try replaceEntry(of: host, at: index)
    }

    /// The catalog as the Hosts it reaches (ADR 0047).
    package var machines: [HostMachine] { HostMachine.grouped(hosts) }

    package func machine(containing id: Host.ID) -> HostMachine? {
        machines.first { $0.contains(id) }
    }

    /// Turns `server` on for the Host that `member` is a record of. A record with
    /// no Server yet becomes it; otherwise the Host gains a record under
    /// `newRecordID`, with the same connection and password. Host key trust lives
    /// outside the catalog, so a caller that sees `HostMachine.needsRecord` puts it
    /// in place under that id first: the record's first connection then finds it.
    /// `tmuxPaths` and `rexSocket` are what a look read of the Server, kept only
    /// by a record of their kind.
    @discardableResult
    package func turnOn(
        _ server: HostServerKey, onHostOf member: Host.ID, tmuxPaths: TmuxPaths? = nil,
        rexSocket: RexSocket? = nil, newRecordID: Host.ID = UUID()
    ) throws -> Host {
        guard let machine = machine(containing: member) else { throw HostStoreError.unknownHost }
        guard server.kind.isConfirmed, server.endpointSocketPath == nil else {
            throw HostStoreError.serverKindChanged
        }
        if let record = machine.record(of: server) { return record }
        if let spare = machine.spareRecord {
            return try confirmServerKind(
                server.kind, for: spare.id, sessionName: server.name, tmuxPaths: tmuxPaths, rexSocket: rexSocket)
        }
        if let reason = server.kind.sessionNameRefusal(server.name) {
            throw HostStoreError.sessionNameRefused(reason: reason)
        }
        let source = machine.representative
        let record = Host(
            id: newRecordID,
            name: machine.givenName,
            icon: machine.icon,
            username: source.username,
            authMethod: source.authMethod,
            certificateProfileID: source.certificateProfileID,
            serverKind: server.kind,
            sessionName: server.name,
            tmuxPaths: tmuxPaths,
            rexSocket: rexSocket,
            routes: source.routes)
        try add(record, password: source.authMethod == .password ? try password(for: source) : nil)
        return hosts.first { $0.id == record.id } ?? record
    }

    /// Keeps a Host in the catalog once `server`, its last Server on, is removed:
    /// adds the record with no Server that holds it from then on. Nil while
    /// another record of the Host stays. The caller carries the host key trust
    /// over from `server` before removing it.
    package func holdHost(beyond server: Host.ID) throws -> Host? {
        guard let machine = machine(containing: server) else { throw HostStoreError.unknownHost }
        guard machine.members.count == 1, machine.spareRecord == nil else { return nil }
        let source = machine.representative
        let record = Host(
            name: source.name,
            icon: machine.icon,
            username: source.username,
            authMethod: source.authMethod,
            certificateProfileID: source.certificateProfileID,
            serverKind: .unconfirmed,
            routes: source.routes)
        try add(record, password: source.authMethod == .password ? try password(for: source) : nil)
        return record
    }

    /// Gives every record of the Host that `edited` belonged to its name,
    /// account, authentication and Routes. `edited` is one of those records,
    /// with the changes made. `password` nil leaves each stored password alone.
    package func updateHost(with edited: Host, password: String? = nil) throws {
        guard let machine = machine(containing: edited.id) else { throw HostStoreError.unknownHost }
        try update(edited, password: password)
        for member in machine.members where member.id != edited.id {
            var record = member
            record.name = edited.name
            record.icon = edited.icon
            record.username = edited.username
            record.authMethod = edited.authMethod
            record.certificateProfileID = edited.certificateProfileID
            record.routes = edited.routes
            try update(record, password: password)
        }
    }

    /// Assigns (or clears) a Certificate Profile across every Server record of a Host.
    package func setCertificateProfileID(_ profileID: String?, forHostOf member: Host.ID) throws {
        guard let machine = machine(containing: member) else { throw HostStoreError.unknownHost }
        for existing in machine.members {
            var updated = existing
            let resolved = existing.authMethod == .deviceKey ? profileID : nil
            guard updated.certificateProfileID != resolved else { continue }
            updated.certificateProfileID = resolved
            try update(updated)
        }
    }

    /// Clears references to a deleted Certificate Profile so assigned Hosts return to Device Key.
    package func clearCertificateProfile(id profileID: String) throws {
        for existing in hosts where existing.certificateProfileID == profileID {
            var updated = existing
            updated.certificateProfileID = nil
            try update(updated)
        }
    }

    /// Hosts the catalog keeps that this build cannot read, as an older build
    /// finds a newer one's. Nil when a catalog itself could not be read or has
    /// not loaded yet, which says nothing of which Hosts exist: device memory
    /// of a Host goes only when the Host is known to be gone.
    package var hostsOutOfSight: Set<Host.ID>? {
        guard !isAwaitingProtectedData, catalogLoadError == nil, kindCatalogLoadErrors.isEmpty else {
            return nil
        }
        return Set((catalogEntries + kindCatalogEntries.values.joined()).compactMap(\.unknownHostID))
    }

    /// The confirmed Hosts: those the Console lists Agents and Terminals for,
    /// and those Usage and the pickers look Hosts up in. A Host waiting for its
    /// Server Kind is only in the Hosts list.
    package var consoleHosts: [Host] {
        hosts.filter(\.serverKind.isConfirmed)
    }

    /// The Hosts Usage and Settings' Agents & Accounts show: those of a kind
    /// Heeler has a plugin or a Host Helper for.
    package var integratedHosts: [Host] {
        hosts.filter(\.serverKind.hasHostIntegrations)
    }

    /// The Hosts Settings › Agent List Fields lays out: every Host whose
    /// Agent rows the Console lists, a Rex Host's too, since a row layout is
    /// kept on this device and asks nothing of the Host (ADR 0049).
    package var rowLayoutHosts: [Host] {
        consoleHosts
    }

    package func supportsLiveActivities(for id: Host.ID) -> Bool {
        switch hosts.first(where: { $0.id == id })?.serverKind {
        case .herdrTUI, .herdrCore, .tmux, .rex: true
        case .unconfirmed, nil: false
        }
    }

    /// Removes the Host, its stored password, and the device's Usage choices
    /// for it.
    package func remove(_ id: Host.ID) throws {
        try ensureCatalogIsWritable()
        guard let index = catalogHosts.firstIndex(where: { $0.id == id }) else {
            throw HostStoreError.unknownHost
        }
        try secrets.removeSecret(account: Self.passwordAccount(for: id))
        if let defaults { AgentUsageSettings.removeChoice(for: id, in: defaults) }
        catalogHosts.remove(at: index)
        if !manualOrder.isEmpty {
            let previousCount = manualOrder.count
            manualOrder.removeAll { $0 == id }
            if manualOrder.count != previousCount {
                persistManualOrder()
            }
        }
        labelServersAndRefreshHosts()
        if let own = KindCatalog.allCases.first(where: { holds(id, in: $0) }) {
            kindCatalogEntries[own]?.removeAll { $0.knownHostID == id }
            try persist(own)
        } else {
            catalogEntries.removeAll { $0.knownHostID == id }
            try persistSharedCatalog()
        }
    }

    /// The stored password for a Host, or nil when none was saved.
    package func password(for host: Host) throws -> String? {
        try secrets.read(account: Self.passwordAccount(for: host.id))
            .map { String(decoding: $0, as: UTF8.self) }
    }

    /// Whether this device currently holds a Keychain password for `id`.
    package func hasPassword(for id: Host.ID) -> Bool {
        guard let data = (try? secrets.read(account: Self.passwordAccount(for: id))) ?? nil else {
            return false
        }
        return !data.isEmpty
    }

    package var persistedManualOrder: [Host.ID] { manualOrder }

    /// Raw Host entries saved by a newer build, across shared and per-kind catalogs.
    package func unknownEntriesForExport() -> [JSONValue] {
        let allEntries = catalogEntries + KindCatalog.allCases.flatMap { kindCatalogEntries[$0] ?? [] }
        return allEntries.compactMap { entry -> JSONValue? in
            guard case .unknown(let raw) = entry else { return nil }
            return ConfigurationHostsSnapshot.sanitizingUnknownEntry(raw)
        }
    }

    /// Atomically merges `hosts` and `addedUnknownEntries` into the catalog
    /// without deleting any existing local Host or unknown entry. Preserves
    /// local `certificateProfileID` on existing Hosts and strips it on new Hosts.
    package func applyMergedCatalog(
        hosts mergedHosts: [Host],
        addedUnknownEntries: [JSONValue] = [],
        upgradedUnconfirmedIDs: Set<Host.ID> = [],
        sortOrder newSortOrder: HostSortOrder? = nil,
        manualOrder newManualOrder: [Host.ID]? = nil
    ) throws {
        try ensureCatalogIsWritable()

        let existingByID = Dictionary(uniqueKeysWithValues: catalogHosts.map { ($0.id, $0) })
        var nextCatalogHosts = catalogHosts
        var nextSharedEntries = catalogEntries
        var nextKindEntries = kindCatalogEntries
        var touchesShared = false
        var touchedKinds: Set<KindCatalog> = []
        var pendingKindRemovalsFromShared: Set<Host.ID> = []
        var hasHostChanges = false

        for rawHost in mergedHosts {
            var candidate = rawHost
            if let existing = existingByID[rawHost.id] {
                // Keep device-local authentication and certificate profile binding.
                candidate.authConfig = existing.authConfig
                candidate.serverLabel = existing.serverLabel
                candidate.sharedHostName = existing.sharedHostName
                if existing.serverKind.isConfirmed {
                    guard candidate.serverKind == existing.serverKind else {
                        throw HostStoreError.serverKindChanged
                    }
                } else if candidate.serverKind.isConfirmed {
                    guard upgradedUnconfirmedIDs.contains(existing.id) else {
                        throw HostStoreError.serverKindChanged
                    }
                    if let reason = candidate.serverKind.sessionNameRefusal(candidate.sessionName) {
                        throw HostStoreError.sessionNameRefused(reason: reason)
                    }
                }
                guard candidate != existing else { continue }
                hasHostChanges = true
                if let index = nextCatalogHosts.firstIndex(where: { $0.id == existing.id }) {
                    nextCatalogHosts[index] = candidate
                }
                if !existing.serverKind.isConfirmed, let own = KindCatalog(candidate.serverKind) {
                    touchedKinds.insert(own)
                    touchesShared = true
                    nextKindEntries[own, default: []].append(.known(candidate))
                    pendingKindRemovalsFromShared.insert(existing.id)
                } else if let own = KindCatalog.allCases.first(where: {
                    nextKindEntries[$0]?.contains { $0.knownHostID == existing.id } == true
                }), let entryIndex = nextKindEntries[own]?.firstIndex(where: { $0.knownHostID == existing.id }) {
                    nextKindEntries[own]?[entryIndex] = .known(candidate)
                    touchedKinds.insert(own)
                } else if let entryIndex = nextSharedEntries.firstIndex(where: { $0.knownHostID == existing.id }) {
                    nextSharedEntries[entryIndex] = .known(candidate)
                    touchesShared = true
                } else {
                    throw HostStoreError.catalogUnreadable
                }
            } else {
                // Never import a foreign certificateProfileID onto a new Host.
                if case .deviceKey = candidate.authConfig {
                    candidate.authConfig = .deviceKey(certificateProfileID: nil)
                }
                if let reason = candidate.serverKind.sessionNameRefusal(candidate.sessionName) {
                    throw HostStoreError.sessionNameRefused(reason: reason)
                }
                hasHostChanges = true
                nextCatalogHosts.append(candidate)
                if let own = KindCatalog(candidate.serverKind) {
                    nextKindEntries[own, default: []].append(.known(candidate))
                    touchedKinds.insert(own)
                } else {
                    nextSharedEntries.append(.known(candidate))
                    touchesShared = true
                }
            }
        }

        if !addedUnknownEntries.isEmpty {
            var sanitizedUnknownEntries: [JSONValue] = []
            for entry in addedUnknownEntries {
                guard ConfigurationHostsSnapshot.isValidUnknownEntry(entry) else {
                    throw HostStoreError.catalogUnreadable
                }
                sanitizedUnknownEntries.append(ConfigurationHostsSnapshot.sanitizingUnknownEntry(entry))
            }
            nextSharedEntries.append(contentsOf: sanitizedUnknownEntries.map(PersistedHosts.Entry.unknown))
            touchesShared = true
        }

        if touchesShared {
            try ensureNoUnexpectedPersistedSharedData()
        }
        for own in touchedKinds {
            try ensureIsWritable(own)
            try ensureNoUnexpectedPersistedData(for: own)
        }

        if !hasHostChanges && addedUnknownEntries.isEmpty && newSortOrder == nil && newManualOrder == nil {
            return
        }

        catalogHosts = nextCatalogHosts
        if let newSortOrder {
            sortOrder = newSortOrder
            persistSortOrder()
        }
        if let newManualOrder {
            manualOrder = newManualOrder
            persistManualOrder()
        }
        labelServersAndRefreshHosts()

        // Persist kind catalogs before removing upgraded unconfirmed records
        // from the shared catalog so an interruption never drops a Host.
        kindCatalogEntries = nextKindEntries
        for own in KindCatalog.allCases where touchedKinds.contains(own) {
            try persist(own)
        }
        if !pendingKindRemovalsFromShared.isEmpty {
            nextSharedEntries.removeAll { entry in
                entry.knownHostID.map(pendingKindRemovalsFromShared.contains) == true
            }
        }
        catalogEntries = nextSharedEntries
        if touchesShared {
            try persistSharedCatalog()
        }
    }

    /// Keychain account for a Host's password; shared with
    /// `HostCredentialsProvider` so lookup and storage cannot drift.
    package nonisolated static func passwordAccount(for id: Host.ID) -> String {
        "host-password-\(id.uuidString)"
    }

    private func applyPassword(_ password: String?, to host: Host) throws {
        let account = Self.passwordAccount(for: host.id)
        switch host.authMethod {
        case .deviceKey, .rsaKey:
            // Secret hygiene: a Host switched off password auth keeps no
            // stale password around.
            try secrets.removeSecret(account: account)
        case .password:
            if let password {
                try secrets.write(Data(password.utf8), account: account)
            }
        }
    }

    /// Words each record among its Host's Servers, and gives it its Host's
    /// name where its own is not that. Only a label or name that moved is
    /// written, so a change elsewhere in the catalog leaves the rest as it was.
    private func labelServersAndRefreshHosts() {
        let labels = HostMachine.serverLabels(for: catalogHosts)
        let names = HostMachine.sharedNames(for: catalogHosts)
        for index in catalogHosts.indices {
            let id = catalogHosts[index].id
            if catalogHosts[index].serverLabel != labels[id] { catalogHosts[index].serverLabel = labels[id] }
            if catalogHosts[index].sharedHostName != names[id] { catalogHosts[index].sharedHostName = names[id] }
        }
        refreshHosts()
    }

    private func refreshHosts() {
        let ordered = HostSortOrder.orderedHosts(catalogHosts, by: sortOrder, manualOrder: manualOrder)
        if hosts != ordered {
            hosts = ordered
        }
    }

    private static func loadSortOrder(from defaults: UserDefaults) -> HostSortOrder {
        defaults.string(forKey: sortOrderKey).flatMap(HostSortOrder.init(rawValue:)) ?? .manual
    }

    private static func loadManualOrder(from defaults: UserDefaults) -> [Host.ID] {
        (defaults.stringArray(forKey: manualOrderKey) ?? []).compactMap(Host.ID.init(uuidString:))
    }

    private func persistSortOrder() {
        defaults?.set(sortOrder.rawValue, forKey: Self.sortOrderKey)
    }

    private func persistManualOrder() {
        defaults?.set(manualOrder.map(\.uuidString), forKey: Self.manualOrderKey)
    }

    private func ensureCatalogIsWritable() throws {
        if isAwaitingProtectedData || catalogLoadError != nil {
            throw HostStoreError.catalogUnreadable
        }
    }

    private func ensureIsWritable(_ catalog: KindCatalog) throws {
        if kindCatalogLoadErrors[catalog] != nil {
            throw HostStoreError.catalogUnreadable
        }
    }

    /// Refuses to overwrite a shared catalog key that was absent when this
    /// store loaded (for example after a transient empty read) but is now
    /// present in defaults.
    private func ensureNoUnexpectedPersistedSharedData() throws {
        guard let defaults,
            !observedPersistedKeys.contains(Self.defaultsKey),
            defaults.object(forKey: Self.defaultsKey) != nil
        else { return }
        catalogLoadError = .catalogUnreadable
        Self.log.error("Refusing to overwrite unexpected persisted shared host catalog")
        throw HostStoreError.catalogUnreadable
    }

    private func ensureNoUnexpectedPersistedData(for catalog: KindCatalog) throws {
        guard let defaults,
            !observedPersistedKeys.contains(catalog.defaultsKey),
            defaults.object(forKey: catalog.defaultsKey) != nil
        else { return }
        kindCatalogLoadErrors[catalog] = .catalogUnreadable
        Self.log.error("Refusing to overwrite unexpected persisted kind host catalog")
        throw HostStoreError.catalogUnreadable
    }

    private func holds(_ id: Host.ID, in catalog: KindCatalog) -> Bool {
        kindCatalogEntries[catalog]?.contains { $0.knownHostID == id } == true
    }

    private func persistSharedCatalog() throws {
        guard let defaults else { return }
        defaults.set(
            try Self.encodedCatalog(entries: catalogEntries),
            forKey: Self.defaultsKey)
        observedPersistedKeys.insert(Self.defaultsKey)
        if !defaults.bool(forKey: Self.catalogInitializedKey) {
            defaults.set(true, forKey: Self.catalogInitializedKey)
        }
        if !defaults.bool(forKey: Self.sharedCatalogInitializedKey) {
            defaults.set(true, forKey: Self.sharedCatalogInitializedKey)
        }
    }

    private func persist(_ catalog: KindCatalog) throws {
        guard let defaults else { return }
        defaults.set(
            try Self.encodedCatalog(entries: kindCatalogEntries[catalog] ?? [], order: catalogHosts.map(\.id)),
            forKey: catalog.defaultsKey)
        observedPersistedKeys.insert(catalog.defaultsKey)
        if !defaults.bool(forKey: Self.catalogInitializedKey) {
            defaults.set(true, forKey: Self.catalogInitializedKey)
        }
    }

    private static func encodedCatalog(
        entries: [PersistedHosts.Entry], order: [Host.ID]? = nil
    ) throws -> Data {
        try JSONEncoder().encode(
            PersistedCatalog(
                version: catalogVersion,
                hosts: PersistedHosts(entries: entries),
                order: order))
    }
}
