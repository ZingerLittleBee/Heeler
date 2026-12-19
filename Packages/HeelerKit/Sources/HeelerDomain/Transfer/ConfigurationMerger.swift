import Foundation
import HeelerCore
import HeelerExtensionCore

/// Local device state consulted when planning a merge and computing which
/// imported items still need secrets, key authorization, or sign-in.
package struct LocalOverlayState: Equatable, Sendable {
    package var network: ConfigurationOverlayNetwork
    package var hasSecret: Bool
    package var hasKnownTailscaleLogin: Bool

    package init(
        network: ConfigurationOverlayNetwork,
        hasSecret: Bool = false,
        hasKnownTailscaleLogin: Bool = false
    ) {
        self.network = network
        self.hasSecret = hasSecret
        self.hasKnownTailscaleLogin = hasKnownTailscaleLogin
    }
}

package struct LocalCredentialState: Equatable, Sendable {
    package var passwordHostIDs: Set<Host.ID>
    package var hasRSAKey: Bool
    package var overlayIDsWithSecret: Set<UUID>
    package var tailscaleIDsWithLogin: Set<UUID>
    package var voiceInputReady: Bool

    package init(
        passwordHostIDs: Set<Host.ID> = [],
        hasRSAKey: Bool = false,
        overlayIDsWithSecret: Set<UUID> = [],
        tailscaleIDsWithLogin: Set<UUID> = [],
        voiceInputReady: Bool = false
    ) {
        self.passwordHostIDs = passwordHostIDs
        self.hasRSAKey = hasRSAKey
        self.overlayIDsWithSecret = overlayIDsWithSecret
        self.tailscaleIDsWithLogin = tailscaleIDsWithLogin
        self.voiceInputReady = voiceInputReady
    }
}

package struct ConfigurationMergeInput: Sendable {
    package var localHosts: [Host]
    package var localUnknownHostEntries: [JSONValue]
    package var localSortOrder: HostSortOrder
    package var localManualOrder: [Host.ID]
    package var localOverlays: [LocalOverlayState]
    package var localSnippets: [Snippet]
    package var localLaunchPresets: [LaunchPreset]
    package var credentials: LocalCredentialState

    package init(
        localHosts: [Host] = [],
        localUnknownHostEntries: [JSONValue] = [],
        localSortOrder: HostSortOrder = .manual,
        localManualOrder: [Host.ID] = [],
        localOverlays: [LocalOverlayState] = [],
        localSnippets: [Snippet] = [],
        localLaunchPresets: [LaunchPreset] = [],
        credentials: LocalCredentialState = LocalCredentialState()
    ) {
        self.localHosts = localHosts
        self.localUnknownHostEntries = localUnknownHostEntries
        self.localSortOrder = localSortOrder
        self.localManualOrder = localManualOrder
        self.localOverlays = localOverlays
        self.localSnippets = localSnippets
        self.localLaunchPresets = localLaunchPresets
        self.credentials = credentials
    }
}

/// Concrete item that still requires device-local setup on the receiving
/// device before it can connect or work.
package enum ImportFollowUpItem: Identifiable, Equatable, Sendable {
    package enum OverlaySetupKind: String, Equatable, Sendable {
        case tailscaleSignIn
        case easyTierNetworkSecret
        case easyTierConfigServerToken
        case tailcatAddress
    }

    case hostPassword(hostID: Host.ID, hostName: String)
    case hostDeviceKey(hostID: Host.ID, hostName: String)
    case hostRSAKey(hostID: Host.ID, hostName: String, needsLocalKey: Bool)
    case overlaySetup(networkID: UUID, networkName: String, kind: OverlaySetupKind)
    case voiceInputSetup(serviceName: String)

    package var id: String {
        switch self {
        case .hostPassword(let id, _): "host-password-\(id.uuidString)"
        case .hostDeviceKey(let id, _): "host-device-key-\(id.uuidString)"
        case .hostRSAKey(let id, _, _): "host-rsa-key-\(id.uuidString)"
        case .overlaySetup(let id, _, let kind): "overlay-\(kind.rawValue)-\(id.uuidString)"
        case .voiceInputSetup(let serviceName): "voice-input-\(serviceName)"
        }
    }

    package var title: String {
        switch self {
        case .hostPassword(_, let name), .hostDeviceKey(_, let name), .hostRSAKey(_, let name, _):
            name
        case .overlaySetup(_, let name, _):
            name
        case .voiceInputSetup(let serviceName):
            String(localized: "Voice Input (\(serviceName))")
        }
    }

    package var detail: String {
        switch self {
        case .hostPassword:
            String(localized: "Enter the SSH password for this Host.")
        case .hostDeviceKey:
            String(localized: "Authorize this device's key on this Host.")
        case .hostRSAKey(_, _, let needsLocalKey):
            if needsLocalKey {
                String(localized: "Create and authorize an RSA key on this device.")
            } else {
                String(localized: "Authorize this device's RSA key on this Host.")
            }
        case .overlaySetup(_, _, let kind):
            switch kind {
            case .tailscaleSignIn:
                String(localized: "Sign in or add an auth key in Overlay Networks.")
            case .easyTierNetworkSecret:
                String(localized: "Add the network secret in Overlay Networks.")
            case .easyTierConfigServerToken:
                String(localized: "Add the config server URL and token in Overlay Networks.")
            case .tailcatAddress:
                String(localized: "Add the tailcat address in Overlay Networks.")
            }
        case .voiceInputSetup:
            String(localized: "Add your API key and confirm consent in Voice Input settings.")
        }
    }
}

package struct ConfigurationMergePlan: Equatable, Sendable {
    package var overlayIDMap: [UUID: UUID]
    package var hostIDMap: [Host.ID: Host.ID]

    package var addedHostCount: Int
    package var matchedHostCount: Int
    package var addedOverlayCount: Int
    package var matchedOverlayCount: Int
    package var addedSnippetCount: Int
    package var matchedSnippetCount: Int
    package var addedLaunchPresetCount: Int
    package var matchedLaunchPresetCount: Int
    package var addedUnknownHostCount: Int
    package var settingsSections: [String]

    package var mergedHosts: [Host]
    package var addedUnknownHostEntries: [JSONValue]
    package var upgradedUnconfirmedHostIDs: Set<Host.ID>
    package var mergedSortOrder: HostSortOrder?
    package var mergedManualOrder: [Host.ID]?

    package var mergedOverlayNetworks: [ConfigurationOverlayNetwork]
    package var matchedOverlayIDs: Set<UUID>
    package var touchedOverlayIDs: Set<UUID>

    package var mergedSnippets: [Snippet]
    package var mergedLaunchPresets: [LaunchPreset]
    package var appliedPreferences: ConfigurationPreferencesSnapshot
    package var importedVoiceInputService: String?

    package var addedHostIDs: Set<Host.ID>
    package var touchedHostIDs: Set<Host.ID>
    package var followUpItems: [ImportFollowUpItem]

    package var hasChanges: Bool {
        addedHostCount > 0 || matchedHostCount > 0
            || addedOverlayCount > 0 || matchedOverlayCount > 0
            || addedSnippetCount > 0 || addedLaunchPresetCount > 0
            || addedUnknownHostCount > 0 || !settingsSections.isEmpty
    }
}

/// Pure, deterministic, merge-only planner for `.heelerconfig` imports.
/// Never deletes local Hosts, Overlay Networks, Snippets, Launch Presets, or
/// unknown future-build entries, and never copies `certificateProfileID` from
/// imported Hosts.
package enum ConfigurationMerger {
    package static let agentListFieldsSectionTitle = String(localized: "Agent List Fields")
    package static let pushRelaySectionTitle = String(localized: "Push Relay")

    package static func plan(
        input: ConfigurationMergeInput,
        snapshot: ConfigurationSnapshot
    ) -> ConfigurationMergePlan {
        // 1. Merge Overlay Networks first so Host routes can remap overlay IDs.
        let overlayResult = mergeOverlays(
            local: input.localOverlays.map(\.network),
            imported: snapshot.overlayNetworks)

        // 2. Merge Hosts using exact ID first, then natural identity.
        let hostResult = mergeHosts(
            local: input.localHosts,
            localUnknownHostEntries: input.localUnknownHostEntries,
            imported: snapshot.hosts.hosts,
            overlayIDMap: overlayResult.idMap,
            localSortOrder: input.localSortOrder,
            localManualOrder: input.localManualOrder,
            importedSortOrder: snapshot.hosts.sortOrder,
            importedManualOrder: snapshot.hosts.manualOrder)

        // 3. Preserve local unknown entries and deduplicate imported ones.
        let addedUnknownEntries = deduplicatedNewUnknownEntries(
            localUnknown: input.localUnknownHostEntries,
            importedUnknown: snapshot.hosts.unknownEntries,
            knownHostIDs: Set(hostResult.mergedHosts.map(\.id)))

        // 4. Merge Snippets (by ID or identical title + body).
        let snippetResult = mergeSnippets(local: input.localSnippets, imported: snapshot.snippets)

        // 5. Merge Launch Presets (by ID or case-insensitive trimmed name).
        let presetResult = mergeLaunchPresets(
            local: input.localLaunchPresets,
            imported: snapshot.preferences.launchPresets ?? [])

        // 6. Remap Host-keyed preferences through `hostResult.idMap`.
        let (appliedPreferences, sections) = remapPreferences(
            snapshot.preferences,
            hostIDMap: hostResult.idMap,
            hasLaunchPresetUpdates: presetResult.addedCount > 0)

        let importedVoiceService = nonLocalVoiceService(from: appliedPreferences.voiceInput)

        let followUps = followUps(
            hosts: hostResult.mergedHosts,
            addedHostIDs: hostResult.addedIDs,
            touchedHostIDs: hostResult.touchedIDs,
            overlays: overlayResult.merged,
            touchedOverlayIDs: overlayResult.touchedIDs,
            importedVoiceInputService: importedVoiceService,
            credentials: input.credentials)

        return ConfigurationMergePlan(
            overlayIDMap: overlayResult.idMap,
            hostIDMap: hostResult.idMap,
            addedHostCount: hostResult.addedCount,
            matchedHostCount: hostResult.matchedCount,
            addedOverlayCount: overlayResult.addedCount,
            matchedOverlayCount: overlayResult.matchedCount,
            addedSnippetCount: snippetResult.addedCount,
            matchedSnippetCount: snippetResult.matchedCount,
            addedLaunchPresetCount: presetResult.addedCount,
            matchedLaunchPresetCount: presetResult.matchedCount,
            addedUnknownHostCount: addedUnknownEntries.count,
            settingsSections: sections,
            mergedHosts: hostResult.mergedHosts,
            addedUnknownHostEntries: addedUnknownEntries,
            upgradedUnconfirmedHostIDs: hostResult.upgradedUnconfirmedIDs,
            mergedSortOrder: hostResult.sortOrder,
            mergedManualOrder: hostResult.manualOrder,
            mergedOverlayNetworks: overlayResult.merged,
            matchedOverlayIDs: overlayResult.matchedIDs,
            touchedOverlayIDs: overlayResult.touchedIDs,
            mergedSnippets: snippetResult.merged,
            mergedLaunchPresets: presetResult.merged,
            appliedPreferences: appliedPreferences,
            importedVoiceInputService: importedVoiceService,
            addedHostIDs: hostResult.addedIDs,
            touchedHostIDs: hostResult.touchedIDs,
            followUpItems: followUps)
    }

    /// Computes setup follow-up items against current local credential state.
    /// Used both for the Merge Preview sheet and the post-import summary.
    package static func followUps(
        hosts: [Host],
        addedHostIDs: Set<Host.ID>,
        touchedHostIDs: Set<Host.ID>,
        overlays: [ConfigurationOverlayNetwork],
        touchedOverlayIDs: Set<UUID>,
        importedVoiceInputService: String?,
        credentials: LocalCredentialState
    ) -> [ImportFollowUpItem] {
        let serverLabels = HostMachine.serverLabels(for: hosts)
        let sharedNames = HostMachine.sharedNames(for: hosts)
        var items: [ImportFollowUpItem] = []

        for host in hosts where touchedHostIDs.contains(host.id) {
            var labeled = host
            labeled.serverLabel = serverLabels[host.id]
            labeled.sharedHostName = sharedNames[host.id]
            let displayName = labeled.displayName
            switch host.authMethod {
            case .password:
                if !credentials.passwordHostIDs.contains(host.id) {
                    items.append(.hostPassword(hostID: host.id, hostName: displayName))
                }
            case .deviceKey:
                if addedHostIDs.contains(host.id) {
                    items.append(.hostDeviceKey(hostID: host.id, hostName: displayName))
                }
            case .rsaKey:
                if addedHostIDs.contains(host.id) || !credentials.hasRSAKey {
                    items.append(
                        .hostRSAKey(
                            hostID: host.id, hostName: displayName, needsLocalKey: !credentials.hasRSAKey))
                }
            }
        }

        for overlay in overlays where touchedOverlayIDs.contains(overlay.id) {
            let hasSecret = credentials.overlayIDsWithSecret.contains(overlay.id)
            switch overlay.settings {
            case .tailscale:
                if !hasSecret && !credentials.tailscaleIDsWithLogin.contains(overlay.id) {
                    items.append(
                        .overlaySetup(
                            networkID: overlay.id, networkName: overlay.displayName,
                            kind: .tailscaleSignIn))
                }
            case .easytier:
                if !hasSecret {
                    items.append(
                        .overlaySetup(
                            networkID: overlay.id, networkName: overlay.displayName,
                            kind: .easyTierNetworkSecret))
                }
            case .easytierConfigServer:
                if !hasSecret {
                    items.append(
                        .overlaySetup(
                            networkID: overlay.id, networkName: overlay.displayName,
                            kind: .easyTierConfigServerToken))
                }
            case .tailcat:
                if !hasSecret {
                    items.append(
                        .overlaySetup(
                            networkID: overlay.id, networkName: overlay.displayName,
                            kind: .tailcatAddress))
                }
            case .zerotier:
                break
            }
        }

        if let importedVoiceInputService, !credentials.voiceInputReady {
            items.append(.voiceInputSetup(serviceName: importedVoiceInputService))
        }

        return items
    }

    // MARK: - Overlay Network Merge

    private struct OverlayMergeResult {
        var merged: [ConfigurationOverlayNetwork]
        var idMap: [UUID: UUID]
        var matchedIDs: Set<UUID>
        var touchedIDs: Set<UUID>
        var addedCount: Int
        var matchedCount: Int
    }

    private static func mergeOverlays(
        local: [ConfigurationOverlayNetwork],
        imported: [ConfigurationOverlayNetwork]
    ) -> OverlayMergeResult {
        var merged = local
        var idMap: [UUID: UUID] = [:]
        var matchedIDs: Set<UUID> = []
        var touchedIDs: Set<UUID> = []
        var matchedIndicesByImported: [Int: Int] = [:]
        var claimedLocalIndices: Set<Int> = []
        var usedIDs = Set(local.map(\.id))

        // Pass 1: exact UUID match with compatible overlay type.
        for (importedIndex, incoming) in imported.enumerated() {
            if let localIndex = merged.firstIndex(where: {
                $0.id == incoming.id && $0.settings.compatibilityKey == incoming.settings.compatibilityKey
            }) {
                matchedIndicesByImported[importedIndex] = localIndex
                claimedLocalIndices.insert(localIndex)
                idMap[incoming.id] = merged[localIndex].id
            }
        }

        // Pass 2: natural-key match for overlays added separately on both devices.
        for (importedIndex, incoming) in imported.enumerated() where matchedIndicesByImported[importedIndex] == nil {
            guard let naturalKey = incoming.settings.naturalKey else { continue }
            let candidates = merged.indices.filter { index in
                merged[index].settings.compatibilityKey == incoming.settings.compatibilityKey
                    && merged[index].settings.naturalKey == naturalKey
            }
            guard !candidates.isEmpty else { continue }
            let incomingName = incoming.name.trimmingCharacters(in: .whitespaces).lowercased()
            let best = candidates.min { lhs, rhs in
                let lhsUnclaimed = !claimedLocalIndices.contains(lhs)
                let rhsUnclaimed = !claimedLocalIndices.contains(rhs)
                if lhsUnclaimed != rhsUnclaimed { return lhsUnclaimed }
                let lhsNameMatch = !incomingName.isEmpty
                    && merged[lhs].name.trimmingCharacters(in: .whitespaces).lowercased() == incomingName
                let rhsNameMatch = !incomingName.isEmpty
                    && merged[rhs].name.trimmingCharacters(in: .whitespaces).lowercased() == incomingName
                if lhsNameMatch != rhsNameMatch { return lhsNameMatch }
                return lhs < rhs
            }
            if let best {
                matchedIndicesByImported[importedIndex] = best
                claimedLocalIndices.insert(best)
                idMap[incoming.id] = merged[best].id
            }
        }

        var addedCount = 0
        var matchedCount = 0
        var seenMatchedLocal: Set<UUID> = []

        for (importedIndex, incoming) in imported.enumerated() {
            if let localIndex = matchedIndicesByImported[importedIndex] {
                let target = merged[localIndex]
                merged[localIndex] = mergeOverlay(local: target, imported: incoming)
                matchedIDs.insert(target.id)
                touchedIDs.insert(target.id)
                if seenMatchedLocal.insert(target.id).inserted {
                    matchedCount += 1
                }
            } else {
                var targetID = incoming.id
                if usedIDs.contains(targetID) {
                    targetID = UUID()
                }
                usedIDs.insert(targetID)
                idMap[incoming.id] = targetID
                let added = ConfigurationOverlayNetwork(
                    id: targetID, name: incoming.name, settings: incoming.settings)
                merged.append(added)
                touchedIDs.insert(targetID)
                addedCount += 1
            }
        }

        return OverlayMergeResult(
            merged: merged,
            idMap: idMap,
            matchedIDs: matchedIDs,
            touchedIDs: touchedIDs,
            addedCount: addedCount,
            matchedCount: matchedCount)
    }

    private static func mergeOverlay(
        local: ConfigurationOverlayNetwork,
        imported: ConfigurationOverlayNetwork
    ) -> ConfigurationOverlayNetwork {
        let name = local.name.trimmingCharacters(in: .whitespaces).isEmpty ? imported.name : local.name
        let settings: ConfigurationOverlayNetwork.Settings
        switch (local.settings, imported.settings) {
        case (.tailscale(let localURL), .tailscale):
            // Keep local controlURL so an active local Tailscale login is not invalidated.
            settings = .tailscale(controlURL: localURL)
        case (.zerotier(let networkID, let localMoons, let localPlanet),
            .zerotier(_, let importedMoons, let importedPlanet)):
            var seenMoons = Set(localMoons)
            var mergedMoons = localMoons
            for moon in importedMoons where seenMoons.insert(moon).inserted {
                mergedMoons.append(moon)
            }
            settings = .zerotier(
                networkID: networkID,
                moons: mergedMoons,
                planet: localPlanet ?? importedPlanet)
        case (.easytier(let networkName, let localPeers), .easytier(_, let importedPeers)):
            var seenPeers = Set(localPeers.map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
            var mergedPeers = localPeers
            for peer in importedPeers {
                let normalized = peer.trimmingCharacters(in: .whitespaces).lowercased()
                if !normalized.isEmpty, seenPeers.insert(normalized).inserted {
                    mergedPeers.append(peer)
                }
            }
            settings = .easytier(networkName: networkName, peers: mergedPeers)
        case (.easytierConfigServer(let server, let requireEncryption), .easytierConfigServer):
            // Never downgrade an already-configured local encryption setting.
            settings = .easytierConfigServer(server: server, requireEncryption: requireEncryption)
        case (.tailcat, .tailcat):
            settings = .tailcat
        default:
            settings = local.settings
        }
        return ConfigurationOverlayNetwork(id: local.id, name: name, settings: settings)
    }

    // MARK: - Host Merge

    private struct RouteEndpointKey: Hashable {
        let address: String
        let port: Int
        let jumpAddress: String
        let jumpPort: Int
        let jumpUsername: String

        init(_ route: HostRoute) {
            address = route.address.trimmingCharacters(in: .whitespaces).lowercased()
            port = route.port
            if let jump = route.jumpHost {
                jumpAddress = jump.address.trimmingCharacters(in: .whitespaces).lowercased()
                jumpPort = jump.port
                jumpUsername = jump.username.trimmingCharacters(in: .whitespaces)
            } else {
                jumpAddress = ""
                jumpPort = 22
                jumpUsername = ""
            }
        }
    }

    private struct RouteIdentityKey: Hashable {
        let endpoint: RouteEndpointKey
        let overlayNetworkID: UUID?

        init(_ route: HostRoute) {
            endpoint = RouteEndpointKey(route)
            overlayNetworkID = route.overlayNetworkID
        }
    }

    private struct HostMergeResult {
        var mergedHosts: [Host]
        var idMap: [Host.ID: Host.ID]
        var addedIDs: Set<Host.ID>
        var touchedIDs: Set<Host.ID>
        var upgradedUnconfirmedIDs: Set<Host.ID>
        var addedCount: Int
        var matchedCount: Int
        var sortOrder: HostSortOrder?
        var manualOrder: [Host.ID]?
    }

    private static func mergeHosts(
        local: [Host],
        localUnknownHostEntries: [JSONValue],
        imported: [Host],
        overlayIDMap: [UUID: UUID],
        localSortOrder: HostSortOrder,
        localManualOrder: [Host.ID],
        importedSortOrder: HostSortOrder?,
        importedManualOrder: [Host.ID]?
    ) -> HostMergeResult {
        var merged = local
        var idMap: [Host.ID: Host.ID] = [:]
        var matchedIndicesByImported: [Int: Int] = [:]
        var claimedLocalIndices: Set<Int> = []
        var effectiveServerByLocalIndex: [Int: Host.ServerConfig] = [:]
        var usedHostIDs = Set(local.map(\.id))
        for entry in localUnknownHostEntries {
            if let id = ConfigurationHostsSnapshot.unknownEntryID(of: entry).flatMap(Host.ID.init(uuidString:)) {
                usedHostIDs.insert(id)
            }
        }

        let sanitizedImported: [Host] = imported.map { raw in
            var host = ConfigurationHostsSnapshot.sanitizingForTransfer(raw)
            host.routes = host.routes.map { route in
                var remapped = route
                if let overlayID = route.overlayNetworkID, let localOverlayID = overlayIDMap[overlayID] {
                    remapped.overlayNetworkID = localOverlayID
                }
                return remapped
            }
            return host
        }

        // Pass 1: exact Host UUID match when server kinds are compatible.
        for (importedIndex, incoming) in sanitizedImported.enumerated() {
            if let localIndex = merged.firstIndex(where: {
                $0.id == incoming.id && areIDMatchCompatible(local: $0, imported: incoming)
            }) {
                matchedIndicesByImported[importedIndex] = localIndex
                claimedLocalIndices.insert(localIndex)
                let currentServer = effectiveServerByLocalIndex[localIndex] ?? merged[localIndex].serverConfig
                if !currentServer.kind.isConfirmed && incoming.serverKind.isConfirmed
                    && incoming.serverKind.isValidSessionName(incoming.sessionName)
                {
                    effectiveServerByLocalIndex[localIndex] = incoming.serverConfig
                }
                idMap[incoming.id] = merged[localIndex].id
            }
        }

        // Pass 2: natural identity match (different UUIDs across devices).
        for (importedIndex, incoming) in sanitizedImported.enumerated()
        where matchedIndicesByImported[importedIndex] == nil {
            let incomingUser = incoming.username.trimmingCharacters(in: .whitespaces)
            let incomingEndpoints = Set(incoming.routes.map(RouteEndpointKey.init))
            let incomingRoutes = Set(incoming.routes.map(RouteIdentityKey.init))
            let incomingName = incoming.name.trimmingCharacters(in: .whitespaces).lowercased()

            let candidates: [(index: Int, overlap: Int, exactRouteOverlap: Int, effectiveKind: ServerKind)] =
                merged.indices.compactMap { index in
                    let existing = merged[index]
                    guard existing.username.trimmingCharacters(in: .whitespaces) == incomingUser else {
                        return nil
                    }
                    var effectiveExisting = existing
                    if let claimedServer = effectiveServerByLocalIndex[index] {
                        effectiveExisting.serverConfig = claimedServer
                    }
                    guard areServersNaturallyCompatible(local: effectiveExisting, imported: incoming) else {
                        return nil
                    }
                    let existingEndpoints = Set(existing.routes.map(RouteEndpointKey.init))
                    let overlap = existingEndpoints.intersection(incomingEndpoints).count
                    guard overlap > 0 else { return nil }
                    let exactRouteOverlap = Set(existing.routes.map(RouteIdentityKey.init))
                        .intersection(incomingRoutes).count
                    return (index, overlap, exactRouteOverlap, effectiveExisting.serverKind)
                }
            guard !candidates.isEmpty else { continue }

            let best = candidates.min { lhs, rhs in
                let lhsUnclaimed = !claimedLocalIndices.contains(lhs.index)
                let rhsUnclaimed = !claimedLocalIndices.contains(rhs.index)
                if lhsUnclaimed != rhsUnclaimed { return lhsUnclaimed }
                let lhsHost = merged[lhs.index]
                let rhsHost = merged[rhs.index]
                let lhsExactKind = lhs.effectiveKind == incoming.serverKind
                let rhsExactKind = rhs.effectiveKind == incoming.serverKind
                if lhsExactKind != rhsExactKind { return lhsExactKind }
                if lhs.exactRouteOverlap != rhs.exactRouteOverlap {
                    return lhs.exactRouteOverlap > rhs.exactRouteOverlap
                }
                if lhs.overlap != rhs.overlap { return lhs.overlap > rhs.overlap }
                let lhsNameMatch = !incomingName.isEmpty
                    && lhsHost.name.trimmingCharacters(in: .whitespaces).lowercased() == incomingName
                let rhsNameMatch = !incomingName.isEmpty
                    && rhsHost.name.trimmingCharacters(in: .whitespaces).lowercased() == incomingName
                if lhsNameMatch != rhsNameMatch { return lhsNameMatch }
                let lhsSameAuth = lhsHost.authMethod == incoming.authMethod
                let rhsSameAuth = rhsHost.authMethod == incoming.authMethod
                if lhsSameAuth != rhsSameAuth { return lhsSameAuth }
                if lhs.index != rhs.index { return lhs.index < rhs.index }
                return lhsHost.id.uuidString < rhsHost.id.uuidString
            }

            if let best {
                matchedIndicesByImported[importedIndex] = best.index
                claimedLocalIndices.insert(best.index)
                let currentServer = effectiveServerByLocalIndex[best.index] ?? merged[best.index].serverConfig
                if !currentServer.kind.isConfirmed && incoming.serverKind.isConfirmed
                    && incoming.serverKind.isValidSessionName(incoming.sessionName)
                {
                    effectiveServerByLocalIndex[best.index] = incoming.serverConfig
                }
                idMap[incoming.id] = merged[best.index].id
            }
        }

        var addedIDs: Set<Host.ID> = []
        var touchedIDs: Set<Host.ID> = []
        var upgradedUnconfirmedIDs: Set<Host.ID> = []
        var addedCount = 0
        var matchedCount = 0
        var seenMatchedLocal: Set<Host.ID> = []

        for (importedIndex, incoming) in sanitizedImported.enumerated() {
            if let localIndex = matchedIndicesByImported[importedIndex] {
                let existing = merged[localIndex]
                let wasUnconfirmed = !existing.serverKind.isConfirmed
                let updated = mergeHost(local: existing, imported: incoming)
                merged[localIndex] = updated
                if wasUnconfirmed && updated.serverKind.isConfirmed {
                    upgradedUnconfirmedIDs.insert(updated.id)
                }
                touchedIDs.insert(updated.id)
                if seenMatchedLocal.insert(updated.id).inserted {
                    matchedCount += 1
                }
            } else {
                var newID = incoming.id
                if usedHostIDs.contains(newID) {
                    newID = UUID()
                }
                usedHostIDs.insert(newID)
                idMap[incoming.id] = newID
                let added = Host(
                    id: newID,
                    name: incoming.name,
                    icon: incoming.icon,
                    username: incoming.username,
                    authConfig: .init(method: incoming.authMethod, certificateProfileID: nil),
                    serverConfig: incoming.serverConfig,
                    routes: incoming.routes)
                merged.append(added)
                addedIDs.insert(newID)
                touchedIDs.insert(newID)
                addedCount += 1
            }
        }

        let resolvedSortOrder: HostSortOrder? =
            local.isEmpty && !merged.isEmpty ? importedSortOrder : nil
        let resolvedManualOrder = computeMergedManualOrder(
            localHosts: local,
            localManualOrder: localManualOrder,
            localSortOrder: localSortOrder,
            mergedHosts: merged,
            addedIDs: addedIDs,
            importedManualOrder: importedManualOrder,
            hostIDMap: idMap)

        return HostMergeResult(
            mergedHosts: merged,
            idMap: idMap,
            addedIDs: addedIDs,
            touchedIDs: touchedIDs,
            upgradedUnconfirmedIDs: upgradedUnconfirmedIDs,
            addedCount: addedCount,
            matchedCount: matchedCount,
            sortOrder: resolvedSortOrder,
            manualOrder: resolvedManualOrder)
    }

    private static func areIDMatchCompatible(local: Host, imported: Host) -> Bool {
        if !local.serverKind.isConfirmed { return true }
        if !imported.serverKind.isConfirmed { return true }
        return local.serverKind == imported.serverKind
    }

    private static func areServersNaturallyCompatible(local: Host, imported: Host) -> Bool {
        if !local.serverKind.isConfirmed || !imported.serverKind.isConfirmed {
            return true
        }
        guard local.serverKind == imported.serverKind else { return false }
        switch local.serverKind {
        case .herdrTUI:
            return local.herdrEndpoint == imported.herdrEndpoint
                && local.sessionName.trimmingCharacters(in: .whitespaces)
                    == imported.sessionName.trimmingCharacters(in: .whitespaces)
        case .herdrCore:
            return HerdrCoreSessionName.normalized(local.sessionName)
                == HerdrCoreSessionName.normalized(imported.sessionName)
        case .tmux:
            return TmuxSocketName.normalized(local.sessionName)
                == TmuxSocketName.normalized(imported.sessionName)
        case .rex, .unconfirmed:
            return true
        }
    }

    private static func mergeHost(local: Host, imported: Host) -> Host {
        let name = local.name.trimmingCharacters(in: .whitespaces).isEmpty ? imported.name : local.name
        let icon = local.icon == .server ? imported.icon : local.icon

        // Preserve local serverConfig when confirmed so endpoints and resolved
        // paths never regress. Only upgrade an unconfirmed local placeholder.
        let serverConfig: Host.ServerConfig
        if !local.serverKind.isConfirmed && imported.serverKind.isConfirmed
            && imported.serverKind.isValidSessionName(imported.sessionName)
        {
            serverConfig = imported.serverConfig
        } else {
            serverConfig = local.serverConfig
        }

        // Deduplicate routes while keeping local route IDs and leases intact.
        var mergedRoutes = local.routes
        var seenRoutes = Set(local.routes.map(RouteIdentityKey.init))
        var usedRouteIDs = Set(local.routes.map(\.id))
        for route in imported.routes {
            let key = RouteIdentityKey(route)
            guard seenRoutes.insert(key).inserted else { continue }
            var routeToAppend = route
            if usedRouteIDs.contains(routeToAppend.id) {
                routeToAppend = HostRoute(
                    id: UUID(),
                    address: route.address,
                    port: route.port,
                    jumpHost: route.jumpHost,
                    overlayNetworkID: route.overlayNetworkID)
            }
            usedRouteIDs.insert(routeToAppend.id)
            mergedRoutes.append(routeToAppend)
        }

        // Keep local `authConfig` verbatim (including local `certificateProfileID`)
        // so merging never drops a Keychain password or certificate profile.
        return Host(
            id: local.id,
            name: name,
            icon: icon,
            username: local.username,
            authConfig: local.authConfig,
            serverConfig: serverConfig,
            routes: mergedRoutes)
    }

    private static func computeMergedManualOrder(
        localHosts: [Host],
        localManualOrder: [Host.ID],
        localSortOrder: HostSortOrder,
        mergedHosts: [Host],
        addedIDs: Set<Host.ID>,
        importedManualOrder: [Host.ID]?,
        hostIDMap: [Host.ID: Host.ID]
    ) -> [Host.ID]? {
        guard !addedIDs.isEmpty else { return nil }
        guard !localManualOrder.isEmpty || (localHosts.isEmpty && !(importedManualOrder ?? []).isEmpty) else {
            return nil
        }
        var order = localManualOrder
        if order.isEmpty, localSortOrder == .manual {
            order = localHosts.map(\.id)
        }
        var seen = Set(order)
        if let importedManualOrder {
            for importedID in importedManualOrder {
                let mappedID = hostIDMap[importedID] ?? importedID
                if addedIDs.contains(mappedID), seen.insert(mappedID).inserted {
                    order.append(mappedID)
                }
            }
        }
        for host in mergedHosts where addedIDs.contains(host.id) && seen.insert(host.id).inserted {
            order.append(host.id)
        }
        return order
    }

    // MARK: - Unknown Future-Build Entries

    private static func deduplicatedNewUnknownEntries(
        localUnknown: [JSONValue],
        importedUnknown: [JSONValue],
        knownHostIDs: Set<Host.ID>
    ) -> [JSONValue] {
        var seenIDs = Set(knownHostIDs.map { $0.uuidString.lowercased() })
        for entry in localUnknown {
            if let id = ConfigurationHostsSnapshot.unknownEntryID(of: entry) {
                seenIDs.insert(id)
            }
        }
        var seenValues = Set<Data>()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for entry in localUnknown {
            let sanitized = ConfigurationHostsSnapshot.sanitizingUnknownEntry(entry)
            if let data = try? encoder.encode(sanitized) {
                seenValues.insert(data)
            }
        }

        var added: [JSONValue] = []
        for rawEntry in importedUnknown {
            let entry = ConfigurationHostsSnapshot.sanitizingUnknownEntry(rawEntry)
            if let id = ConfigurationHostsSnapshot.unknownEntryID(of: entry) {
                guard seenIDs.insert(id).inserted else { continue }
            }
            if let data = try? encoder.encode(entry) {
                guard seenValues.insert(data).inserted else { continue }
            }
            added.append(entry)
        }
        return added
    }

    // MARK: - Snippets & Launch Presets

    private struct SnippetMergeResult {
        var merged: [Snippet]
        var addedCount: Int
        var matchedCount: Int
    }

    private struct SnippetNaturalKey: Hashable {
        let title: String
        let body: String
    }

    private static func mergeSnippets(local: [Snippet], imported: [Snippet]) -> SnippetMergeResult {
        var merged = local
        var seenIDs = Set(local.map(\.id))
        var seenKeys = Set(local.map { SnippetNaturalKey(title: $0.title, body: $0.body) })
        var addedCount = 0
        var matchedCount = 0

        for snippet in imported {
            guard let validated = try? Snippet.make(id: snippet.id, title: snippet.title, body: snippet.body) else {
                continue
            }
            let key = SnippetNaturalKey(title: validated.title, body: validated.body)
            if seenIDs.contains(validated.id) || seenKeys.contains(key) {
                matchedCount += 1
                continue
            }
            seenIDs.insert(validated.id)
            seenKeys.insert(key)
            merged.append(validated)
            addedCount += 1
        }
        return SnippetMergeResult(merged: merged, addedCount: addedCount, matchedCount: matchedCount)
    }

    private struct LaunchPresetMergeResult {
        var merged: [LaunchPreset]
        var addedCount: Int
        var matchedCount: Int
    }

    private static func mergeLaunchPresets(
        local: [LaunchPreset],
        imported: [LaunchPreset]
    ) -> LaunchPresetMergeResult {
        var merged = local
        var seenIDs = Set(local.map(\.id))
        var seenNames = Set(local.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var addedCount = 0
        var matchedCount = 0

        for preset in imported {
            let trimmedName = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { continue }
            let lowered = trimmedName.lowercased()
            if seenIDs.contains(preset.id) || seenNames.contains(lowered) {
                matchedCount += 1
                continue
            }
            var sanitized = preset
            sanitized.name = trimmedName
            sanitized.environment = preset.environment.filter { !$0.isBlank }.map {
                LaunchPreset.Variable(
                    name: $0.name.trimmingCharacters(in: .whitespaces),
                    value: $0.value)
            }
            let validVariables = sanitized.environment.allSatisfy { UsageAccountFile.isVariable($0.name) }
            let validArgs: Bool
            if case .success = StartAgentStore.parseArguments(
                StartAgentStore.normalizeSmartPunctuation(sanitized.arguments))
            {
                validArgs = true
            } else {
                validArgs = false
            }
            guard validVariables, validArgs else { continue }
            let uniqueVars = Set(sanitized.environment.map(\.name)).count == sanitized.environment.count
            guard uniqueVars else { continue }
            seenIDs.insert(sanitized.id)
            seenNames.insert(lowered)
            merged.append(sanitized)
            addedCount += 1
        }
        return LaunchPresetMergeResult(merged: merged, addedCount: addedCount, matchedCount: matchedCount)
    }

    // MARK: - Preferences

    private static func remapPreferences(
        _ preferences: ConfigurationPreferencesSnapshot,
        hostIDMap: [Host.ID: Host.ID],
        hasLaunchPresetUpdates: Bool
    ) -> (ConfigurationPreferencesSnapshot, [String]) {
        var remapped = preferences
        if let layouts = preferences.agentRowLayouts {
            var next: [Host.ID: AgentRowLayout] = [:]
            for (hostID, layout) in layouts {
                let normalized = layout.normalizedForConsole()
                guard (try? normalized.validate()) != nil else { continue }
                next[hostIDMap[hostID] ?? hostID] = normalized
            }
            remapped.agentRowLayouts = next.isEmpty ? nil : next
        }
        if var gitHub = preferences.gitHub {
            gitHub.selectedHostID = gitHub.selectedHostID.map { hostIDMap[$0] ?? $0 }
            gitHub.pullRequestFilter = gitHub.pullRequestFilter.valid(for: .pullRequest)
            gitHub.issueFilter = gitHub.issueFilter.valid(for: .issue)
            remapped.gitHub = gitHub
        }
        if var usage = preferences.agentUsage {
            var next: [Host.ID: ConfigurationPreferencesSnapshot.UsageHostChoiceDTO] = [:]
            for (hostID, choice) in usage.hostChoices {
                next[hostIDMap[hostID] ?? hostID] = choice
            }
            usage.hostChoices = next
            remapped.agentUsage = usage
        }
        // Keep only non-empty section labels for the Merge Preview sheet.
        var sections: [String] = []
        if remapped.appAppearance != nil || remapped.terminalThemeLight != nil || remapped.terminalThemeDark != nil {
            sections.append(String(localized: "Appearance"))
        }
        if remapped.terminalFont != nil || remapped.chatFont != nil || remapped.chatFoldsFinishedTurns != nil {
            sections.append(String(localized: "Terminal & Chat"))
        }
        if let layouts = remapped.agentRowLayouts, !layouts.isEmpty {
            sections.append(Self.agentListFieldsSectionTitle)
        }
        if remapped.agentDetailSurface != nil || remapped.agentInputMode != nil {
            sections.append(String(localized: "Agent Controls"))
        }
        if hasLaunchPresetUpdates {
            sections.append(String(localized: "Launch Presets"))
        }
        if remapped.gitHub != nil {
            sections.append(String(localized: "GitHub"))
        }
        if remapped.agentUsage != nil {
            sections.append(String(localized: "Usage"))
        }
        if let relay = remapped.notificationRelayURL,
            ConfigurationPreferencesSnapshot.validatedNotificationRelayURL(relay) != nil
        {
            sections.append(Self.pushRelaySectionTitle)
        } else {
            remapped.notificationRelayURL = nil
        }
        if var voice = remapped.voiceInput {
            if let options = voice.requestOptions {
                let validOptions = VoiceInputRequestOptions.validatedEntries(options)
                voice.requestOptions = validOptions.isEmpty ? nil : validOptions
                remapped.voiceInput = voice
            }
            let hasLanguage = !(voice.onDeviceLanguage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty
            if voice.service != nil || voice.customBaseURL != nil || voice.customModel != nil
                || !(voice.requestOptions ?? [:]).isEmpty || !(voice.keywords ?? []).isEmpty
                || !(voice.prompt ?? "").isEmpty || hasLanguage
            {
                sections.append(String(localized: "Voice Input"))
            }
        }
        return (remapped, sections)
    }

    private static func nonLocalVoiceService(
        from voice: ConfigurationPreferencesSnapshot.VoiceInputPreferences?
    ) -> String? {
        guard let rawService = voice?.service,
            rawService != "on-device",
            let service = VoiceInputService(storageValue: rawService)
        else { return nil }
        return service.displayName
    }
}
