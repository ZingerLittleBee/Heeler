import Foundation
import Testing
import HeelerCore
import HeelerCoreTestSupport
import HeelerDomain
import HeelerExtensionCore

@Suite("Configuration Transfer (#665 PR 1)")
struct ConfigurationTransferTests {
    @Test func exportStripsCertificateProfileIDAndPerDeviceOverlayFields() throws {
        let hostID = UUID()
        let overlayTS = UUID()
        let overlayZT = UUID()
        let overlayET = UUID()
        let overlayCS = UUID()
        let overlayTC = UUID()
        let host = Host(
            id: hostID,
            name: "Dev Box",
            username: "alice",
            authMethod: .deviceKey,
            certificateProfileID: "corp-ca",
            serverKind: .herdrTUI,
            routes: [HostRoute(address: "100.64.0.1", port: 22, overlayNetworkID: overlayTS)])

        let snapshot = ConfigurationSnapshot(
            exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            hosts: ConfigurationHostsSnapshot(hosts: [host]),
            overlayNetworks: [
                ConfigurationOverlayNetwork(
                    id: overlayTS,
                    name: "Tailnet",
                    settings: .tailscale(controlURL: URL(string: "https://headscale.example.com"))),
                ConfigurationOverlayNetwork(
                    id: overlayZT,
                    name: "Zero",
                    settings: .zerotier(
                        networkID: "8056C2E21C000001",
                        moons: [.init(worldID: "0000000000000001", seed: "0123456789")],
                        planet: Data(repeating: 1, count: 200))),
                ConfigurationOverlayNetwork(
                    id: overlayET,
                    name: "Easy",
                    settings: .easytier(networkName: "mesh", peers: ["tcp://peer.example.com:11010"])),
                ConfigurationOverlayNetwork(
                    id: overlayCS,
                    name: "Console",
                    settings: .easytierConfigServer(
                        server: "wss://config.example.com:8443/secret-token-xyz",
                        requireEncryption: true)),
                ConfigurationOverlayNetwork(id: overlayTC, name: "Tunnel", settings: .tailcat),
            ],
            preferences: ConfigurationPreferencesSnapshot(
                voiceInput: .init(
                    service: "openai",
                    customBaseURL: "https://speech.example.com",
                    customModel: "whisper-1",
                    keywords: ["Heeler"],
                    prompt: "Terms",
                    onDeviceLanguage: "en-US")))

        let data = try snapshot.encodeJSON(prettyPrinted: true)
        let text = String(decoding: data, as: UTF8.self)

        #expect(!text.contains("certificateProfileID"))
        #expect(!text.contains("corp-ca"))
        #expect(!text.contains("secret-token-xyz"))

        let decoded = try ConfigurationSnapshot.decodeJSON(data)
        #expect(decoded.hosts.hosts.first?.certificateProfileID == nil)
        if case .easytierConfigServer(let server, let requireEncryption) = decoded.overlayNetworks[3].settings {
            #expect(server == "wss://config.example.com:8443")
            #expect(requireEncryption)
        } else {
            Issue.record("Expected easytierConfigServer settings")
        }
        if case .zerotier(let networkID, _, let planet) = decoded.overlayNetworks[1].settings {
            #expect(networkID == "8056c2e21c000001")
            #expect(planet?.count == 200)
        } else {
            Issue.record("Expected zerotier settings")
        }
    }

    @Test func mergeIsStrictlyAdditiveAndNeverDeletesLocalItems() throws {
        let localHost = Host(name: "Local", address: "10.0.0.1", username: "alice", authMethod: .deviceKey)
        let importedHost = Host(name: "Remote", address: "10.0.0.2", username: "bob", authMethod: .deviceKey)
        let localOverlay = ConfigurationOverlayNetwork(
            id: UUID(), name: "Local TS", settings: .tailscale(controlURL: nil))
        let importedOverlay = ConfigurationOverlayNetwork(
            id: UUID(), name: "Remote ZT", settings: .zerotier(networkID: "8056c2e21c000001"))
        let localSnippet = try Snippet.make(title: "Status", body: "git status")
        let importedSnippet = try Snippet.make(title: "Diff", body: "git diff")
        let localPreset = LaunchPreset(name: "Local", kind: .claude)
        let importedPreset = LaunchPreset(name: "Remote", kind: .codex)

        let input = ConfigurationMergeInput(
            localHosts: [localHost],
            localOverlays: [LocalOverlayState(network: localOverlay, hasKnownTailscaleLogin: true)],
            localSnippets: [localSnippet],
            localLaunchPresets: [localPreset])
        let snapshot = ConfigurationSnapshot(
            hosts: .init(hosts: [importedHost]),
            overlayNetworks: [importedOverlay],
            snippets: [importedSnippet],
            preferences: .init(launchPresets: [importedPreset]))

        let plan = ConfigurationMerger.plan(input: input, snapshot: snapshot)

        #expect(plan.addedHostCount == 1)
        #expect(plan.matchedHostCount == 0)
        #expect(plan.mergedHosts.map(\.id) == [localHost.id, importedHost.id])
        #expect(plan.addedOverlayCount == 1)
        #expect(plan.mergedOverlayNetworks.map(\.id) == [localOverlay.id, importedOverlay.id])
        #expect(plan.addedSnippetCount == 1)
        #expect(plan.mergedSnippets.map(\.id) == [localSnippet.id, importedSnippet.id])
        #expect(plan.addedLaunchPresetCount == 1)
        #expect(plan.mergedLaunchPresets.map(\.id) == [localPreset.id, importedPreset.id])
    }

    @Test func crossDeviceNaturalKeyMatchingRemapsOverlaysAndPreservesLocalHostID() throws {
        let localOverlayID = UUID()
        let remoteOverlayID = UUID()
        let localHostID = UUID()
        let remoteHostID = UUID()
        let localRouteID = UUID()

        let localHost = Host(
            id: localHostID,
            name: "",
            icon: .server,
            username: "alice",
            authConfig: .deviceKey(certificateProfileID: "local-cert"),
            serverConfig: .herdrTUI(sessionName: ""),
            routes: [HostRoute(id: localRouteID, address: "dev.ts.net", port: 22, overlayNetworkID: localOverlayID)])

        let importedHost = Host(
            id: remoteHostID,
            name: "Workstation",
            icon: .macStudio,
            username: " alice ",
            authConfig: .deviceKey(certificateProfileID: "foreign-cert"),
            serverConfig: .herdrTUI(sessionName: ""),
            routes: [
                HostRoute(address: "DEV.TS.NET", port: 22, overlayNetworkID: remoteOverlayID),
                HostRoute(address: "192.168.1.25", port: 2222),
            ])

        let localOverlay = ConfigurationOverlayNetwork(
            id: localOverlayID,
            name: "Home Tailnet",
            settings: .tailscale(controlURL: URL(string: "https://headscale.example.com:443/")))
        let importedOverlay = ConfigurationOverlayNetwork(
            id: remoteOverlayID,
            name: "Tailnet",
            settings: .tailscale(controlURL: URL(string: "https://headscale.example.com")))

        let layout = AgentRowLayout(rows: [[.init(.workspace)]])
        let snapshot = ConfigurationSnapshot(
            hosts: .init(hosts: [importedHost]),
            overlayNetworks: [importedOverlay],
            preferences: .init(
                agentRowLayouts: [remoteHostID: layout],
                gitHub: .init(isEnabled: true, selectedHostID: remoteHostID),
                agentUsage: .init(
                    isEnabled: true,
                    hostChoices: [remoteHostID: .init(readsUsage: false, claudeLimits: true)])))

        let input = ConfigurationMergeInput(
            localHosts: [localHost],
            localOverlays: [LocalOverlayState(network: localOverlay, hasKnownTailscaleLogin: true)])

        let plan = ConfigurationMerger.plan(input: input, snapshot: snapshot)

        #expect(plan.overlayIDMap[remoteOverlayID] == localOverlayID)
        #expect(plan.hostIDMap[remoteHostID] == localHostID)
        #expect(plan.addedOverlayCount == 0)
        #expect(plan.matchedOverlayCount == 1)
        #expect(plan.addedHostCount == 0)
        #expect(plan.matchedHostCount == 1)
        #expect(plan.mergedHosts.count == 1)

        let merged = try #require(plan.mergedHosts.first)
        #expect(merged.id == localHostID)
        #expect(merged.name == "Workstation")
        #expect(merged.icon == .macStudio)
        #expect(merged.certificateProfileID == "local-cert")
        #expect(merged.routes.count == 2)
        #expect(merged.routes[0].id == localRouteID)
        #expect(merged.routes[0].overlayNetworkID == localOverlayID)
        #expect(merged.routes[1].address == "192.168.1.25")
        #expect(merged.routes[1].port == 2222)

        #expect(plan.appliedPreferences.agentRowLayouts?[localHostID] == layout)
        #expect(plan.appliedPreferences.agentRowLayouts?[remoteHostID] == nil)
        #expect(plan.appliedPreferences.gitHub?.selectedHostID == localHostID)
        #expect(plan.appliedPreferences.agentUsage?.hostChoices[localHostID]?.readsUsage == false)
    }

    @Test func distinctServerKindsEndpointsSessionsAndJumpHostsDoNotCollapse() throws {
        let endpointA = try #require(
            HerdrEndpoint(socketPath: "/a/herdr/herdr.sock", executablePath: "/a/herdr"))
        let endpointB = try #require(
            HerdrEndpoint(socketPath: "/b/herdr/herdr.sock", executablePath: "/b/herdr"))

        let local = Host(
            name: "Box",
            username: "alice",
            authConfig: .deviceKey(),
            serverConfig: .herdrTUI(sessionName: "", endpoint: endpointA),
            routes: [HostRoute(address: "10.0.0.5", port: 22, jumpAddress: "bastion-a")])

        let differentKind = Host(
            name: "Box tmux",
            address: "10.0.0.5",
            username: "alice",
            serverKind: .tmux,
            jumpAddress: "bastion-a")
        let differentEndpoint = Host(
            name: "Box B",
            address: "10.0.0.5",
            username: "alice",
            serverKind: .herdrTUI,
            jumpAddress: "bastion-a",
            herdrEndpoint: endpointB)
        let differentJump = Host(
            name: "Box bastion B",
            address: "10.0.0.5",
            username: "alice",
            serverKind: .herdrTUI,
            jumpAddress: "bastion-b",
            herdrEndpoint: endpointA)
        let differentSession = Host(
            name: "Box work",
            address: "10.0.0.5",
            username: "alice",
            serverKind: .herdrTUI,
            sessionName: "work",
            jumpAddress: "bastion-a")

        let plan = ConfigurationMerger.plan(
            input: .init(localHosts: [local]),
            snapshot: .init(hosts: .init(hosts: [differentKind, differentEndpoint, differentJump, differentSession])))

        #expect(plan.matchedHostCount == 0)
        #expect(plan.addedHostCount == 4)
        #expect(plan.mergedHosts.count == 5)
    }

    @Test func unknownFutureBuildHostEntriesRoundTripAndDeduplicate() throws {
        let existingID = UUID()
        let secondID = UUID()
        let futureID = UUID()
        let existingUnknown: JSONValue = .object([
            "id": .string(existingID.uuidString),
            "authMethod": .string("quantumKey"),
        ])
        let importedDuplicate: JSONValue = .object([
            "id": .string(existingID.uuidString.lowercased()),
            "authMethod": .string("quantumKey"),
        ])
        let secondUnknown: JSONValue = .object([
            "id": .string(secondID.uuidString),
            "authMethod": .string("futureKey"),
        ])
        let futureInsideHosts: JSONValue = .object([
            "id": .string(futureID.uuidString),
            "authMethod": .string("passkey"),
        ])

        let jsonObject: JSONValue = .object([
            "schemaVersion": .number(1),
            "hosts": .object([
                "hosts": .array([futureInsideHosts]),
                "unknownEntries": .array([importedDuplicate, secondUnknown]),
            ]),
        ])
        let rawData = try JSONEncoder().encode(jsonObject)
        let snapshot = try ConfigurationSnapshot.decodeJSON(rawData)
        #expect(snapshot.hosts.hosts.isEmpty)
        #expect(snapshot.hosts.unknownEntries.count == 3)

        let plan = ConfigurationMerger.plan(
            input: .init(localUnknownHostEntries: [existingUnknown]),
            snapshot: snapshot)
        #expect(plan.addedUnknownHostCount == 2)
        let addedIDs = Set(plan.addedUnknownHostEntries.compactMap(ConfigurationHostsSnapshot.unknownEntryID(of:)))
        #expect(addedIDs == [secondID.uuidString.lowercased(), futureID.uuidString.lowercased()])
    }

    @Test func followUpsReportMissingPasswordsKeysOverlaySignInAndVoiceInput() {
        let matchedPasswordWithSecret = Host(
            name: "MatchedPW", address: "10.0.0.1", username: "a", authMethod: .password)
        let matchedPasswordMissing = Host(
            name: "MissingPW", address: "10.0.0.2", username: "a", authMethod: .password)
        let matchedDeviceKey = Host(
            name: "MatchedDK", address: "10.0.0.3", username: "a", authMethod: .deviceKey)
        let newPassword = Host(name: "NewPW", address: "10.0.0.4", username: "a", authMethod: .password)
        let newDeviceKey = Host(name: "NewDK", address: "10.0.0.5", username: "a", authMethod: .deviceKey)
        let newRSA = Host(name: "NewRSA", address: "10.0.0.6", username: "a", authMethod: .rsaKey)

        let tsMissing = ConfigurationOverlayNetwork(
            id: UUID(), name: "TS Need Login", settings: .tailscale(controlURL: nil))
        let tsReady = ConfigurationOverlayNetwork(
            id: UUID(), name: "TS Ready", settings: .tailscale(controlURL: URL(string: "https://hs.example.com")))
        let etManual = ConfigurationOverlayNetwork(
            id: UUID(), name: "ET Manual", settings: .easytier(networkName: "net", peers: ["tcp://p:11010"]))
        let etConfig = ConfigurationOverlayNetwork(
            id: UUID(), name: "ET Config", settings: .easytierConfigServer(server: "wss://c.example.com"))
        let tc = ConfigurationOverlayNetwork(id: UUID(), name: "TC", settings: .tailcat)
        let zt = ConfigurationOverlayNetwork(
            id: UUID(), name: "ZT", settings: .zerotier(networkID: "8056c2e21c000001"))

        let input = ConfigurationMergeInput(
            localHosts: [matchedPasswordWithSecret, matchedPasswordMissing, matchedDeviceKey],
            localOverlays: [LocalOverlayState(network: tsReady, hasKnownTailscaleLogin: true)],
            credentials: .init(
                passwordHostIDs: [matchedPasswordWithSecret.id],
                hasRSAKey: false,
                overlayIDsWithSecret: [],
                tailscaleIDsWithLogin: [tsReady.id],
                voiceInputReady: false))

        let snapshot = ConfigurationSnapshot(
            hosts: .init(hosts: [
                matchedPasswordWithSecret, matchedPasswordMissing, matchedDeviceKey,
                newPassword, newDeviceKey, newRSA,
            ]),
            overlayNetworks: [tsMissing, tsReady, etManual, etConfig, tc, zt],
            preferences: .init(voiceInput: .init(service: "openai")))

        let plan = ConfigurationMerger.plan(input: input, snapshot: snapshot)

        #expect(plan.followUpItems.contains(.hostPassword(hostID: matchedPasswordMissing.id, hostName: "MissingPW")))
        #expect(plan.followUpItems.contains(.hostPassword(hostID: newPassword.id, hostName: "NewPW")))
        #expect(!plan.followUpItems.contains(.hostPassword(hostID: matchedPasswordWithSecret.id, hostName: "MatchedPW")))
        #expect(plan.followUpItems.contains(.hostDeviceKey(hostID: newDeviceKey.id, hostName: "NewDK")))
        #expect(!plan.followUpItems.contains(.hostDeviceKey(hostID: matchedDeviceKey.id, hostName: "MatchedDK")))
        #expect(plan.followUpItems.contains(.hostRSAKey(hostID: newRSA.id, hostName: "NewRSA", needsLocalKey: true)))
        #expect(plan.followUpItems.contains(.overlaySetup(networkID: tsMissing.id, networkName: "TS Need Login", kind: .tailscaleSignIn)))
        #expect(!plan.followUpItems.contains(.overlaySetup(networkID: tsReady.id, networkName: "TS Ready", kind: .tailscaleSignIn)))
        #expect(plan.followUpItems.contains(.overlaySetup(networkID: etManual.id, networkName: "ET Manual", kind: .easyTierNetworkSecret)))
        #expect(plan.followUpItems.contains(.overlaySetup(networkID: etConfig.id, networkName: "ET Config", kind: .easyTierConfigServerToken)))
        #expect(plan.followUpItems.contains(.overlaySetup(networkID: tc.id, networkName: "TC", kind: .tailcatAddress)))
        #expect(plan.followUpItems.contains(.voiceInputSetup(serviceName: "OpenAI")))
        #expect(!plan.followUpItems.contains { item in
            if case .overlaySetup(let id, _, _) = item { return id == zt.id }
            return false
        })
    }

    @Test func snippetsAndLaunchPresetsDeduplicateByNaturalKey() throws {
        let s1 = try Snippet.make(title: "Status", body: "git status")
        let s2SameContent = try Snippet.make(title: "Status", body: "git status")
        let s3New = try Snippet.make(title: "Log", body: "git log -n 5")

        let p1 = LaunchPreset(name: "Work", kind: .claude)
        let p2SameName = LaunchPreset(name: "  work  ", kind: .codex)
        let p3New = LaunchPreset(name: "Review", kind: .codex)

        let plan = ConfigurationMerger.plan(
            input: .init(localSnippets: [s1], localLaunchPresets: [p1]),
            snapshot: .init(snippets: [s2SameContent, s3New], preferences: .init(launchPresets: [p2SameName, p3New])))

        #expect(plan.matchedSnippetCount == 1)
        #expect(plan.addedSnippetCount == 1)
        #expect(plan.mergedSnippets.map(\.id) == [s1.id, s3New.id])
        #expect(plan.matchedLaunchPresetCount == 1)
        #expect(plan.addedLaunchPresetCount == 1)
        #expect(plan.mergedLaunchPresets.map(\.id) == [p1.id, p3New.id])
    }

    @Test @MainActor func hostStoreApplyMergedCatalogPreservesCertProfileUnknownsAndPassword() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = VolatileSecretStore()
        let localUnknownID = UUID()
        let newUnknownID = UUID()

        let existingHost = Host(
            name: "Local",
            address: "10.0.0.1",
            username: "alice",
            authMethod: .deviceKey,
            certificateProfileID: "local-ca",
            serverKind: .herdrTUI)
        let unconfirmedHost = Host(
            name: "Pending",
            address: "10.0.0.2",
            username: "alice",
            authMethod: .password,
            serverKind: .unconfirmed)

        let initialStore = HostStore(defaults: defaults, secrets: secrets)
        try initialStore.add(existingHost)
        try initialStore.add(unconfirmedHost, password: "secret-password")

        // Seed a future-build unknown entry into the shared catalog on disk.
        let rawShared = try #require(defaults.data(forKey: "hosts"))
        var catalogJSON = try #require(JSONSerialization.jsonObject(with: rawShared) as? [String: Any])
        var hostObjects = try #require(catalogJSON["hosts"] as? [[String: Any]])
        hostObjects.append(["id": localUnknownID.uuidString, "authMethod": "futureAuth"])
        catalogJSON["hosts"] = hostObjects
        defaults.set(try JSONSerialization.data(withJSONObject: catalogJSON), forKey: "hosts")

        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        #expect(reloaded.unknownEntriesForExport().count == 1)

        var strippedExisting = existingHost
        strippedExisting.certificateProfileID = nil
        strippedExisting.routes.append(HostRoute(address: "10.0.0.99", port: 22))

        var upgraded = unconfirmedHost
        upgraded.serverKind = .herdrCore
        upgraded.sessionName = "default"

        let newHost = Host(
            name: "Imported",
            address: "10.0.0.3",
            username: "bob",
            authMethod: .deviceKey,
            certificateProfileID: "foreign-ca",
            serverKind: .tmux)

        let newUnknown: JSONValue = .object([
            "id": .string(newUnknownID.uuidString),
            "authMethod": .string("anotherFutureAuth"),
        ])

        try reloaded.applyMergedCatalog(
            hosts: [strippedExisting, upgraded, newHost],
            addedUnknownEntries: [newUnknown],
            upgradedUnconfirmedIDs: [unconfirmedHost.id])

        let savedExisting = try #require(reloaded.hosts.first { $0.id == existingHost.id })
        #expect(savedExisting.certificateProfileID == "local-ca")
        #expect(savedExisting.routes.count == 2)

        let savedUpgraded = try #require(reloaded.hosts.first { $0.id == unconfirmedHost.id })
        #expect(savedUpgraded.serverKind == .herdrCore)
        #expect(reloaded.hasPassword(for: unconfirmedHost.id))

        let savedNew = try #require(reloaded.hosts.first { $0.id == newHost.id })
        #expect(savedNew.certificateProfileID == nil)

        let afterReload = HostStore(defaults: defaults, secrets: secrets)
        #expect(afterReload.hosts.count == 3)
        #expect(afterReload.unknownEntriesForExport().count == 2)
        #expect(afterReload.hosts.first { $0.id == unconfirmedHost.id }?.serverKind == .herdrCore)
    }

    @Test @MainActor func hostStoreRefusesMergeWhenCatalogUnreadable() throws {
        let defaults = InMemoryUserDefaults()
        defaults.set(Data("not-json".utf8), forKey: "hosts")
        let store = HostStore(defaults: defaults, secrets: VolatileSecretStore())
        #expect(store.isCatalogUnavailable)

        let incoming = Host(name: "New", address: "10.0.0.1", username: "alice")
        #expect(throws: HostStoreError.catalogUnreadable) {
            try store.applyMergedCatalog(hosts: [incoming])
        }
    }

    @Test @MainActor func voiceInputImportPreservesKeysConsentsAndMicrophonePreference() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = VolatileSecretStore()
        let settings = VoiceInputSettings(defaults: defaults, secrets: secrets)
        settings.setAlwaysUsesBuiltInMicrophone(true)
        let endpoint = try #require(VoiceInputEndpoint.preset(.openAI))
        try settings.save(
            service: .preset(.openAI),
            custom: .init(),
            apiKey: "sk-local-only",
            consented: true)

        settings.applyImportedNonSecretSettings(
            service: .custom,
            custom: .init(baseURL: "https://asr.example.com/v1", model: "whisper-large"),
            requestOptions: nil,
            keywords: ["Heeler", "tmux"],
            prompt: "Use technical spelling",
            onDeviceLanguage: "ja-JP")

        #expect(settings.service == .custom)
        #expect(settings.custom.baseURL == "https://asr.example.com/v1")
        #expect(settings.custom.model == "whisper-large")
        #expect(settings.keywords == ["Heeler", "tmux"])
        #expect(settings.prompt == "Use technical spelling")
        #expect(settings.onDeviceLanguage == "ja-JP")
        #expect(settings.alwaysUsesBuiltInMicrophone)
        #expect(settings.apiKey(for: endpoint) == "sk-local-only")
        #expect(settings.hasConsent(for: endpoint))
        #expect(!settings.isReady)
    }

    @Test func rejectsUnsupportedSchemaVersionAndOversizedFile() {
        let futureData = Data(#"{"schemaVersion":99}"#.utf8)
        #expect(throws: ConfigurationTransferError.unsupportedSchemaVersion(99)) {
            try ConfigurationSnapshot.decodeJSON(futureData)
        }
        let oversized = Data(repeating: 0x20, count: ConfigurationSnapshot.maximumFileBytes + 1)
        #expect(throws: ConfigurationTransferError.fileTooLarge(limitBytes: ConfigurationSnapshot.maximumFileBytes)) {
            try ConfigurationSnapshot.decodeJSON(oversized)
        }
    }

    @Test func zeroTierPlanetBoundedTo16KB() {
        let network = ConfigurationOverlayNetwork(
            id: UUID(),
            name: "Big Planet",
            settings: .zerotier(
                networkID: "8056c2e21c000001",
                planet: Data(repeating: 1, count: ConfigurationOverlayNetwork.maxZeroTierPlanetBytes + 1)))
        if case .zerotier(_, _, let planet) = network.settings {
            #expect(planet == nil)
        } else {
            Issue.record("Expected zerotier settings")
        }
    }

    @Test @MainActor func unknownEntryMissingAuthMethodRejectedAtDecodeAndStoreBoundary() throws {
        let missingAuthJSON = Data(
            #"{"schemaVersion":1,"hosts":{"unknownEntries":[{"id":"11111111-1111-1111-1111-111111111111"}]}}"#.utf8)
        #expect(throws: ConfigurationTransferError.malformedData) {
            try ConfigurationSnapshot.decodeJSON(missingAuthJSON)
        }
        let emptyAuthJSON = Data(
            #"{"schemaVersion":1,"hosts":{"unknownEntries":[{"id":"11111111-1111-1111-1111-111111111111","authMethod":""}]}}"#.utf8)
        #expect(throws: ConfigurationTransferError.malformedData) {
            try ConfigurationSnapshot.decodeJSON(emptyAuthJSON)
        }

        let defaults = InMemoryUserDefaults()
        let secrets = VolatileSecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        let host = Host(name: "Safe", address: "10.0.0.1", username: "alice")
        try store.add(host)

        let badUnknown: JSONValue = .object(["id": .string(UUID().uuidString)])
        #expect(throws: HostStoreError.catalogUnreadable) {
            try store.applyMergedCatalog(hosts: [host], addedUnknownEntries: [badUnknown])
        }
        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        #expect(!reloaded.isCatalogUnavailable)
        #expect(reloaded.hosts.count == 1)
    }

    @Test func multipleConfirmedImportedHostsDoNotCollapseIntoOneUnconfirmedLocalHost() {
        let localUnconfirmed = Host(
            name: "Dev Box",
            address: "10.0.0.5",
            username: "alice",
            authMethod: .deviceKey,
            serverKind: .unconfirmed)
        let importedCore = Host(
            name: "Dev Box Core",
            address: "10.0.0.5",
            username: "alice",
            authMethod: .deviceKey,
            serverKind: .herdrCore,
            sessionName: "default")
        let importedTmux = Host(
            name: "Dev Box Tmux",
            address: "10.0.0.5",
            username: "alice",
            authMethod: .deviceKey,
            serverKind: .tmux,
            sessionName: "default")

        let plan = ConfigurationMerger.plan(
            input: .init(localHosts: [localUnconfirmed]),
            snapshot: .init(hosts: .init(hosts: [importedCore, importedTmux])))

        #expect(plan.matchedHostCount == 1)
        #expect(plan.addedHostCount == 1)
        #expect(plan.mergedHosts.count == 2)
        #expect(plan.upgradedUnconfirmedHostIDs == [localUnconfirmed.id])
        let kinds = Set(plan.mergedHosts.map(\.serverKind))
        #expect(kinds == [.herdrCore, .tmux])
        #expect(plan.mergedHosts.first { $0.id == localUnconfirmed.id }?.serverKind == .herdrCore)
        #expect(plan.hostIDMap[importedCore.id] == localUnconfirmed.id)
        #expect(plan.hostIDMap[importedTmux.id] == importedTmux.id)
    }

    @Test @MainActor func unknownEntriesRejectReadableHostShapesStripCertificateProfileAndReserveIDs() throws {
        let incompleteKnownJSON = Data(
            #"{"schemaVersion":1,"hosts":{"unknownEntries":[{"id":"11111111-1111-1111-1111-111111111111","authMethod":"deviceKey"}]}}"#.utf8)
        #expect(throws: ConfigurationTransferError.malformedData) {
            try ConfigurationSnapshot.decodeJSON(incompleteKnownJSON)
        }

        let validHost = Host(
            name: "Tmux Box",
            address: "10.0.0.9",
            username: "alice",
            authMethod: .deviceKey,
            certificateProfileID: "local-cert",
            serverKind: .tmux)
        let rawValidHost = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(validHost))
        let disguisedSnapshotJSON = try JSONEncoder().encode(
            JSONValue.object([
                "schemaVersion": .number(1),
                "hosts": .object(["unknownEntries": .array([rawValidHost])]),
            ]))
        #expect(throws: ConfigurationTransferError.malformedData) {
            try ConfigurationSnapshot.decodeJSON(disguisedSnapshotJSON)
        }

        let localUnknownID = UUID()
        let futureWithCertID = UUID()
        let defaults = InMemoryUserDefaults()
        let secrets = VolatileSecretStore()
        let store = HostStore(defaults: defaults, secrets: secrets)
        try store.add(Host(name: "Base", address: "10.0.0.1", username: "alice"))
        let rawShared = try #require(defaults.data(forKey: "hosts"))
        var catalogJSON = try #require(JSONSerialization.jsonObject(with: rawShared) as? [String: Any])
        var hostObjects = try #require(catalogJSON["hosts"] as? [[String: Any]])
        hostObjects.append([
            "id": localUnknownID.uuidString,
            "authMethod": "deviceKey",
            "serverKind": "futureKind",
            "certificateProfileID": "keep-local-cert",
        ])
        catalogJSON["hosts"] = hostObjects
        defaults.set(try JSONSerialization.data(withJSONObject: catalogJSON), forKey: "hosts")

        let reloaded = HostStore(defaults: defaults, secrets: secrets)
        let exportedUnknowns = reloaded.unknownEntriesForExport()
        #expect(exportedUnknowns.count == 1)
        #expect(exportedUnknowns[0]["certificateProfileID"] == nil)

        #expect(throws: HostStoreError.catalogUnreadable) {
            try reloaded.applyMergedCatalog(hosts: reloaded.hosts, addedUnknownEntries: [rawValidHost])
        }

        let futureWithCert: JSONValue = .object([
            "id": .string(futureWithCertID.uuidString),
            "authMethod": .string("deviceKey"),
            "serverKind": .string("futureKind"),
            "certificateProfileID": .string("foreign-cert"),
        ])
        let futureSnapshotData = try JSONEncoder().encode(
            JSONValue.object([
                "schemaVersion": .number(1),
                "hosts": .object(["unknownEntries": .array([futureWithCert])]),
            ]))
        let decodedFuture = try ConfigurationSnapshot.decodeJSON(futureSnapshotData)
        #expect(decodedFuture.hosts.unknownEntries.count == 1)
        #expect(decodedFuture.hosts.unknownEntries[0]["certificateProfileID"] == nil)

        let collidingKnown = Host(id: localUnknownID, name: "Colliding", address: "10.0.0.8", username: "bob")
        let plan = ConfigurationMerger.plan(
            input: .init(localHosts: reloaded.hosts, localUnknownHostEntries: exportedUnknowns),
            snapshot: .init(hosts: .init(hosts: [collidingKnown], unknownEntries: [futureWithCert])))
        #expect(plan.mergedHosts.first { $0.name == "Colliding" }?.id != localUnknownID)
        #expect(plan.addedUnknownHostEntries.first?["certificateProfileID"] == nil)

        try reloaded.applyMergedCatalog(
            hosts: plan.mergedHosts,
            addedUnknownEntries: [futureWithCert])
        let persistedShared = try #require(defaults.data(forKey: "hosts"))
        let persistedJSON = try #require(JSONSerialization.jsonObject(with: persistedShared) as? [String: Any])
        let persistedHosts = try #require(persistedJSON["hosts"] as? [[String: Any]])
        let localRecord = try #require(persistedHosts.first { ($0["id"] as? String) == localUnknownID.uuidString })
        let importedRecord = try #require(persistedHosts.first { ($0["id"] as? String) == futureWithCertID.uuidString })
        #expect(localRecord["certificateProfileID"] as? String == "keep-local-cert")
        #expect(importedRecord["certificateProfileID"] == nil)
    }

    @Test @MainActor func voiceInputImportValidatesRequestOptionsAndPersistedOnDeviceLanguage() throws {
        let defaults = InMemoryUserDefaults()
        let secrets = VolatileSecretStore()
        let settings = VoiceInputSettings(defaults: defaults, secrets: secrets, preferredLanguages: ["ja-JP"])
        #expect(settings.onDeviceLanguage == "ja-JP")
        #expect(settings.persistedOnDeviceLanguage == nil)

        let openAI = try #require(VoiceInputEndpoint.preset(.openAI))
        let custom = VoiceInputEndpoint.custom(
            baseURL: try #require(URL(string: "https://asr.example.com/v1")),
            model: "whisper-1")
        try settings.save(service: .preset(.openAI), custom: .init(), apiKey: "sk-local", consented: true)

        let injectedField = VoiceInputCustomField(name: "x\"\r\nContent-Disposition: form-data; name=\"file", values: ["1"])
        let badPresetOptions = VoiceInputRequestOptions(fields: [VoiceInputCustomField(name: "extra", values: ["1"])])
        let reservedCustomOptions = VoiceInputRequestOptions(fields: [VoiceInputCustomField(name: "model", values: ["evil"])])
        let validCustomOptions = VoiceInputRequestOptions(fields: [VoiceInputCustomField(name: "temperature", values: ["0"])])

        settings.applyImportedNonSecretSettings(
            service: nil,
            custom: nil,
            requestOptions: [
                openAI.consentID: badPresetOptions,
                custom.consentID: .init(fields: [injectedField]),
                "custom|https://asr.example.com/v1/|whisper-1": validCustomOptions,
                "custom|https://evil.example.com/v1|whisper-2": reservedCustomOptions,
            ],
            keywords: nil,
            prompt: nil,
            onDeviceLanguage: nil)
        #expect(settings.options(for: openAI).fields.isEmpty)
        #expect(settings.options(for: custom).fields.isEmpty)
        #expect(settings.requestOptions == [openAI.consentID: VoiceInputRequestOptions()])

        settings.applyImportedNonSecretSettings(
            service: nil,
            custom: nil,
            requestOptions: [custom.consentID: validCustomOptions],
            keywords: nil,
            prompt: nil,
            onDeviceLanguage: nil)
        #expect(settings.options(for: custom).fields == validCustomOptions.fields)

        let craftedSnapshot = try JSONEncoder().encode(
            JSONValue.object([
                "schemaVersion": .number(1),
                "preferences": .object([
                    "voiceInput": .object([
                        "requestOptions": .object([
                            openAI.consentID: .object([
                                "languages": .array([]),
                                "fields": .array([
                                    .object(["id": .string(UUID().uuidString), "name": .string("extra"), "values": .array([.string("1")])])
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
            ]))
        let decoded = try ConfigurationSnapshot.decodeJSON(craftedSnapshot)
        #expect(decoded.preferences.voiceInput?.requestOptions == nil)
        let plan = ConfigurationMerger.plan(input: .init(), snapshot: decoded)
        #expect(!plan.settingsSections.contains("Voice Input"))

        settings.saveOnDevice(language: "fr-FR")
        #expect(settings.persistedOnDeviceLanguage == "fr-FR")
    }

    @Test func invalidOverlaysAndControlURLsAreRejectedAtDecode() throws {
        let badZeroTierID = UUID()
        let badEasyTierID = UUID()
        let httpTailscaleID = UUID()
        let credentialedTailscaleID = UUID()
        let goodTailscaleID = UUID()
        let officialTailscaleID = UUID()
        let hostID = UUID()

        let json = try JSONEncoder().encode(
            JSONValue.object([
                "schemaVersion": .number(1),
                "hosts": .object([
                    "hosts": .array([
                        .object([
                            "id": .string(hostID.uuidString),
                            "name": .string("Box"),
                            "username": .string("alice"),
                            "authMethod": .string("deviceKey"),
                            "serverKind": .string("herdrTUI"),
                            "routes": .array([
                                .object([
                                    "id": .string(UUID().uuidString),
                                    "address": .string("10.0.0.1"),
                                    "port": .number(22),
                                    "overlayNetworkID": .string(badZeroTierID.uuidString),
                                ]),
                            ]),
                        ]),
                    ]),
                ]),
                "overlayNetworks": .array([
                    .object([
                        "id": .string(badZeroTierID.uuidString),
                        "name": .string("Bad ZT"),
                        "kind": .string("zerotier"),
                        "networkID": .string("not-hex"),
                    ]),
                    .object([
                        "id": .string(badEasyTierID.uuidString),
                        "name": .string("Bad ET"),
                        "kind": .string("easytier"),
                        "networkName": .string("mesh"),
                        "peers": .array([.string("http://invalid:99999")]),
                    ]),
                    .object([
                        "id": .string(httpTailscaleID.uuidString),
                        "name": .string("HTTP TS"),
                        "kind": .string("tailscale"),
                        "controlURL": .string("http://headscale.example.com"),
                    ]),
                    .object([
                        "id": .string(credentialedTailscaleID.uuidString),
                        "name": .string("Cred TS"),
                        "kind": .string("tailscale"),
                        "controlURL": .string("https://alice:secret@headscale.example.com"),
                    ]),
                    .object([
                        "id": .string(goodTailscaleID.uuidString),
                        "name": .string("TS"),
                        "kind": .string("tailscale"),
                        "controlURL": .string("https://headscale.example.com"),
                    ]),
                    .object([
                        "id": .string(officialTailscaleID.uuidString),
                        "name": .string("Official TS"),
                        "kind": .string("tailscale"),
                        "controlURL": .null,
                    ]),
                ]),
            ]))
        let decoded = try ConfigurationSnapshot.decodeJSON(json)
        #expect(decoded.overlayNetworks.map(\.id) == [goodTailscaleID, officialTailscaleID])
        if case .tailscale(let controlURL) = decoded.overlayNetworks[0].settings {
            #expect(controlURL?.absoluteString == "https://headscale.example.com")
        } else {
            Issue.record("Expected tailscale settings")
        }
        if case .tailscale(let controlURL) = decoded.overlayNetworks[1].settings {
            #expect(controlURL == nil)
        } else {
            Issue.record("Expected official tailscale settings")
        }
        let invalidDirect = try JSONEncoder().encode(
            JSONValue.object([
                "id": .string(httpTailscaleID.uuidString),
                "name": .string("HTTP TS"),
                "kind": .string("tailscale"),
                "controlURL": .string("http://headscale.example.com"),
            ]))
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ConfigurationOverlayNetwork.self, from: invalidDirect)
        }
        let plan = ConfigurationMerger.plan(input: .init(), snapshot: decoded)
        #expect(plan.overlayIDMap[badZeroTierID] == nil)
        #expect(plan.overlayIDMap[httpTailscaleID] == nil)
        #expect(plan.overlayIDMap[credentialedTailscaleID] == nil)
        #expect(!plan.followUpItems.contains { item in
            if case .overlaySetup(let id, _, _) = item { return id == badZeroTierID || id == badEasyTierID }
            return false
        })
    }

    @Test func easyTierConfigServerOriginMatchesURLRulesAndNaturalKey() throws {
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("udp://config.example.com:22020/tok")
            == "udp://config.example.com:22020")
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("tcp://config.example.com:22021/tok")
            == "tcp://config.example.com:22021")
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("udp://[::1]:22020/tok")
            == "udp://[::1]:22020")
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("ws://config.example.com:80/tok")
            == "ws://config.example.com")
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("wss://config.example.com:443/tok")
            == "wss://config.example.com")
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("wss://config.example.com:8443/tok")
            == "wss://config.example.com:8443")
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("udp://config.example.com/tok") == nil)
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("tcp://config.example.com:70000/tok") == nil)
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("http://config.example.com/tok") == nil)
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("https://config.example.com/tok") == nil)
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("wss://user:pass@config.example.com/tok") == nil)
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("wss://config.example.com/tok?a=1") == nil)
        #expect(ConfigurationOverlayNetwork.normalizedServerOrigin("wss://config.example.com/tok#frag") == nil)

        let local = ConfigurationOverlayNetwork(
            id: UUID(), name: "Local CS", settings: .easytierConfigServer(server: "wss://config.example.com:443"))
        let imported = ConfigurationOverlayNetwork(
            id: UUID(), name: "Remote CS", settings: .easytierConfigServer(server: "wss://config.example.com"))
        let plan = ConfigurationMerger.plan(
            input: .init(localOverlays: [.init(network: local, hasSecret: true)]),
            snapshot: .init(overlayNetworks: [imported]))
        #expect(plan.overlayIDMap[imported.id] == local.id)
        #expect(plan.matchedOverlayCount == 1)
        #expect(plan.addedOverlayCount == 0)
    }

    @Test func notificationRelayURLRejectsEmbeddedCredentials() throws {
        let constructed = ConfigurationPreferencesSnapshot(
            notificationRelayURL: "https://alice:secret@relay.example.com")
        #expect(constructed.notificationRelayURL == nil)

        let crafted = try JSONEncoder().encode(
            JSONValue.object([
                "schemaVersion": .number(1),
                "preferences": .object([
                    "notificationRelayURL": .string("https://alice@relay.example.com"),
                ]),
            ]))
        let decoded = try ConfigurationSnapshot.decodeJSON(crafted)
        #expect(decoded.preferences.notificationRelayURL == nil)
        let plan = ConfigurationMerger.plan(input: .init(), snapshot: decoded)
        #expect(!plan.settingsSections.contains(ConfigurationMerger.pushRelaySectionTitle))

        let valid = ConfigurationPreferencesSnapshot(notificationRelayURL: "https://relay.example.com/api")
        #expect(valid.notificationRelayURL == "https://relay.example.com/api")
    }

    @Test @MainActor func voiceInputImportSkipsModelWhenCustomBaseURLIsInvalid() {
        let defaults = InMemoryUserDefaults()
        let secrets = VolatileSecretStore()
        let settings = VoiceInputSettings(defaults: defaults, secrets: secrets)
        settings.applyImportedNonSecretSettings(
            service: .custom,
            custom: .init(baseURL: "https://good.example.com/v1", model: "good-model"),
            requestOptions: nil,
            keywords: nil,
            prompt: nil,
            onDeviceLanguage: nil)
        #expect(settings.custom.baseURL == "https://good.example.com/v1")
        #expect(settings.custom.model == "good-model")

        settings.applyImportedNonSecretSettings(
            service: nil,
            custom: .init(baseURL: "http://bad.example.com/v1", model: "wrong-model"),
            requestOptions: nil,
            keywords: nil,
            prompt: nil,
            onDeviceLanguage: nil)
        #expect(settings.custom.baseURL == "https://good.example.com/v1")
        #expect(settings.custom.model == "good-model")

        settings.applyImportedNonSecretSettings(
            service: nil,
            custom: .init(baseURL: "", model: "updated-model"),
            requestOptions: nil,
            keywords: nil,
            prompt: nil,
            onDeviceLanguage: nil)
        #expect(settings.custom.baseURL == "https://good.example.com/v1")
        #expect(settings.custom.model == "updated-model")
    }

    @Test func invalidAgentRowLayoutDroppedFromMergePlan() {
        let hostID = UUID()
        let badLayout = AgentRowLayout(rows: [[.init(.workspace)]], rowGap: 70_000)
        let plan = ConfigurationMerger.plan(
            input: .init(),
            snapshot: .init(preferences: .init(agentRowLayouts: [hostID: badLayout])))
        #expect(plan.appliedPreferences.agentRowLayouts == nil)
        #expect(!plan.settingsSections.contains(ConfigurationMerger.agentListFieldsSectionTitle))
    }
}
