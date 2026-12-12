import Foundation
import Synchronization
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

@Suite("Host model")
struct HostTests {
    @Test func socketLocationDefaultsWhenSessionNameIsBlank() {
        var host = Host.fixture()
        host.sessionName = ""
        #expect(host.socketLocation == .defaultSession)
        host.sessionName = "   "
        #expect(host.socketLocation == .defaultSession)
    }

    @Test func socketLocationUsesTrimmedNamedSession() {
        var host = Host.fixture()
        host.sessionName = " work "
        #expect(host.socketLocation == .namedSession("work"))
    }

    /// Hosts serialized before ADR 0011 carry a `socatPath` the product
    /// no longer has (ADR 0011). It must never fail a decode — not even when it
    /// holds a value the old validation would have rejected — and the next save
    /// must drop it rather than carry a dead field forward forever.
    @Test func obsoleteSocatFieldDecodesAndIsNotWrittenBack() throws {
        let legacy = """
            {"id":"\(UUID().uuidString)","name":"Old","address":"old.example","port":22,
             "username":"dev","authMethod":"deviceKey","socatPath":"socat"}
            """

        let host = try JSONDecoder().decode(Host.self, from: Data(legacy.utf8))
        #expect(host.address == "old.example")
        #expect(host.serverKind == .herdrTUI)

        let fields = try #require(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(host)) as? [String: Any])
        #expect(fields["socatPath"] == nil)
    }

    @Test func coreKindPersistsSeparatelyFromTheTUISession() throws {
        let host = Host(
            name: "Desktop", address: "linux.example", username: "dev",
            serverKind: .herdrCore, sessionName: "work")
        let decoded = try JSONDecoder().decode(Host.self, from: JSONEncoder().encode(host))

        #expect(decoded == host)
        #expect(decoded.serverKind == .herdrCore)
        #expect(decoded.sessionName == "work")
    }

    @Test(arguments: ["desktop session", "作業", "O'Brien $project `local`", String(repeating: "a", count: 65)])
    func coreSessionNamesRoundTripWithoutTheLegacyWhitelist(_ name: String) throws {
        let core = Host(address: "box.example", username: "dev", serverKind: .herdrCore, sessionName: name)
        #expect(try JSONDecoder().decode(Host.self, from: JSONEncoder().encode(core)) == core)
        var legacy = core
        legacy.serverKind = .herdrTUI
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Host.self, from: JSONEncoder().encode(legacy))
        }
    }

    @Test(arguments: [".", "..", "a/b", "a\\b", "a:b", "a*b", "a?b", "a\"b", "a<b", "a>b", "a|b", "a\tb", "a\u{7f}b", "a\u{85}b"])
    func invalidCoreSessionNamesFailPersistedDecode(_ name: String) throws {
        let core = Host(address: "box.example", username: "dev", serverKind: .herdrCore, sessionName: name)
        let data = try JSONEncoder().encode(core)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(Host.self, from: data) }
    }

    @Test func coreSessionNormalizationMatchesTheServer() {
        #expect(HerdrCoreSessionName.normalized(" \n\t") == "default")
        #expect(HerdrCoreSessionName.normalized(" \nTeam space\t ") == "Team space")
    }

    @Test func anUnknownKindDoesNotSilentlyConnectToHerdrTUI() {
        let json = """
            {"id":"\(UUID().uuidString)","name":"Desktop","address":"box.example","port":22,
             "username":"dev","authMethod":"deviceKey","serverKind":"future-kind"}
            """
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Host.self, from: Data(json.utf8))
        }
    }

    @Test func aHostWithAnEndpointIsHerdrTUIHoweverItIsBuilt() throws {
        let endpoint = try #require(
            HerdrEndpoint(socketPath: Self.endpointSocket, executablePath: Self.endpointLauncher))
        let built = Host(
            address: "studio.local", username: "ada", serverKind: .herdrCore, herdrEndpoint: endpoint)
        #expect(built.serverKind == .herdrTUI)

        let json = """
            {"id":"\(UUID().uuidString)","name":"","address":"studio.local","port":22,
             "username":"ada","authMethod":"deviceKey","serverKind":"herdrCore",
             "herdrEndpoint":{"socketPath":"\(Self.endpointSocket)",
             "executablePath":"\(Self.endpointLauncher)"}}
            """
        let decoded = try JSONDecoder().decode(Host.self, from: Data(json.utf8))
        #expect(decoded.serverKind == .herdrTUI)
        #expect(decoded.herdrEndpoint == endpoint)
    }

    @Test func displayNameFallsBackToUserAtAddress() {
        var host = Host.fixture(name: "", address: "box.example", username: "dev")
        #expect(host.displayName == "dev@box.example")
        host.name = "Workbox"
        #expect(host.displayName == "Workbox")
    }

    private static let endpointSocket =
        "/Users/ada/Library/Application Support/Example/herdr/herdr.sock"
    private static let endpointLauncher = "/Users/ada/Library/Application Support/Example/bin/herdr"

    /// Hosts saved before Pairing Code v2 have no endpoint and keep their
    /// session socket.
    @Test func hostWithoutEndpointKeyDecodesWithoutAnEndpoint() throws {
        let legacy = """
            {"id":"\(UUID().uuidString)","name":"Old","address":"old.example","port":22,
             "username":"dev","authMethod":"deviceKey","sessionName":"work"}
            """

        let host = try JSONDecoder().decode(Host.self, from: Data(legacy.utf8))

        #expect(host.herdrEndpoint == nil)
        #expect(host.socketLocation == .namedSession("work"))
    }

    @Test func endpointDecodesAndWinsOverTheSessionName() throws {
        let json = """
            {"id":"\(UUID().uuidString)","name":"","address":"studio.local","port":22,
             "username":"ada","authMethod":"deviceKey","sessionName":"work",
             "herdrEndpoint":{"socketPath":"\(Self.endpointSocket)",
             "executablePath":"\(Self.endpointLauncher)"}}
            """

        let host = try JSONDecoder().decode(Host.self, from: Data(json.utf8))

        #expect(host.herdrEndpoint?.socketPath == Self.endpointSocket)
        #expect(host.herdrEndpoint?.executablePath == Self.endpointLauncher)
        #expect(host.socketLocation == .absolutePath(Self.endpointSocket))
    }

    /// A stored endpoint is re-validated: a value that breaks the v2 rules
    /// never reaches a connection.
    @Test func invalidEndpointFailsTheHostDecode() {
        let json = """
            {"id":"\(UUID().uuidString)","name":"","address":"studio.local","port":22,
             "username":"ada","authMethod":"deviceKey",
             "herdrEndpoint":{"socketPath":"/tmp/custom.sock","executablePath":"/opt/bin/herdr"}}
            """

        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Host.self, from: Data(json.utf8))
        }
    }

    @Test func endpointRoundTripsAndAHostWithoutOneWritesNoKey() throws {
        let plainFields = try #require(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(Host.fixture()))
                as? [String: Any])
        #expect(plainFields["herdrEndpoint"] == nil)

        let endpoint = try #require(
            HerdrEndpoint(socketPath: Self.endpointSocket, executablePath: Self.endpointLauncher))
        let paired = Host(address: "studio.local", username: "ada", herdrEndpoint: endpoint)
        let decoded = try JSONDecoder().decode(Host.self, from: try JSONEncoder().encode(paired))

        #expect(decoded == paired)
    }

    /// Spaces are fine; the default and a named session socket in herdr's
    /// layout name the session the endpoint's hooks report.
    @Test(arguments: [
        ("/Users/ada/Library/Application Support/Example/herdr/herdr.sock", ""),
        ("/Users/ada/Library/Application Support/Example/herdr/sessions/work/herdr.sock", "work"),
        ("/srv/herdr/sessions/herdr/herdr.sock", "herdr"),
    ])
    func endpointAcceptsHerdrLayoutSockets(socketPath: String, session: String) throws {
        let endpoint = try #require(
            HerdrEndpoint(socketPath: socketPath, executablePath: Self.endpointLauncher))

        #expect(endpoint.socketPath == socketPath)
        #expect(endpoint.executablePath == Self.endpointLauncher)
        #expect(endpoint.session == session)
    }

    /// Each socket breaks one v2 rule; the launcher is valid.
    @Test(arguments: [
        "",
        "herdr/herdr.sock",
        "/Users/ada/it's/herdr/herdr.sock",
        "/Users/ada/back\\slash/herdr/herdr.sock",
        "/Users/ada/new\nline/herdr/herdr.sock",
        "/Users/ada/delete\u{7F}/herdr/herdr.sock",
        "/tmp/custom.sock",
        "/Users/ada/.config/herdr-dev/herdr.sock",
        "/Users/ada/.config/herdr/sessions/bad name/herdr.sock",
        "/Users/ada/.config/herdr/sessions/../herdr.sock",
    ])
    func endpointRejectsSocketsThatBreakTheV2Rules(socketPath: String) {
        #expect(HerdrEndpoint(socketPath: socketPath, executablePath: Self.endpointLauncher) == nil)
    }

    /// Each launcher breaks one v2 rule; the socket is valid.
    @Test(arguments: [
        "",
        "bin/herdr",
        "/opt/it's/herdr",
        "/opt/back\\slash/herdr",
        "/opt/bin/herdr\n",
        "/opt/bin/her\tdr",
    ])
    func endpointRejectsLaunchersThatBreakTheV2Rules(executablePath: String) {
        #expect(
            HerdrEndpoint(socketPath: Self.endpointSocket, executablePath: executablePath) == nil)
    }

    /// The socket's `-client` sibling must fit macOS `sun_path` (103 bytes
    /// plus the NUL), counted in UTF-8.
    @Test func endpointSocketStopsAtTheSunPathLimit() {
        let limit = HerdrEndpoint.maximumSocketPathUTF8Length
        let longest = Self.layoutSocket(padding: String(repeating: "a", count: limit - 18))
        let tooLong = Self.layoutSocket(padding: String(repeating: "a", count: limit - 17))
        // 61 characters, 104 bytes.
        let multiByte = Self.layoutSocket(padding: String(repeating: "\u{E9}", count: 43))

        #expect(longest.utf8.count == limit)
        #expect(HerdrEndpoint(socketPath: longest, executablePath: Self.endpointLauncher) != nil)
        #expect(tooLong.utf8.count == limit + 1)
        #expect(HerdrEndpoint(socketPath: tooLong, executablePath: Self.endpointLauncher) == nil)
        #expect(multiByte.count < limit && multiByte.utf8.count > limit)
        #expect(HerdrEndpoint(socketPath: multiByte, executablePath: Self.endpointLauncher) == nil)
    }

    /// `/<padding>/herdr/herdr.sock`: the default session's layout.
    private static func layoutSocket(padding: String) -> String {
        "/\(padding)/herdr/herdr.sock"
    }

    @Test func authConfigEliminatesCertificateOnNonDeviceKeyMethods() throws {
        var host = Host(
            username: "dev",
            authConfig: .deviceKey(certificateProfileID: "corp-ca"),
            serverConfig: .herdrTUI(),
            routes: [HostRoute(address: "box.example")]
        )
        #expect(host.authConfig == .deviceKey(certificateProfileID: "corp-ca"))
        #expect(host.certificateProfileID == "corp-ca")

        host.authMethod = .password
        #expect(host.authConfig == .password)
        #expect(host.certificateProfileID == nil)

        host.certificateProfileID = "ignored"
        #expect(host.authConfig == .password)
        #expect(host.certificateProfileID == nil)

        let raw = try #require(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(host)) as? [String: Any])
        #expect(raw["authMethod"] as? String == "password")
        #expect(raw["certificateProfileID"] == nil)
    }

    @Test func serverConfigDropsForeignBackendStateOnKindTransition() throws {
        let paths = try #require(TmuxPaths(executable: "/usr/bin/tmux", socket: "/tmp/tmux-501/work"))
        let socket = try #require(RexSocket(path: "/tmp/rex/server.sock"))
        let endpoint = try #require(
            HerdrEndpoint(socketPath: Self.endpointSocket, executablePath: Self.endpointLauncher))

        var host = Host(
            username: "dev",
            authConfig: .deviceKey(),
            serverConfig: .tmux(socketName: "work", paths: paths),
            routes: [HostRoute(address: "box.example")]
        )
        #expect(host.tmuxPaths == paths)
        #expect(host.rexSocket == nil)
        #expect(host.herdrEndpoint == nil)

        host.serverKind = .rex
        #expect(host.serverConfig == .rex(socket: nil))
        #expect(host.tmuxPaths == nil)
        #expect(host.sessionName == "")

        host.rexSocket = socket
        #expect(host.serverConfig == .rex(socket: socket))

        host.herdrEndpoint = endpoint
        #expect(host.serverConfig == .herdrTUI(sessionName: "", endpoint: endpoint))
        #expect(host.rexSocket == nil)
    }

    @Test func jumpHostRejectsBlankAddressAndPreservesLegacyRouteEncoding() throws {
        #expect(HostRoute.JumpHost(address: "   ", port: 2022, username: "ops") == nil)

        var route = HostRoute(
            address: "127.0.0.1",
            port: 2222,
            jumpAddress: "  ",
            jumpPort: 2022,
            jumpUsername: "ghost"
        )
        #expect(route.jumpHost == nil)
        #expect(!route.usesJumpHost)
        #expect(route.isDirect)
        #expect(route.jumpAddress == "")
        #expect(route.jumpPort == 22)
        #expect(route.jumpUsername == "")

        route.jumpAddress = "bastion.example"
        route.jumpPort = 2220
        route.jumpUsername = "ops"
        #expect(route.jumpHost == HostRoute.JumpHost(address: "bastion.example", port: 2220, username: "ops"))

        let encoded = try JSONEncoder().encode(route)
        let raw = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(raw["jumpAddress"] as? String == "bastion.example")
        #expect(raw["jumpPort"] as? Int == 2220)
        #expect(raw["jumpUsername"] as? String == "ops")

        let decoded = try JSONDecoder().decode(HostRoute.self, from: encoded)
        #expect(decoded == route)
    }
}

@MainActor
@Suite("Host store")
struct HostStoreTests {
    private func persistedHost(
        id: UUID, in defaults: UserDefaults
    ) throws -> [String: Any] {
        try #require(persistedHosts(in: defaults).first {
            $0["id"] as? String == id.uuidString
        })
    }

    private func persistedHosts(
        in defaults: UserDefaults, key: String = "hosts"
    ) throws -> [[String: Any]] {
        let data = try #require(defaults.data(forKey: key))
        let catalog = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try #require(catalog["hosts"] as? [[String: Any]])
    }

    private func persistedHostIDs(
        in defaults: UserDefaults, key: String = "hosts"
    ) throws -> [UUID] {
        try persistedHosts(in: defaults, key: key).map { host in
            let id = try #require(host["id"] as? String)
            return try #require(UUID(uuidString: id))
        }
    }

    private func persistedCatalogVersion(in defaults: UserDefaults) throws -> Int? {
        let data = try #require(defaults.data(forKey: "hosts"))
        let catalog = try #require(
            JSONSerialization.jsonObject(with: data) as? [String: Any])
        return catalog["version"] as? Int
    }

    private static let coreKey = "herdrCoreHosts"

    private func coreHost(
        name: String = "Core", address: String = "core.example", authMethod: Host.AuthMethod = .deviceKey
    ) -> Host {
        Host(
            name: name, address: address, username: "dev", authMethod: authMethod,
            serverKind: .herdrCore, sessionName: "work")
    }

    /// A Host the way builds before Server Kinds encode it: every field but
    /// the kind.
    private func olderBuildJSON(id: UUID, name: String) -> String {
        """
        {"id":"\(id.uuidString)","name":"\(name)","username":"dev","authMethod":"deviceKey",
         "sessionName":"","routes":[{"id":"\(id.uuidString)","address":"\(name).example","port":22,
         "jumpAddress":"","jumpPort":22,"jumpUsername":""}],"address":"\(name).example","port":22,
         "jumpAddress":"","jumpPort":22,"jumpUsername":""}
        """
    }

    /// What such a build leaves in the shared catalog after it saves `hosts`.
    private func writeOlderBuildCatalog(_ hosts: [(id: UUID, name: String)], to defaults: UserDefaults) {
        let entries = hosts.map { olderBuildJSON(id: $0.id, name: $0.name) }.joined(separator: ",")
        defaults.set(Data(#"{"version":1,"hosts":[\#(entries)]}"#.utf8), forKey: "hosts")
    }

    // MARK: The unconfirmed state (ADR 0031)

    private func unconfirmedHost(session: String = "") -> Host {
        Host(
            name: "New", address: "new.example", username: "dev", serverKind: .unconfirmed,
            sessionName: session)
    }

    @Test func aManuallyAddedHostIsSavedUnconfirmedInTheSharedCatalog() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        var draft = HostDraft()
        draft.address = "new.example"
        draft.username = "dev"
        let host = try #require(draft.makeHost())

        try HostStore(defaults: defaults, secrets: secrets).add(host)

        #expect(host.serverKind == .unconfirmed)
        #expect(try persistedHostIDs(in: defaults) == [host.id])
        #expect(try persistedHost(id: host.id, in: defaults)["serverKind"] as? String == "unconfirmed")
        #expect(defaults.data(forKey: Self.coreKey) == nil)
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts == [host])
    }

    @Test func aHostConfirmsOnceAndASecondConfirmationThrows() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let tui = unconfirmedHost(session: "work")
        let core = unconfirmedHost(session: "work")
        try store.add(tui)
        try store.add(core)

        var confirmedTUI = try store.confirmServerKind(.herdrTUI, for: tui.id)
        let confirmedCore = try store.confirmServerKind(.herdrCore, for: core.id)
        // Both reach one Host the same way, so the second Server gives the
        // first a label to tell them apart (ADR 0047).
        confirmedTUI.serverLabel = confirmedTUI.serverKey?.label

        #expect(confirmedTUI.serverKind == .herdrTUI)
        #expect(confirmedCore.serverKind == .herdrCore)
        #expect(store.hosts == [confirmedTUI, confirmedCore])
        for (id, other) in [(tui.id, ServerKind.herdrCore), (core.id, .herdrTUI)] {
            #expect(throws: HostStoreError.serverKindAlreadyConfirmed) {
                try store.confirmServerKind(other, for: id)
            }
        }
        #expect(store.hosts == [confirmedTUI, confirmedCore])
        #expect(try persistedHostIDs(in: defaults) == [tui.id])
        #expect(try persistedHostIDs(in: defaults, key: Self.coreKey) == [core.id])
        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.hosts == [confirmedTUI, confirmedCore])
        #expect(throws: HostStoreError.serverKindAlreadyConfirmed) {
            try reloaded.confirmServerKind(.herdrCore, for: tui.id)
        }
    }

    @Test func aHostWithoutTheKeyIsAlreadyConfirmed() throws {
        let defaults = InMemoryUserDefaults()
        let id = UUID()
        writeOlderBuildCatalog([(id, "Old")], to: defaults)

        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())

        #expect(throws: HostStoreError.serverKindAlreadyConfirmed) {
            try store.confirmServerKind(.herdrCore, for: id)
        }
    }

    @Test func confirmingAnUnknownHostOrNoKindThrows() throws {
        let store = HostStore(volatileHosts: [unconfirmedHost()])
        let id = try #require(store.hosts.first?.id)
        #expect(throws: HostStoreError.unknownHost) {
            try store.confirmServerKind(.herdrTUI, for: UUID())
        }
        #expect(throws: HostStoreError.serverKindChanged) {
            try store.confirmServerKind(.unconfirmed, for: id)
        }
    }

    @Test func confirmingCoreWritesItsCatalogBeforeRemovingTheSharedEntry() throws {
        let defaults = CatalogWriteRecorder()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let host = unconfirmedHost(session: "work")
        try store.add(host)
        defaults.startRecording()

        let confirmed = try store.confirmServerKind(.herdrCore, for: host.id)

        #expect(defaults.writes == [Self.coreKey, "hosts"])
        #expect(try persistedHostIDs(in: defaults).isEmpty)
        #expect(try persistedHostIDs(in: defaults, key: Self.coreKey) == [host.id])

        // The device as the first write left it: both catalogs name the Host.
        let interrupted = InMemoryUserDefaults()
        interrupted.set(defaults.sharedAtFirstWrite, forKey: "hosts")
        interrupted.set(defaults.coreAtFirstWrite, forKey: Self.coreKey)
        #expect(try persistedHostIDs(in: interrupted) == [host.id])
        #expect(try persistedHostIDs(in: interrupted, key: Self.coreKey) == [host.id])

        let reloaded = HostStore(defaults: interrupted, secrets: InMemorySecretStore())

        #expect(reloaded.hosts == [confirmed])
        #expect(reloaded.hosts.first?.serverKind == .herdrCore)
        #expect(try persistedHostIDs(in: interrupted).isEmpty)
    }

    @Test func confirmingCoreKeepsTheHostsPlaceInTheList() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let first = Host.fixture(name: "First")
        let added = unconfirmedHost()
        let last = Host.fixture(name: "Last")
        for host in [first, added, last] { try store.add(host) }

        try store.confirmServerKind(.herdrCore, for: added.id)

        #expect(store.hosts.map(\.id) == [first.id, added.id, last.id])
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts.map(\.id) == [first.id, added.id, last.id])
    }

    @Test(arguments: ["a/b", "a\\b", "a:b", ".", "..", "a|b", "a\tb"])
    func confirmingCoreRefusesASessionNameHCRefuses(_ name: String) throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let host = unconfirmedHost(session: name)
        try store.add(host)

        do {
            try store.confirmServerKind(.herdrCore, for: host.id)
            Issue.record("\(name) should be refused")
        } catch HostStoreError.sessionNameRefused(let reason) {
            #expect(reason.contains("Herdr Core"))
            #expect(reason.contains(name))
        }

        #expect(store.hosts == [host])
        #expect(defaults.data(forKey: Self.coreKey) == nil)
        #expect(try persistedHostIDs(in: defaults) == [host.id])
    }

    @Test func confirmingHerdrTUIRefusesASessionNameHerdrRefuses() throws {
        let store = HostStore(volatileHosts: [unconfirmedHost(session: "desktop session")])
        let id = try #require(store.hosts.first?.id)

        do {
            try store.confirmServerKind(.herdrTUI, for: id)
            Issue.record("herdr refuses a name with a space")
        } catch HostStoreError.sessionNameRefused(let reason) {
            #expect(reason.contains("Herdr refuses"))
            #expect(reason.contains("desktop session"))
        }
        #expect(store.hosts.first?.serverKind == .unconfirmed)
        // The name herdr refuses is one hc accepts.
        #expect(try store.confirmServerKind(.herdrCore, for: id).sessionName == "desktop session")
    }

    @Test(arguments: [(" work ", "work", "work"), ("", "default", "")])
    func confirmingStoresTheNameAsThatKindReadsIt(
        typed: String, core: String, tui: String
    ) throws {
        let store = HostStore(volatileHosts: [unconfirmedHost(session: typed), unconfirmedHost(session: typed)])
        #expect(try store.confirmServerKind(.herdrCore, for: store.hosts[0].id).sessionName == core)
        #expect(try store.confirmServerKind(.herdrTUI, for: store.hosts[1].id).sessionName == tui)
    }

    /// A build before Server Kinds ignores the key and fails its whole catalog
    /// on a session name herdr refuses, so the shared entry keeps such a name
    /// where that build does not look.
    @Test func aSharedEntryOnlyEverNamesASessionOlderBuildsAccept() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let refused = unconfirmedHost(session: "desktop session")
        let accepted = unconfirmedHost(session: "work")
        let store = HostStore(defaults: defaults, secrets: secrets)
        try store.add(refused)
        try store.add(accepted)

        let raw = try persistedHost(id: refused.id, in: defaults)
        #expect(raw["sessionName"] as? String == "")
        let plain = try persistedHost(id: accepted.id, in: defaults)
        #expect(plain["sessionName"] as? String == "work")
        #expect(plain["unconfirmedSessionName"] == nil)
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts == [refused, accepted])
    }

    @Test func anUnconfirmedHostStaysOutOfTheConsoleCatalog() throws {
        let tui = Host.fixture(name: "TUI")
        let core = coreHost()
        let unconfirmed = unconfirmedHost()
        let store = HostStore(volatileHosts: [tui, unconfirmed, core])

        #expect(store.consoleHosts == [tui, core])
        #expect(store.supportsLiveActivities(for: tui.id))
        #expect(!store.supportsLiveActivities(for: unconfirmed.id))
        #expect(store.supportsLiveActivities(for: core.id))
        #expect(!store.supportsLiveActivities(for: UUID()))

        let confirmed = try store.confirmServerKind(.herdrTUI, for: unconfirmed.id)

        #expect(store.consoleHosts == [tui, confirmed, core])
        #expect(store.supportsLiveActivities(for: unconfirmed.id))
    }

    @Test func coreHostsNeverEnterTheSharedCatalog() throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let tui = Host.fixture(name: "TUI")
        var core = coreHost()
        // Its own machine: records at one address are one Host and share its name.
        let second = coreHost(name: "Second", address: "second-core.example")

        try store.add(tui)
        try store.add(core)
        core.name = "Edited core"
        try store.update(core)
        try store.add(second)

        #expect(store.hosts == [tui, core, second])
        #expect(try persistedHostIDs(in: defaults) == [tui.id])
        #expect(try persistedHostIDs(in: defaults, key: Self.coreKey) == [core.id, second.id])
        let shared = String(decoding: try #require(defaults.data(forKey: "hosts")), as: UTF8.self)
        #expect(!shared.contains(core.id.uuidString) && !shared.contains("Edited core"))
        #expect(!shared.contains("herdrCore"))
    }

    @Test func aHerdrTUIUserNeverGetsACoreCatalog() throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        var host = Host.fixture(name: "TUI")

        try store.add(host)
        host.name = "Edited"
        try store.update(host)
        let other = Host.fixture(name: "Other")
        try store.add(other)
        try store.remove(other.id)

        #expect(defaults.object(forKey: Self.coreKey) == nil)
        #expect(HostStore(defaults: defaults, secrets: InMemorySecretStore()).hosts == [host])
    }

    /// Each edit rewrites only the catalog that holds its Host, so a future
    /// entry the other catalog preserves is not disturbed by it.
    @Test func editsWriteTheCatalogThatHoldsTheHost() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        var tui = Host.fixture(name: "TUI")
        var core = coreHost(authMethod: .password)
        try store.add(tui)
        try store.add(core, password: "hunter2")

        let shared = defaults.data(forKey: "hosts")
        core.routes[0].port = 2222
        try store.update(core)
        #expect(defaults.data(forKey: "hosts") == shared)
        #expect(try store.password(for: core) == "hunter2")
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts == [tui, core])

        let coreCatalog = defaults.data(forKey: Self.coreKey)
        tui.name = "Edited"
        try store.update(tui)
        #expect(defaults.data(forKey: Self.coreKey) == coreCatalog)

        let beforeRemoval = defaults.data(forKey: "hosts")
        try store.remove(core.id)
        #expect(defaults.data(forKey: "hosts") == beforeRemoval)
        #expect(try persistedHostIDs(in: defaults, key: Self.coreKey).isEmpty)
        #expect(try store.password(for: core) == nil)
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts == [tui])

        try store.remove(tui.id)
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts.isEmpty)
    }

    /// A build before Server Kinds can only rewrite the shared catalog: it
    /// drops the key from what it read, keeps its own Hosts, and adds new ones.
    @Test func coreHostsSurviveAnOlderBuildsCatalogWrite() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let tui = Host.fixture(name: "TUI")
        let core = coreHost()
        try store.add(tui)
        try store.add(core)
        let coreCatalog = defaults.data(forKey: Self.coreKey)

        let addedByOlderBuild = UUID()
        writeOlderBuildCatalog(
            [(tui.id, "TUI"), (addedByOlderBuild, "Older")], to: defaults)

        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.catalogLoadError == nil)
        #expect(reloaded.hosts.map(\.id) == [tui.id, core.id, addedByOlderBuild])
        #expect(reloaded.hosts.first { $0.id == core.id } == core)
        #expect(reloaded.hosts.map(\.serverKind) == [.herdrTUI, .herdrCore, .herdrTUI])
        #expect(defaults.data(forKey: Self.coreKey) == coreCatalog)
    }

    @Test func aHostInBothCatalogsLoadsAsCore() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let core = coreHost()
        let tui = Host.fixture(name: "TUI")
        let store = HostStore(defaults: defaults, secrets: secrets)
        try store.add(tui)
        try store.add(core)
        writeOlderBuildCatalog([(tui.id, "TUI"), (core.id, "Stale")], to: defaults)

        let reloaded = HostStore(defaults: defaults, secrets: secrets)

        #expect(reloaded.hosts.map(\.id) == [tui.id, core.id])
        #expect(reloaded.hosts.last == core)
        #expect(reloaded.hosts.last?.serverKind == .herdrCore)
        // The shared copy goes at once, so an older build cannot show it, and
        // removing the Host cannot bring it back as Herdr TUI.
        #expect(try persistedHostIDs(in: defaults) == [tui.id])
        try reloaded.remove(core.id)
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts.map(\.id) == [tui.id])
    }

    @Test func theMergedOrderSurvivesAReload() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        // Each on its own machine: records at one address are one Host and
        // share its name.
        let first = Host.fixture(name: "First", address: "first.example")
        let core = coreHost(name: "Core")
        let second = Host.fixture(name: "Second", address: "second.example")
        let lastCore = coreHost(name: "Last core", address: "last-core.example")
        for host in [first, core, second, lastCore] { try store.add(host) }

        #expect(HostStore(defaults: defaults, secrets: secrets).hosts == [first, core, second, lastCore])

        // A Herdr TUI Host added since the order was written follows it.
        let third = Host.fixture(name: "Third", address: "third.example")
        try store.add(third)
        #expect(store.hosts == [first, core, second, lastCore, third])
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts == store.hosts)

        // The order only names Hosts that still exist.
        try store.remove(second.id)
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts == [first, core, lastCore, third])
    }

    /// Ids the order lacks follow in the shared catalog's order: an older
    /// build reordered nothing, but it added and removed Hosts behind it.
    @Test func idsTheOrderLacksFollowInTheSharedCatalogsOrder() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let removedByOlderBuild = Host.fixture(name: "Removed")
        let core = coreHost()
        try store.add(removedByOlderBuild)
        try store.add(core)
        let (a, b) = (UUID(), UUID())

        writeOlderBuildCatalog([(b, "B"), (a, "A")], to: defaults)

        #expect(HostStore(defaults: defaults, secrets: secrets).hosts.map(\.id) == [core.id, b, a])
    }

    @Test func aHostWithoutAKindInTheSharedCatalogLoadsAsHerdrTUI() throws {
        let defaults = InMemoryUserDefaults()
        let id = UUID()
        writeOlderBuildCatalog([(id, "Old")], to: defaults)

        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())

        #expect(store.hosts.map(\.id) == [id])
        #expect(store.hosts.first?.serverKind == .herdrTUI)
    }

    @Test func aHostWithAnEndpointStaysHerdrTUIInTheSharedCatalog() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let endpoint = try #require(HerdrEndpoint(
            socketPath: "/srv/app/herdr/herdr.sock", executablePath: "/srv/app/bin/herdr"))
        let host = Host(
            address: "box.example", username: "dev", serverKind: .herdrCore, herdrEndpoint: endpoint)

        try HostStore(defaults: defaults, secrets: secrets).add(host)

        #expect(try persistedHostIDs(in: defaults) == [host.id])
        #expect(defaults.data(forKey: Self.coreKey) == nil)
        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.hosts == [host])
        #expect(reloaded.hosts.first?.serverKind == .herdrTUI)
    }

    @Test func unknownKindInTheCoreCatalogSkipsOnlyThatHostAndSurvivesCatalogEdits() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let known = coreHost(name: "Known")
        let futureID = UUID()
        let knownJSON = String(decoding: try JSONEncoder().encode(known), as: UTF8.self)
        let catalog = Data("""
            {"version":1,"order":["\(known.id.uuidString)"],"hosts":[\(knownJSON),
              {"id":"\(futureID.uuidString)","name":"Future","address":"future.example",
               "port":22,"username":"dev","authMethod":"deviceKey",
               "serverKind":"future-core","futureField":"preserve-me"}]}
            """.utf8)
        defaults.set(catalog, forKey: Self.coreKey)

        let store = HostStore(defaults: defaults, secrets: secrets)
        #expect(store.hosts == [known])
        #expect(store.catalogLoadError == nil)
        #expect(defaults.data(forKey: Self.coreKey) == catalog)

        var edited = known
        edited.name = "Edited"
        try store.update(edited)
        let added = coreHost(name: "Added")
        try store.add(added)
        try store.remove(known.id)

        let future = try #require(persistedHosts(in: defaults, key: Self.coreKey).first {
            $0["id"] as? String == futureID.uuidString
        })
        #expect(future["serverKind"] as? String == "future-core")
        #expect(future["futureField"] as? String == "preserve-me")
        #expect(try persistedHostIDs(in: defaults, key: Self.coreKey) == [futureID, added.id])
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts == [added])
    }

    @Test(arguments: [
        "not-json", #"{"version":2,"hosts":[]}"#, #"[{"authMethod":"deviceKey"}]"#,
    ])
    func anUnreadableCoreCatalogLeavesHerdrTUIHostsAloneAndIsNeverWritten(_ corrupt: String) throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let tui = Host.fixture(name: "TUI")
        let waiting = Host(address: "new.example", username: "dev", serverKind: .unconfirmed)
        let first = HostStore(defaults: defaults, secrets: secrets)
        try first.add(tui)
        try first.add(waiting)
        let shared = defaults.data(forKey: "hosts")
        defaults.set(Data(corrupt.utf8), forKey: Self.coreKey)

        let store = HostStore(defaults: defaults, secrets: secrets)

        #expect(store.catalogLoadError == nil)
        #expect(store.coreCatalogLoadError == .catalogUnreadable)
        #expect(store.hosts == [tui, waiting])
        #expect(defaults.data(forKey: "hosts") == shared)

        // Nothing goes to the catalog nobody can read.
        #expect(throws: HostStoreError.catalogUnreadable) { try store.add(coreHost()) }
        #expect(throws: HostStoreError.catalogUnreadable) {
            try store.confirmServerKind(.herdrCore, for: waiting.id)
        }
        #expect(store.hosts.map(\.serverKind) == [.herdrTUI, .unconfirmed])
        #expect(defaults.data(forKey: "hosts") == shared)

        // Herdr TUI Hosts go on as they did.
        var edited = tui
        edited.name = "Edited"
        try store.update(edited)
        let added = Host.fixture(name: "Added")
        try store.add(added)
        try store.remove(waiting.id)
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts.map(\.name) == ["Edited", "Added"])
        #expect(defaults.data(forKey: Self.coreKey) == Data(corrupt.utf8))
    }

    @Test func anUnreadableSharedCatalogStillHidesEveryHost() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        try HostStore(defaults: defaults, secrets: secrets).add(coreHost())
        let core = defaults.data(forKey: Self.coreKey)
        defaults.set(Data("not-json".utf8), forKey: "hosts")

        let store = HostStore(defaults: defaults, secrets: secrets)

        #expect(store.catalogLoadError == .catalogUnreadable)
        #expect(store.hosts.isEmpty)
        #expect(throws: HostStoreError.catalogUnreadable) { try store.add(coreHost()) }
        #expect(defaults.data(forKey: Self.coreKey) == core)
    }

    // MARK: Which Hosts device memory may be swept against

    @Test func aCatalogOfOnlyReadableHostsKeepsNothingOutOfSight() throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        try store.add(coreHost())
        #expect(store.hostsOutOfSight == [])
    }

    @Test func aHostThisBuildCannotReadIsOutOfSightNotGone() throws {
        let defaults = InMemoryUserDefaults()
        let futureCore = UUID()
        let futureShared = UUID()
        func catalog(_ id: UUID) -> Data {
            Data(
                """
                {"version":1,"hosts":[{"id":"\(id.uuidString)","name":"Future","address":"f.example",
                  "port":22,"username":"dev","authMethod":"deviceKey","serverKind":"future-kind"}]}
                """.utf8)
        }
        defaults.set(catalog(futureCore), forKey: Self.coreKey)
        defaults.set(catalog(futureShared), forKey: "hosts")

        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())

        #expect(store.hosts.isEmpty)
        #expect(store.catalogLoadError == nil)
        #expect(store.hostsOutOfSight == [futureCore, futureShared])
    }

    @Test func aCatalogThatCannotBeReadSaysNothingOfWhichHostsExist() throws {
        for key in ["hosts", Self.coreKey] {
            let defaults = InMemoryUserDefaults()
            defaults.set(Data("not-json".utf8), forKey: key)
            let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
            #expect(store.hostsOutOfSight == nil, "\(key)")
        }
    }

    @Test func aVanishedSharedCatalogAfterPriorSaveIsUnreadableAndRefusesAdd() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        try HostStore(defaults: defaults, secrets: secrets).add(Host.fixture(name: "Saved"))
        defaults.removeObject(forKey: "hosts")

        let store = HostStore(defaults: defaults, secrets: secrets)

        #expect(store.catalogLoadError == .catalogUnreadable)
        #expect(store.isCatalogUnavailable)
        #expect(store.hosts.isEmpty)
        #expect(store.hostsOutOfSight == nil)
        #expect(throws: HostStoreError.catalogUnreadable) {
            try store.add(Host.fixture(name: "Replacement"))
        }
        #expect(defaults.object(forKey: "hosts") == nil)
    }

    @Test func aVanishedKindOnlyCatalogAfterPriorSaveIsUnreadableAndRefusesAdd() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        try HostStore(defaults: defaults, secrets: secrets).add(coreHost())
        defaults.removeObject(forKey: Self.coreKey)

        let store = HostStore(defaults: defaults, secrets: secrets)

        #expect(store.catalogLoadError == .catalogUnreadable)
        #expect(store.isCatalogUnavailable)
        #expect(store.hosts.isEmpty)
        #expect(store.hostsOutOfSight == nil)
        #expect(throws: HostStoreError.catalogUnreadable) {
            try store.add(Host.fixture(name: "Replacement"))
        }
        #expect(defaults.object(forKey: Self.coreKey) == nil)
    }

    @Test func removingTheLastHostStillReloadsAsAnEmptyWritableCatalog() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let first = Host.fixture(name: "Only")
        let initial = HostStore(defaults: defaults, secrets: secrets)
        try initial.add(first)
        try initial.remove(first.id)

        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.catalogLoadError == nil)
        #expect(!reloaded.isCatalogUnavailable)
        #expect(reloaded.hosts.isEmpty)
        let added = Host.fixture(name: "Next")
        try reloaded.add(added)
        #expect(HostStore(defaults: defaults, secrets: secrets).hosts == [added])
    }

    @Test func addRefusesToOverwriteAPersistedCatalogThatWasAbsentAtLaunch() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        // Store initializes while defaults appear completely empty.
        let emptyAtLaunch = HostStore(defaults: defaults, secrets: secrets)
        #expect(emptyAtLaunch.catalogLoadError == nil)
        #expect(emptyAtLaunch.hosts.isEmpty)

        // The real catalog becomes visible in defaults later.
        let seededDefaults = InMemoryUserDefaults()
        let saved = Host.fixture(name: "Original")
        try HostStore(defaults: seededDefaults, secrets: InMemorySecretStore()).add(saved)
        let savedBytes = try #require(seededDefaults.data(forKey: "hosts"))
        defaults.set(savedBytes, forKey: "hosts")

        let replacement = Host.fixture(name: "Replacement", authMethod: .password)
        #expect(throws: HostStoreError.catalogUnreadable) {
            try emptyAtLaunch.add(replacement, password: "secret")
        }
        #expect(emptyAtLaunch.catalogLoadError == .catalogUnreadable)
        #expect(emptyAtLaunch.hosts.isEmpty)
        #expect(defaults.data(forKey: "hosts") == savedBytes)
        #expect(try emptyAtLaunch.password(for: replacement) == nil)
    }

    @Test func loadingDefersWhileProtectedDataIsUnavailableAndReloadsOnceAvailable() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let saved = Host.fixture(name: "Saved")
        try HostStore(defaults: defaults, secrets: secrets).add(saved)
        let savedBytes = try #require(defaults.data(forKey: "hosts"))

        var protectedDataAvailable = false
        let store = HostStore(
            defaults: defaults, secrets: secrets,
            isProtectedDataAvailable: { protectedDataAvailable })

        #expect(store.isAwaitingProtectedData)
        #expect(store.isCatalogUnavailable)
        #expect(store.catalogLoadError == nil)
        #expect(store.hosts.isEmpty)
        #expect(store.hostsOutOfSight == nil)
        #expect(throws: HostStoreError.catalogUnreadable) {
            try store.add(Host.fixture(name: "WhileLocked"))
        }
        #expect(defaults.data(forKey: "hosts") == savedBytes)
        #expect(!store.reloadIfAwaitingProtectedData())

        protectedDataAvailable = true
        #expect(store.reloadIfAwaitingProtectedData())
        #expect(!store.isAwaitingProtectedData)
        #expect(!store.isCatalogUnavailable)
        #expect(store.hosts == [saved])
        #expect(store.hostsOutOfSight == [])
        // A second call after loading is a no-op.
        #expect(!store.reloadIfAwaitingProtectedData())
    }

    @Test func addPersistsAcrossInstances() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let host = Host.fixture(name: "Workbox")

        try HostStore(defaults: defaults, secrets: secrets).add(host)

        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.hosts == [host])
    }

    @Test func legacyCatalogMissingNewFieldsMigratesWithDefaults() throws {
        let defaults = InMemoryUserDefaults()
        let id = UUID()
        let legacy = """
            [{"id":"\(id.uuidString)","name":"Old","address":"old.example","port":22,
              "username":"dev","authMethod":"deviceKey"}]
            """
        defaults.set(Data(legacy.utf8), forKey: "hosts")

        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())

        let host = try #require(store.hosts.first)
        #expect(host.sessionName == "")
        // Hosts saved before jump-host support must keep connecting directly.
        #expect(!host.primaryRoute.usesJumpHost)
        #expect(host.primaryRoute.jumpPort == 22)
    }

    @Test func legacyCatalogMigrationPreservesAnUnknownAuthHost() throws {
        let defaults = InMemoryUserDefaults()
        let knownID = UUID()
        let unknownID = UUID()
        let legacy = Data("""
            [
              {"id":"\(knownID.uuidString)","name":"Known","address":"known.example",
               "port":22,"username":"dev","authMethod":"deviceKey"},
              {"id":"\(unknownID.uuidString)","name":"Future","address":"future.example",
               "port":22,"username":"dev","authMethod":"futureKey","futureField":42}
            ]
            """.utf8)
        defaults.set(legacy, forKey: "hosts")

        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())

        #expect(store.hosts.map(\.id) == [knownID])
        #expect(store.catalogLoadError == nil)
        let futureField = try #require(
            persistedHost(id: unknownID, in: defaults)["futureField"] as? NSNumber)
        #expect(futureField.intValue == 42)
        #expect(try persistedHostIDs(in: defaults) == [knownID, unknownID])
    }

    @Test func unknownKindSkipsOnlyThatHostAndSurvivesCatalogEdits() throws {
        let defaults = InMemoryUserDefaults()
        let known = Host.fixture(name: "Known")
        let futureID = UUID()
        let knownJSON = String(decoding: try JSONEncoder().encode(known), as: UTF8.self)
        let catalog = Data("""
            {"version":1,"hosts":[\(knownJSON),
              {"id":"\(futureID.uuidString)","name":"Future","address":"future.example",
               "port":22,"username":"dev","authMethod":"deviceKey",
               "serverKind":"future-core","futureField":"preserve-me"}]}
            """.utf8)
        defaults.set(catalog, forKey: "hosts")
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        #expect(store.hosts == [known])
        #expect(store.catalogLoadError == nil)
        #expect(defaults.data(forKey: "hosts") == catalog)

        var edited = known
        edited.name = "Edited"
        try store.update(edited)
        let added = Host.fixture(name: "Added")
        try store.add(added)
        try store.remove(known.id)
        let future = try persistedHost(id: futureID, in: defaults)
        #expect(future["serverKind"] as? String == "future-core")
        #expect(future["futureField"] as? String == "preserve-me")
        #expect(try persistedHostIDs(in: defaults) == [futureID, added.id])
        #expect(HostStore(defaults: defaults, secrets: InMemorySecretStore()).hosts == [added])
    }

    @Test(arguments: [ServerKind.herdrTUI, .herdrCore])
    func updateRefusesAServerKindChange(_ kind: ServerKind) throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let host = Host(
            name: "Desktop", address: "box.example", username: "dev", authMethod: .password,
            serverKind: kind)
        try store.add(host, password: "old password")
        let saved = defaults.dictionaryRepresentation().filter { $0.key.lowercased().contains("hosts") }
        var switched = host
        switched.serverKind = kind == .herdrTUI ? .herdrCore : .herdrTUI
        switched.name = "Switched"

        #expect(throws: HostStoreError.serverKindChanged) {
            try store.update(switched, password: "new password")
        }

        #expect(store.hosts == [host])
        #expect(try store.password(for: host) == "old password")
        let unchanged = defaults.dictionaryRepresentation().filter { $0.key.lowercased().contains("hosts") }
        #expect(NSDictionary(dictionary: unchanged).isEqual(to: saved))
    }

    /// The warning about a Host Heeler cannot reach applies to every kind, and
    /// only while the Host is disconnected.
    @Test(arguments: [false, true])
    func removalOfAKeyedCoreHostWarnsOnlyWhileDisconnected(_ connected: Bool) throws {
        let host = Host(name: "Desktop", address: "box.example", username: "dev", serverKind: .herdrCore)
        let removal = HostRemovalStore(store: HostStore(volatileHosts: [host]))

        removal.requestRemoval([host.id], dependencies: HostRemovalDependencies(
            isConnected: { _ in connected }, hasNotificationKey: { _ in true }))

        let request = try #require(removal.pendingRequest)
        #expect(request.leavesNotificationsBehind == !connected)
        #expect(request.message.contains("Connect to it first to stop them.") == !connected)
        #expect(!request.message.contains("legacy"))
    }

    @Test func unknownAuthMethodSkipsOnlyThatHost() throws {
        let defaults = InMemoryUserDefaults()
        let firstID = UUID()
        let unknownID = UUID()
        let secondID = UUID()
        let catalog = Data("""
            {"version":1,"hosts":[
              {"id":"\(firstID.uuidString)","name":"First","address":"first.example",
               "port":22,"username":"dev","authMethod":"deviceKey"},
              {"id":"\(unknownID.uuidString)","name":"Future","address":"future.example",
               "port":22,"username":"dev","authMethod":"hardwareBackedKey",
               "futureField":"preserve-me"},
              {"id":"\(secondID.uuidString)","name":"Second","address":"second.example",
               "port":22,"username":"dev","authMethod":"password"}
            ]}
            """.utf8)
        defaults.set(catalog, forKey: "hosts")

        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())

        #expect(store.hosts.map(\.id) == [firstID, secondID])
        #expect(store.catalogLoadError == nil)
        // Loading an older build must not rewrite the future Host out of the
        // persisted catalog merely because it cannot display that entry.
        #expect(defaults.data(forKey: "hosts") == catalog)

        let added = Host.fixture(name: "Added")
        try store.add(added)
        #expect(try persistedHost(id: unknownID, in: defaults)["futureField"] as? String
            == "preserve-me")
        #expect(try persistedHostIDs(in: defaults) == [firstID, unknownID, secondID, added.id])

        var first = try #require(store.hosts.first { $0.id == firstID })
        first.name = "Edited"
        try store.update(first)
        #expect(try persistedHost(id: unknownID, in: defaults)["authMethod"] as? String
            == "hardwareBackedKey")
        #expect(try persistedHostIDs(in: defaults) == [firstID, unknownID, secondID, added.id])

        try store.remove(secondID)
        #expect(try persistedHost(id: unknownID, in: defaults)["futureField"] as? String
            == "preserve-me")
        #expect(try persistedHostIDs(in: defaults) == [firstID, unknownID, added.id])
    }

    @Test func endpointHostRoundTripsThroughTheStore() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let endpoint = try #require(
            HerdrEndpoint(
                socketPath:
                    "/Users/dev/Library/Application Support/Example/herdr/sessions/work/herdr.sock",
                executablePath: "/Users/dev/Library/Application Support/Example/bin/herdr"))
        let host = Host(
            name: "Studio app", username: "dev", herdrEndpoint: endpoint,
            routes: [
                HostRoute(address: "studio.local"),
                HostRoute(address: "100.64.0.7", port: 2222, overlayNetworkID: UUID()),
            ])

        try HostStore(defaults: defaults, secrets: secrets).add(host)

        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.hosts == [host])
        let stored = try #require(
            persistedHost(id: host.id, in: defaults)["herdrEndpoint"] as? [String: Any])
        #expect(stored["socketPath"] as? String == endpoint.socketPath)
        #expect(stored["executablePath"] as? String == endpoint.executablePath)
        #expect(try persistedCatalogVersion(in: defaults) == 1)
    }

    /// Loading a legacy Host leaves its bytes alone; a later save migrates
    /// its route without inventing a Herdr Endpoint.
    @Test func savingALegacyHostAddsRoutesButNoEndpoint() throws {
        let defaults = InMemoryUserDefaults()
        let id = UUID()
        let catalog = Data("""
            {"version":1,"hosts":[
              {"id":"\(id.uuidString)","name":"Old","address":"old.example","port":22,
               "username":"dev","authMethod":"deviceKey","sessionName":"work",
               "jumpAddress":"","jumpPort":22,"jumpUsername":""}
            ]}
            """.utf8)
        defaults.set(catalog, forKey: "hosts")

        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        var host = try #require(store.hosts.first)
        #expect(host.herdrEndpoint == nil)
        #expect(defaults.data(forKey: "hosts") == catalog)

        host.name = "Edited"
        try store.update(host)

        let keys = try Set(persistedHost(id: id, in: defaults).keys)
        #expect(keys == [
            "id", "name", "address", "port", "username", "authMethod", "sessionName",
            "jumpAddress", "jumpPort", "jumpUsername", "routes", "serverKind",
        ])
        #expect(try persistedHost(id: id, in: defaults)["serverKind"] as? String == "herdrTUI")
        #expect(try persistedCatalogVersion(in: defaults) == 1)
    }

    /// An endpoint this build cannot read hides only its Host, as an unknown
    /// authentication method does, instead of connecting that Host to the
    /// user's own herdr; the raw entry survives later writes.
    @Test func unreadableEndpointSkipsOnlyThatHost() throws {
        let defaults = InMemoryUserDefaults()
        let firstID = UUID()
        let unreadableID = UUID()
        let wrongTypeID = UUID()
        let nullEndpointID = UUID()
        let catalog = Data("""
            {"version":1,"hosts":[
              {"id":"\(firstID.uuidString)","name":"First","address":"first.example",
               "port":22,"username":"dev","authMethod":"deviceKey"},
              {"id":"\(unreadableID.uuidString)","name":"Custom","address":"custom.example",
               "port":22,"username":"dev","authMethod":"deviceKey",
               "herdrEndpoint":{"socketPath":"/tmp/custom.sock","executablePath":"/opt/bin/herdr"}},
              {"id":"\(wrongTypeID.uuidString)","name":"Future","address":"future.example",
               "port":22,"username":"dev","authMethod":"deviceKey",
               "herdrEndpoint":"future-endpoint"},
              {"id":"\(nullEndpointID.uuidString)","name":"Null","address":"null.example",
               "port":22,"username":"dev","authMethod":"password","herdrEndpoint":null}
            ]}
            """.utf8)
        defaults.set(catalog, forKey: "hosts")

        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())

        #expect(store.hosts.map(\.id) == [firstID, nullEndpointID])
        #expect(store.hosts.compactMap(\.herdrEndpoint).isEmpty)
        #expect(store.catalogLoadError == nil)
        #expect(defaults.data(forKey: "hosts") == catalog)

        let added = Host.fixture(name: "Added")
        try store.add(added)

        let preserved = try #require(
            persistedHost(id: unreadableID, in: defaults)["herdrEndpoint"] as? [String: Any])
        #expect(preserved["socketPath"] as? String == "/tmp/custom.sock")
        #expect(preserved["executablePath"] as? String == "/opt/bin/herdr")
        #expect(try persistedHost(id: wrongTypeID, in: defaults)["herdrEndpoint"] as? String
            == "future-endpoint")
        #expect(try persistedHostIDs(in: defaults)
            == [firstID, unreadableID, wrongTypeID, nullEndpointID, added.id])
        #expect(try persistedCatalogVersion(in: defaults) == 1)
    }

    @Test func malformedKnownAuthHostStillMakesTheCatalogUnreadable() throws {
        let defaults = InMemoryUserDefaults()
        let catalog = Data("""
            {"version":1,"hosts":[
              {"id":"\(UUID().uuidString)","name":"Broken","address":"broken.example",
               "port":"twenty-two","username":"dev","authMethod":"deviceKey"}
            ]}
            """.utf8)
        defaults.set(catalog, forKey: "hosts")

        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())

        #expect(store.hosts.isEmpty)
        #expect(store.catalogLoadError == .catalogUnreadable)
        #expect(defaults.data(forKey: "hosts") == catalog)
    }

    @Test func corruptCatalogCannotBeSilentlyOverwritten() throws {
        let defaults = InMemoryUserDefaults()
        let corrupt = Data("not-json".utf8)
        defaults.set(corrupt, forKey: "hosts")
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())

        #expect(throws: HostStoreError.catalogUnreadable) {
            try store.add(Host.fixture())
        }
        #expect(defaults.data(forKey: "hosts") == corrupt)
    }

    @Test func updateReplacesTheStoredHost() throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        var host = Host.fixture()
        try store.add(host)

        host.routes[0].address = "renamed.example"
        try store.update(host)

        #expect(store.hosts == [host])
    }

    @Test func updateUnknownHostThrows() throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())

        #expect(throws: HostStoreError.unknownHost) {
            try store.update(Host.fixture())
        }
    }

    @Test func removeDeletesHostAndItsPassword() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let host = Host.fixture(authMethod: .password)
        try store.add(host, password: "hunter2")

        try store.remove(host.id)

        #expect(store.hosts.isEmpty)
        #expect(try store.password(for: host) == nil)
    }

    /// Every platform's cleanup found these left behind (#587).
    @Test func confirmedRemovalForgetsTheHostsRecordsOnceItLeftTheCatalog() async throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let host = Host.fixture(name: "Workbox")
        try store.add(host)
        let removal = HostRemovalStore(store: store)
        let log = RemovedHostLog()
        let dependencies = HostRemovalDependencies(
            didRemoveHost: { id in log.entries.append((id, false)) },
            forgetHostRecords: { id in log.entries.append((id, store.hosts.contains { $0.id == id })) })

        removal.requestRemoval([host.id], dependencies: dependencies)
        let request = try #require(removal.pendingRequest)
        #expect(request.message.contains("its trusted host key"))
        await removal.confirmRemoval(request, dependencies: dependencies)

        #expect(log.entries.map(\.id) == [host.id, host.id])
        #expect(log.entries.last?.wasStillInCatalog == false)
    }

    /// Only the removed Host's own trust goes. An endpoint's, as a Jump Host
    /// shared with another Host keeps, stays, and so does another Host's.
    @Test func forgettingAHostDropsOnlyItsOwnTrustAndRecentWorkspace() async throws {
        nonisolated(unsafe) let defaults = InMemoryUserDefaults()
        let knownHosts = UserDefaultsKnownHostsStore(defaults: defaults)
        let removed = UUID()
        let other = UUID()
        let key = HostKeyFingerprint(publicKeyBlob: Data("key".utf8))
        for id in [removed, other] {
            let trust = HostKeyTrust.hostKey(id)
            await knownHosts.setFingerprint(key, host: trust.host, port: trust.port)
        }
        await knownHosts.setFingerprint(key, host: "jump.example", port: 22)
        let recents = RecentLaunchStore(defaults: defaults)
        let removedHost = Host.fixture(id: removed, address: "removed.example")
        let otherHost = Host.fixture(id: other, address: "other.example")
        recents.rememberHost(removed)
        recents.rememberHost(other)
        recents.rememberWorkspace("w1", for: removed)
        recents.rememberWorkspace("w2", for: other)
        recents.useDirectory("/srv/removed", for: HostMachine.Connection(removedHost))
        recents.useDirectory("/srv/other", for: HostMachine.Connection(otherHost))

        await knownHosts.forgetHost(removed)
        recents.forgetWorkspace(for: removed)
        recents.forgetHost(removed)
        recents.forgetDirectory(for: HostMachine.Connection(removedHost))

        let removedTrust = HostKeyTrust.hostKey(removed)
        let otherTrust = HostKeyTrust.hostKey(other)
        #expect(await knownHosts.fingerprints(host: removedTrust.host, port: removedTrust.port).isEmpty)
        #expect(await knownHosts.fingerprints(host: otherTrust.host, port: otherTrust.port) == [key])
        #expect(await knownHosts.fingerprints(host: "jump.example", port: 22) == [key])
        #expect(recents.workspaceID(for: removed) == nil)
        #expect(recents.workspaceID(for: other) == "w2")
        #expect(recents.directories(for: HostMachine.Connection(removedHost)).recent.isEmpty)
        #expect(recents.directories(for: HostMachine.Connection(otherHost)).recent == ["/srv/other"])
        #expect(recents.preferredHostID(in: [removedHost, otherHost]) == other)
        #expect(recents.preferredHostID(in: [removedHost]) == nil)

        await knownHosts.forgetHost(other)
        await knownHosts.forgetHost(UUID())
        recents.forgetWorkspace(for: other)
        recents.forgetHost(other)
        recents.forgetHost(UUID())
        recents.forgetDirectory(for: HostMachine.Connection(otherHost))
        #expect(await knownHosts.fingerprints(host: "jump.example", port: 22) == [key])
        #expect(defaults.object(forKey: "recent-workspace-by-host") == nil)
        #expect(defaults.object(forKey: "recent-host-ids") == nil)
        #expect(defaults.object(forKey: "recent-directory-by-host") == nil)
    }

    /// Removing a Host that never opted in wrote an empty list (#587).
    @Test func turningOffAHostThatWasNeverOnWritesNothing() throws {
        let defaults = InMemoryUserDefaults()
        let preferences = LiveActivityPreferences(defaults: defaults)
        let host = UUID()

        preferences.setEnabled(false, for: host)
        #expect(defaults.object(forKey: "live-activity.enabled-hosts") == nil)

        preferences.setEnabled(true, for: host)
        #expect(defaults.stringArray(forKey: "live-activity.enabled-hosts") == [host.uuidString])
        preferences.setEnabled(false, for: host)
        #expect(defaults.object(forKey: "live-activity.enabled-hosts") == nil)
        #expect(!LiveActivityPreferences(defaults: defaults).isEnabled(for: host))
    }

    @Test func removalRequestRequiresExplicitConfirmation() async throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let host = Host.fixture(name: "Workbox", authMethod: .password)
        try store.add(host, password: "hunter2")
        let removal = HostRemovalStore(store: store)

        removal.requestRemoval([host.id])

        #expect(store.hosts == [host])
        #expect(try store.password(for: host) == "hunter2")
        let request = try #require(removal.pendingRequest)
        #expect(request.title == "Remove Workbox?")
        #expect(request.message.contains("Keychain"))
        #expect(request.message.contains("cannot be undone"))

        removal.cancelRemoval()
        #expect(removal.pendingRequest == nil)
        #expect(store.hosts == [host])

        removal.requestRemoval([host.id])
        await removal.confirmRemoval(try #require(removal.pendingRequest))

        #expect(removal.pendingRequest == nil)
        #expect(store.hosts.isEmpty)
        #expect(try store.password(for: host) == nil)
    }

    @Test func confirmedRemovalReportsEachHostOnceItLeavesTheCatalog() async throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let first = Host.fixture(name: "One")
        let second = Host.fixture(name: "Two")
        let kept = Host.fixture(name: "Kept")
        for host in [first, second, kept] { try store.add(host) }
        let removal = HostRemovalStore(store: store)
        let log = RemovedHostLog()
        let dependencies = HostRemovalDependencies(didRemoveHost: { id in
            log.entries.append((id, store.hosts.contains { $0.id == id }))
        })

        removal.requestRemoval([first.id, second.id])
        await removal.confirmRemoval(try #require(removal.pendingRequest), dependencies: dependencies)

        #expect(log.entries.map(\.id) == [first.id, second.id])
        #expect(log.entries.allSatisfy { !$0.wasStillInCatalog })
        #expect(store.hosts == [kept])
    }

    /// #414: the Host is revoked while it is still in the catalog (its
    /// Console connection ends with it), and its key goes before the catalog
    /// entry, so a key that cannot be deleted keeps the Host.
    @Test func confirmedRemovalRevokesThenForgetsTheKeyThenLeavesTheCatalog() async throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let host = Host.fixture(name: "Workbox")
        try store.add(host)
        let removal = HostRemovalStore(store: store)
        let steps = RemovalStepLog()
        let inFlight = HostRemovalsInFlight()
        let dependencies = HostRemovalDependencies(
            inFlight: inFlight,
            revokeNotifications: { host in
                let inCatalog = store.hosts.contains(host)
                steps.append("revoke inCatalog=\(inCatalog) inFlight=\(inFlight.contains(host.id))")
            },
            forgetNotificationKey: { id in
                steps.append("forgetKey inCatalog=\(store.hosts.contains { $0.id == id })")
            },
            didRemoveHost: { id in
                steps.append("didRemove inCatalog=\(store.hosts.contains { $0.id == id })")
            })

        removal.requestRemoval([host.id], dependencies: dependencies)
        await removal.confirmRemoval(try #require(removal.pendingRequest), dependencies: dependencies)

        #expect(
            steps.entries == [
                "revoke inCatalog=true inFlight=true",
                "forgetKey inCatalog=true",
                "didRemove inCatalog=false",
            ])
        #expect(store.hosts.isEmpty)
        #expect(!inFlight.contains(host.id))
        #expect(removal.errorMessage == nil)
    }

    @Test func aKeyThatCannotBeDeletedKeepsTheHost() async throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let host = Host.fixture(authMethod: .password)
        try store.add(host, password: "hunter2")
        let removal = HostRemovalStore(store: store)
        let log = RemovedHostLog()
        let dependencies = HostRemovalDependencies(
            forgetNotificationKey: { _ in throw KeychainError.unexpectedStatus(-1) },
            didRemoveHost: { id in log.entries.append((id, true)) })

        removal.requestRemoval([host.id], dependencies: dependencies)
        await removal.confirmRemoval(try #require(removal.pendingRequest), dependencies: dependencies)

        #expect(store.hosts == [host])
        #expect(try store.password(for: host) == "hunter2")
        #expect(log.entries.isEmpty)
        #expect(removal.errorMessage != nil)
        #expect(!dependencies.inFlight.contains(host.id))
    }

    /// Another window finished removing the Host while this removal waited
    /// on the Host: it is gone, which is what was asked for.
    @Test func aHostAlreadyGoneFromTheCatalogCountsAsRemoved() async throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let host = Host.fixture()
        try store.add(host)
        let removal = HostRemovalStore(store: store)
        let log = RemovedHostLog()
        let dependencies = HostRemovalDependencies(
            revokeNotifications: { host in try? store.remove(host.id) },
            didRemoveHost: { id in log.entries.append((id, false)) })

        removal.requestRemoval([host.id], dependencies: dependencies)
        await removal.confirmRemoval(try #require(removal.pendingRequest), dependencies: dependencies)

        #expect(store.hosts.isEmpty)
        #expect(removal.errorMessage == nil)
        #expect(log.entries.map(\.id) == [host.id])
    }

    @Test func aHostBeingRemovedCannotBeRequestedAgain() async throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let host = Host.fixture()
        try store.add(host)
        let removal = HostRemovalStore(store: store)
        let other = HostRemovalStore(store: store)
        var dependencies = HostRemovalDependencies()
        dependencies.revokeNotifications = { [dependencies] host in
            other.requestRemoval([host.id], dependencies: dependencies)
        }

        removal.requestRemoval([host.id], dependencies: dependencies)
        await removal.confirmRemoval(try #require(removal.pendingRequest), dependencies: dependencies)

        #expect(other.pendingRequest == nil)
        #expect(store.hosts.isEmpty)
    }

    /// Two windows raised a confirmation for the same Host before either
    /// confirmed: the second confirmation, while the first still waits on
    /// the Host, neither repeats the removal nor ends it early.
    @Test(.timeLimit(.minutes(1)))
    func aSecondConfirmationOfAHostBeingRemovedDoesNothing() async throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let host = Host.fixture()
        try store.add(host)
        let first = HostRemovalStore(store: store)
        let second = HostRemovalStore(store: store)
        let steps = RemovalStepLog()
        let hold = FirstRevokeHold()
        let dependencies = HostRemovalDependencies(
            revokeNotifications: { _ in
                steps.append("revoke")
                await hold.holdFirst()
            },
            didRemoveHost: { _ in steps.append("didRemove") })
        first.requestRemoval([host.id], dependencies: dependencies)
        second.requestRemoval([host.id], dependencies: dependencies)
        let firstRequest = try #require(first.pendingRequest)
        let secondRequest = try #require(second.pendingRequest)

        let firstRemoval = Task {
            await first.confirmRemoval(firstRequest, dependencies: dependencies)
        }
        await hold.untilHeld()
        await second.confirmRemoval(secondRequest, dependencies: dependencies)

        #expect(steps.entries == ["revoke"])
        #expect(dependencies.inFlight.contains(host.id))
        #expect(store.hosts == [host])

        hold.release()
        await firstRemoval.value

        #expect(steps.entries == ["revoke", "didRemove"])
        #expect(!dependencies.inFlight.contains(host.id))
        #expect(store.hosts.isEmpty)
        #expect(first.errorMessage == nil && second.errorMessage == nil)
    }

    @Test(arguments: [
        (connected: false, keyed: true, deletesKey: true, warns: true),
        (connected: true, keyed: true, deletesKey: true, warns: false),
        (connected: false, keyed: false, deletesKey: false, warns: false),
        (connected: true, keyed: false, deletesKey: false, warns: false),
    ])
    func removalCopyNamesTheNotificationKeyAndAnUnreachableHost(
        _ state: (connected: Bool, keyed: Bool, deletesKey: Bool, warns: Bool)
    ) throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let host = Host.fixture(name: "Workbox")
        try store.add(host)
        let removal = HostRemovalStore(store: store)
        let dependencies = HostRemovalDependencies(
            isConnected: { _ in state.connected },
            hasNotificationKey: { _ in state.keyed })

        removal.requestRemoval([host.id], dependencies: dependencies)

        let message = try #require(removal.pendingRequest).message
        #expect(message.contains("Keychain"))
        #expect(message.hasSuffix("This cannot be undone."))
        #expect(message.contains("Notification Key") == state.deletesKey)
        #expect(
            message.contains(
                "Heeler can't reach this Host, so it may keep sending notifications to this "
                    + "device. Connect to it first to stop them.")
                == state.warns)
    }

    @Test func passwordRoundTripsThroughTheSecretStore() throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let host = Host.fixture(authMethod: .password)

        try store.add(host, password: "hunter2")

        #expect(try store.password(for: host) == "hunter2")
        // The catalog record itself never carries the secret.
        #expect(defaults.data(forKey: "hosts").map { String(decoding: $0, as: UTF8.self) }?
            .contains("hunter2") == false)
    }

    @Test func editKeepingPasswordFieldEmptyPreservesTheStoredPassword() throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        var host = Host.fixture(authMethod: .password)
        try store.add(host, password: "hunter2")

        host.routes[0].port = 2222
        try store.update(host, password: nil)

        #expect(try store.password(for: host) == "hunter2")
    }

    @Test func switchingToDeviceKeyDeletesTheStoredPassword() throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        var host = Host.fixture(authMethod: .password)
        try store.add(host, password: "hunter2")

        host.authMethod = .deviceKey
        try store.update(host)

        #expect(try store.password(for: host) == nil)
    }

    @Test func switchingToRSAKeyDeletesTheStoredPassword() throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        var host = Host.fixture(authMethod: .password)
        try store.add(host, password: "hunter2")

        host.authMethod = .rsaKey
        try store.update(host)

        #expect(try store.password(for: host) == nil)
    }

    @Test func removalFailureStaysVisibleAndKeepsTheHost() async throws {
        let defaults = InMemoryUserDefaults()
        let secrets = RemovalFailingSecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let host = Host.fixture(authMethod: .password)
        try store.add(host, password: "hunter2")
        secrets.failRemovals()
        let removal = HostRemovalStore(store: store)
        let log = RemovedHostLog()
        let dependencies = HostRemovalDependencies(didRemoveHost: { id in
            log.entries.append((id, true))
        })

        removal.requestRemoval([host.id])
        await removal.confirmRemoval(try #require(removal.pendingRequest), dependencies: dependencies)

        #expect(store.hosts == [host])
        #expect(log.entries.isEmpty, "a Host that is still saved keeps its other state")
        #expect(removal.errorMessage != nil)
        removal.dismissError()
        #expect(removal.errorMessage == nil)
    }

    @Test func sortOrderPersistsAndOrdersByNameWithNaturalTieBreaking() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let host10 = Host.fixture(name: "Host 10", address: "ten.example")
        let alphaZ = Host.fixture(name: "Alpha", address: "z.example")
        let host2 = Host.fixture(name: "Host 2", address: "two.example")
        let alphaA = Host.fixture(name: "Alpha", address: "a.example")
        for host in [host10, alphaZ, host2, alphaA] { try store.add(host) }

        store.setSortOrder(.nameAscending)
        #expect(store.sortOrder == .nameAscending)
        #expect(store.hosts.map(\.id) == [alphaA.id, alphaZ.id, host2.id, host10.id])

        let reloadedAsc = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloadedAsc.sortOrder == .nameAscending)
        #expect(reloadedAsc.hosts.map(\.id) == [alphaA.id, alphaZ.id, host2.id, host10.id])

        reloadedAsc.setSortOrder(.nameDescending)
        #expect(reloadedAsc.hosts.map(\.id) == [host10.id, host2.id, alphaA.id, alphaZ.id])

        let reloadedDesc = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloadedDesc.sortOrder == .nameDescending)
        #expect(reloadedDesc.hosts.map(\.id) == [host10.id, host2.id, alphaA.id, alphaZ.id])
    }

    @Test func switchingAutomaticAndManualPreservesCustomOrderWithoutMutatingKindCatalogOrder() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let first = Host.fixture(name: "Zulu", address: "zulu.example")
        let core = coreHost(name: "Alpha", address: "alpha.example")
        let third = Host.fixture(name: "Mike", address: "mike.example")
        for host in [first, core, third] { try store.add(host) }

        store.moveMachines(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(store.sortOrder == .manual)
        #expect(store.hosts.map(\.id) == [third.id, first.id, core.id])

        store.setSortOrder(.nameAscending)
        #expect(store.hosts.map(\.id) == [core.id, third.id, first.id])

        var renamedCore = core
        renamedCore.name = "Aardvark"
        try store.update(renamedCore)
        let coreData = try #require(defaults.data(forKey: Self.coreKey))
        let coreJSON = try #require(JSONSerialization.jsonObject(with: coreData) as? [String: Any])
        let persistedOrder = try #require(coreJSON["order"] as? [String])
        #expect(persistedOrder == [first.id.uuidString, core.id.uuidString, third.id.uuidString])

        store.setSortOrder(.manual)
        #expect(store.hosts.map(\.id) == [third.id, first.id, core.id])

        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.sortOrder == .manual)
        #expect(reloaded.hosts.map(\.id) == [third.id, first.id, core.id])
    }

    @Test func movingMultiServerMachineKeepsMembersContiguousAndMetadataIntact() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let alphaTUI = Host(name: "Alpha", address: "alpha.example", username: "dev", serverKind: .herdrTUI)
        let beta = Host(name: "Beta", address: "beta.example", username: "dev", serverKind: .herdrTUI)
        let alphaCore = Host(
            name: "Alpha", address: "alpha.example", username: "dev", serverKind: .herdrCore, sessionName: "default")
        for host in [alphaTUI, beta, alphaCore] { try store.add(host) }

        store.moveMachines(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(store.machines.map(\.name) == ["Beta", "Alpha"])
        #expect(store.hosts.map(\.id) == [beta.id, alphaTUI.id, alphaCore.id])
        let movedAlpha = try #require(store.machines.last)
        #expect(movedAlpha.representative.id == alphaTUI.id)
        #expect(movedAlpha.members.map(\.id) == [alphaTUI.id, alphaCore.id])
        #expect(movedAlpha.members.allSatisfy { $0.serverLabel != nil })

        store.setSortOrder(.nameAscending)
        #expect(store.machines.map(\.name) == ["Alpha", "Beta"])
        #expect(store.hosts.map(\.id) == [alphaTUI.id, alphaCore.id, beta.id])
    }

    @Test func turnOnAndHoldHostPreserveManualSlot() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let hostA = Host.fixture(name: "Alpha", address: "a.example")
        let hostB = Host.fixture(name: "Beta", address: "b.example")
        let hostC = Host.fixture(name: "Charlie", address: "c.example")
        for host in [hostA, hostB, hostC] { try store.add(host) }

        store.moveMachines(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(store.machines.map(\.name) == ["Charlie", "Alpha", "Beta"])

        let charlieCore = try store.turnOn(HostServerKey(kind: .herdrCore, name: ""), onHostOf: hostC.id)
        #expect(store.machines.map(\.name) == ["Charlie", "Alpha", "Beta"])
        #expect(store.hosts.map(\.id) == [hostC.id, charlieCore.id, hostA.id, hostB.id])

        try store.remove(hostC.id)
        #expect(store.machines.map(\.name) == ["Charlie", "Alpha", "Beta"])
        #expect(store.hosts.map(\.id) == [charlieCore.id, hostA.id, hostB.id])

        let heldAlpha = try #require(try store.holdHost(beyond: hostA.id))
        try store.remove(hostA.id)
        #expect(store.machines.map(\.name) == ["Charlie", "Alpha", "Beta"])
        #expect(store.hosts.map(\.id) == [charlieCore.id, heldAlpha.id, hostB.id])

        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.machines.map(\.name) == ["Charlie", "Alpha", "Beta"])
        #expect(reloaded.hosts.map(\.id) == [charlieCore.id, heldAlpha.id, hostB.id])
    }

    @Test func renamingHostReordersImmediatelyWhenSortedByName() throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let beta = Host.fixture(name: "Beta", address: "beta.example")
        var gamma = Host.fixture(name: "Gamma", address: "gamma.example")
        try store.add(beta)
        try store.add(gamma)
        store.setSortOrder(.nameAscending)
        #expect(store.machines.map(\.name) == ["Beta", "Gamma"])

        gamma.name = "Alpha"
        try store.updateHost(with: gamma)
        #expect(store.machines.map(\.name) == ["Alpha", "Beta"])
    }

    @Test func movingMachinesWhileSortedByNameSwitchesToManualFromDisplayedOrder() throws {
        let defaults = InMemoryUserDefaults()
        let store = HostStore(defaults: defaults, secrets: InMemorySecretStore())
        let charlie = Host.fixture(name: "Charlie", address: "c.example")
        let alpha = Host.fixture(name: "Alpha", address: "a.example")
        let beta = Host.fixture(name: "Beta", address: "b.example")
        for host in [charlie, alpha, beta] { try store.add(host) }

        store.setSortOrder(.nameAscending)
        #expect(store.machines.map(\.name) == ["Alpha", "Beta", "Charlie"])

        store.moveMachines(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(store.sortOrder == .manual)
        #expect(store.machines.map(\.name) == ["Charlie", "Alpha", "Beta"])
    }

    @Test func updatingHostRouteKeepsManualOrderByHostID() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = InMemorySecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let first = Host.fixture(name: "First", address: "first.example")
        var second = Host.fixture(name: "Second", address: "second.example")
        try store.add(first)
        try store.add(second)

        store.moveMachines(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(store.hosts.map(\.id) == [second.id, first.id])

        second.routes[0].address = "renamed.example"
        second.routes[0].port = 2222
        try store.updateHost(with: second)

        #expect(store.hosts.map(\.id) == [second.id, first.id])
        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.hosts.map(\.id) == [second.id, first.id])
    }
}

/// What a confirmed removal did, in order.
@MainActor
private final class RemovalStepLog {
    private(set) var entries: [String] = []

    func append(_ entry: String) {
        entries.append(entry)
    }
}

/// Suspends the first revoke until released; later ones return at once,
/// so a repeated removal shows up as a second step instead of a hang.
@MainActor
private final class FirstRevokeHold {
    private var isHolding = false
    private var held: CheckedContinuation<Void, Never>?
    private var heldWaiter: CheckedContinuation<Void, Never>?

    func holdFirst() async {
        guard !isHolding else { return }
        isHolding = true
        heldWaiter?.resume()
        heldWaiter = nil
        await withCheckedContinuation { held = $0 }
    }

    func untilHeld() async {
        guard !isHolding else { return }
        await withCheckedContinuation { heldWaiter = $0 }
    }

    func release() {
        held?.resume()
        held = nil
    }
}

/// The Hosts a confirmed removal reported, and whether each was still in
/// the catalog when it was reported.
@MainActor
private final class RemovedHostLog {
    var entries: [(id: Host.ID, wasStillInCatalog: Bool)] = []
}

private final class RemovalFailingSecretStore: SecretStore {
    private let shouldFailRemoval = Mutex(false)

    func failRemovals() {
        shouldFailRemoval.withLock { $0 = true }
    }

    func read(account: String) throws -> Data? { nil }
    func readAll() throws -> [String: Data] { [:] }
    func write(_ secret: Data, account: String) throws {}

    func removeSecret(account: String) throws {
        if shouldFailRemoval.withLock({ $0 }) {
            throw KeychainError.unexpectedStatus(-1)
        }
    }
}

/// Notes which catalog each write touched, and both catalogs as the first write
/// left them.
/// Used only by the main-actor catalog write test.
private final class CatalogWriteRecorder: InMemoryUserDefaults, @unchecked Sendable {
    private(set) var writes: [String] = []
    private(set) var sharedAtFirstWrite: Data?
    private(set) var coreAtFirstWrite: Data?
    private var isRecording = false

    func startRecording() {
        isRecording = true
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        super.set(value, forKey: defaultName)
        guard isRecording else { return }
        writes.append(defaultName)
        if writes.count == 1 {
            sharedAtFirstWrite = data(forKey: "hosts")
            coreAtFirstWrite = data(forKey: "herdrCoreHosts")
        }
    }
}
