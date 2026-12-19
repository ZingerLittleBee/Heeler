import Foundation
import HeelerCore
import HeelerDomain
import HeelerOverlay

/// Outcome returned after applying a `ConfigurationMergePlan` to live stores.
struct ConfigurationImportOutcome: Sendable {
    let addedHostCount: Int
    let matchedHostCount: Int
    let addedOverlayCount: Int
    let matchedOverlayCount: Int
    let addedSnippetCount: Int
    let matchedSnippetCount: Int
    let addedLaunchPresetCount: Int
    let matchedLaunchPresetCount: Int
    let addedUnknownHostCount: Int
    let settingsSections: [String]
    let skippedOverlaysBecauseCatalogUnreadable: Bool
    let skippedSnippetsBecauseCatalogUnreadable: Bool
    let skippedAgentLayoutsBecauseCatalogUnreadable: Bool
    let followUpItems: [ImportFollowUpItem]

    var hasAnyImportActivity: Bool {
        addedHostCount > 0 || matchedHostCount > 0
            || addedOverlayCount > 0 || matchedOverlayCount > 0
            || addedSnippetCount > 0 || addedLaunchPresetCount > 0
            || addedUnknownHostCount > 0 || !settingsSections.isEmpty
    }
}

/// Bridges live app stores with the pure `HeelerDomain` configuration snapshot
/// and merge engine. Enforces zero-secret export, device-local overlay defaults,
/// and catalog-unavailability guards.
@MainActor
enum ConfigurationTransferService {
    static func readSnapshot(from url: URL) throws -> ConfigurationSnapshot {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        if let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            fileSize > ConfigurationSnapshot.maximumFileBytes
        {
            throw ConfigurationTransferError.fileTooLarge(limitBytes: ConfigurationSnapshot.maximumFileBytes)
        }
        let data = try Data(contentsOf: url)
        return try ConfigurationSnapshot.decodeJSON(data)
    }

    static func exportSnapshot(
        hostStore: HostStore,
        overlayNetworks: OverlayNetworkStore?,
        terminal: TerminalSettings,
        appearance: AppAppearanceSettings,
        relaySettings: NotificationRelaySettings,
        console: ConsoleStore,
        voiceInput: VoiceInputSession?,
        inputMode: AgentInputModeSettings? = nil,
        detailSurface: AgentDetailSurfaceSettings? = nil,
        defaults: UserDefaults = .standard
    ) throws -> ConfigurationSnapshot {
        guard !hostStore.isCatalogUnavailable else {
            throw ConfigurationTransferError.unreadableCatalog
        }

        let hostsSnapshot = ConfigurationHostsSnapshot(
            hosts: hostStore.hosts.map(ConfigurationHostsSnapshot.sanitizingForTransfer),
            unknownEntries: hostStore.unknownEntriesForExport()
                .filter(ConfigurationHostsSnapshot.isValidUnknownEntry),
            sortOrder: hostStore.sortOrder,
            manualOrder: hostStore.sortOrder == .manual && !hostStore.hosts.isEmpty
                ? hostStore.hosts.map(\.id) : nil)

        let overlayDTOs: [ConfigurationOverlayNetwork]
        if let overlayNetworks, overlayNetworks.catalogLoadError == nil {
            overlayDTOs = overlayNetworks.networks.compactMap(toDTO)
        } else {
            overlayDTOs = []
        }

        let chatFont = defaults.string(forKey: ChatTextSettings.fontKey)
            .flatMap(ChatFontOption.init(rawValue:))?.rawValue
        let chatFolds = defaults.object(forKey: ChatFoldSettings.defaultsKey) as? Bool

        let usageChoices: [Host.ID: ConfigurationPreferencesSnapshot.UsageHostChoiceDTO] =
            hostStore.hosts.reduce(into: [:]) { result, host in
                if let choice = console.usageSettings.persistedChoice(for: host.id) {
                    result[host.id] = .init(choice)
                }
            }

        let gitHub = console.gitHub.settings
        let gitHubSnapshot = ConfigurationPreferencesSnapshot.GitHubPreferences(
            isEnabled: gitHub.isEnabled,
            selectedHostID: gitHub.selectedHostID,
            mergeDeletesBranch: gitHub.mergeDeletesBranch,
            pullRequestFilter: gitHub.pullRequestFilter,
            issueFilter: gitHub.issueFilter)

        let relayURL = relaySettings.relayURL
            .flatMap { ConfigurationPreferencesSnapshot.validatedNotificationRelayURL($0.absoluteString) }?
            .absoluteString

        let voiceSnapshot: ConfigurationPreferencesSnapshot.VoiceInputPreferences?
        if let voiceSettings = voiceInput?.settings {
            let exportedLanguage = voiceSettings.service == .onDevice
                ? voiceSettings.onDeviceLanguage
                : voiceSettings.persistedOnDeviceLanguage
            let candidate = ConfigurationPreferencesSnapshot.VoiceInputPreferences(
                service: voiceSettings.service?.storageValue,
                customBaseURL: voiceSettings.custom.baseURL.isEmpty ? nil : voiceSettings.custom.baseURL,
                customModel: voiceSettings.custom.model.isEmpty ? nil : voiceSettings.custom.model,
                requestOptions: voiceSettings.requestOptions.isEmpty ? nil : voiceSettings.requestOptions,
                keywords: voiceSettings.keywords.isEmpty ? nil : voiceSettings.keywords,
                prompt: voiceSettings.prompt.isEmpty ? nil : voiceSettings.prompt,
                onDeviceLanguage: exportedLanguage)
            let hasAnyValue = candidate.service != nil
                || candidate.customBaseURL != nil
                || candidate.customModel != nil
                || candidate.requestOptions != nil
                || candidate.keywords != nil
                || candidate.prompt != nil
                || candidate.onDeviceLanguage != nil
            voiceSnapshot = hasAnyValue ? candidate : nil
        } else {
            voiceSnapshot = nil
        }

        let preferences = ConfigurationPreferencesSnapshot(
            appAppearance: appearance.selection.rawValue,
            terminalThemeLight: terminal.themes.selection(for: .light).rawValue,
            terminalThemeDark: terminal.themes.selection(for: .dark).rawValue,
            terminalFont: terminal.fonts.selection.rawValue,
            chatFont: chatFont,
            chatFoldsFinishedTurns: chatFolds,
            agentRowLayouts: console.rowLayouts.catalogLoadError == nil && !console.rowLayouts.hostLayouts.isEmpty
                ? console.rowLayouts.hostLayouts : nil,
            agentDetailSurface: detailSurface?.preferred.rawValue,
            agentInputMode: inputMode?.mode.rawValue,
            launchPresets: console.launchPresets.presets.isEmpty ? nil : console.launchPresets.presets,
            gitHub: gitHubSnapshot,
            agentUsage: .init(isEnabled: console.isUsageEnabled, hostChoices: usageChoices),
            notificationRelayURL: relayURL,
            voiceInput: voiceSnapshot)

        return ConfigurationSnapshot(
            hosts: hostsSnapshot,
            overlayNetworks: overlayDTOs,
            snippets: terminal.snippets.catalogLoadError == nil ? terminal.snippets.snippets : [],
            preferences: preferences)
    }

    static func buildMergePlan(
        snapshot: ConfigurationSnapshot,
        hostStore: HostStore,
        overlayNetworks: OverlayNetworkStore?,
        terminal: TerminalSettings,
        console: ConsoleStore,
        voiceInput: VoiceInputSession?,
        rsaKeys: RSAKeyStore = RSAKeyStore()
    ) throws -> ConfigurationMergePlan {
        guard !hostStore.isCatalogUnavailable else {
            throw ConfigurationTransferError.unreadableCatalog
        }

        let localOverlays: [LocalOverlayState]
        if let overlayNetworks, overlayNetworks.catalogLoadError == nil {
            localOverlays = overlayNetworks.networks.compactMap { network in
                guard let dto = toDTO(network) else { return nil }
                return LocalOverlayState(
                    network: dto,
                    hasSecret: overlayNetworks.hasSecret(for: network),
                    hasKnownTailscaleLogin: overlayNetworks.hasKnownTailscaleLogin(for: network.id))
            }
        } else {
            localOverlays = []
        }

        let passwordHostIDs = Set(hostStore.hosts.filter { $0.authMethod == .password && hostStore.hasPassword(for: $0.id) }.map(\.id))
        let overlayIDsWithSecret = Set(localOverlays.filter(\.hasSecret).map(\.network.id))
        let tailscaleIDsWithLogin = Set(localOverlays.filter(\.hasKnownTailscaleLogin).map(\.network.id))

        let importedVoice = voiceServiceAndCustom(from: snapshot.preferences.voiceInput)
        let voiceInputReady = voiceInput?.settings.isReady(
            forImportedService: importedVoice.service,
            custom: importedVoice.custom) ?? false

        let credentials = LocalCredentialState(
            passwordHostIDs: passwordHostIDs,
            hasRSAKey: rsaKeys.hasStoredKey(),
            overlayIDsWithSecret: overlayIDsWithSecret,
            tailscaleIDsWithLogin: tailscaleIDsWithLogin,
            voiceInputReady: voiceInputReady)

        let input = ConfigurationMergeInput(
            localHosts: hostStore.hosts,
            localUnknownHostEntries: hostStore.unknownEntriesForExport(),
            localSortOrder: hostStore.sortOrder,
            localManualOrder: hostStore.persistedManualOrder,
            localOverlays: localOverlays,
            localSnippets: terminal.snippets.catalogLoadError == nil ? terminal.snippets.snippets : [],
            localLaunchPresets: console.launchPresets.presets,
            credentials: credentials)

        var plan = ConfigurationMerger.plan(input: input, snapshot: snapshot)
        if overlayNetworks == nil || overlayNetworks?.catalogLoadError != nil {
            plan.followUpItems.removeAll {
                if case .overlaySetup = $0 { return true }
                return false
            }
        }
        if console.rowLayouts.catalogLoadError != nil {
            plan.settingsSections.removeAll { $0 == ConfigurationMerger.agentListFieldsSectionTitle }
        }
        return plan
    }

    static func applyMergePlan(
        _ plan: ConfigurationMergePlan,
        hostStore: HostStore,
        overlayNetworks: OverlayNetworkStore?,
        terminal: TerminalSettings,
        appearance: AppAppearanceSettings,
        relaySettings: NotificationRelaySettings,
        console: ConsoleStore,
        voiceInput: VoiceInputSession?,
        inputMode: AgentInputModeSettings? = nil,
        detailSurface: AgentDetailSurfaceSettings? = nil,
        defaults: UserDefaults = .standard,
        rsaKeys: RSAKeyStore = RSAKeyStore(),
        applyNotificationRelayURL: Bool = true
    ) throws -> ConfigurationImportOutcome {
        guard !hostStore.isCatalogUnavailable else {
            throw ConfigurationTransferError.unreadableCatalog
        }

        try hostStore.applyMergedCatalog(
            hosts: plan.mergedHosts,
            addedUnknownEntries: plan.addedUnknownHostEntries,
            upgradedUnconfirmedIDs: plan.upgradedUnconfirmedHostIDs,
            sortOrder: plan.mergedSortOrder,
            manualOrder: plan.mergedManualOrder)

        var skippedOverlays = false
        var appliedOverlayCount = 0
        var matchedOverlayCount = 0

        if let overlayNetworks {
            if overlayNetworks.catalogLoadError != nil {
                skippedOverlays = true
            } else {
                let existingByID = Dictionary(uniqueKeysWithValues: overlayNetworks.networks.map { ($0.id, $0) })
                var retainedMatchedIDs = Set<UUID>()
                let converted = plan.mergedOverlayNetworks.compactMap { dto -> OverlayNetwork? in
                    guard let network = fromDTO(dto, existing: existingByID[dto.id]) else { return nil }
                    if plan.matchedOverlayIDs.contains(dto.id) {
                        retainedMatchedIDs.insert(dto.id)
                    }
                    return network
                }
                let beforeIDs = Set(overlayNetworks.networks.map(\.id))
                try overlayNetworks.applyMergedNetworks(converted, matchedIDs: retainedMatchedIDs)
                let afterIDs = Set(overlayNetworks.networks.map(\.id))
                appliedOverlayCount = afterIDs.subtracting(beforeIDs).count
                matchedOverlayCount = retainedMatchedIDs.count
            }
        } else {
            skippedOverlays = plan.addedOverlayCount > 0 || plan.matchedOverlayCount > 0
        }

        var skippedSnippets = false
        var appliedSnippetCount = 0
        var matchedSnippetCount = 0
        if terminal.snippets.catalogLoadError != nil {
            skippedSnippets = true
        } else {
            try terminal.snippets.applyMerged(plan.mergedSnippets)
            appliedSnippetCount = plan.addedSnippetCount
            matchedSnippetCount = plan.matchedSnippetCount
        }

        let prefs = plan.appliedPreferences
        if let rawAppearance = prefs.appAppearance,
            let option = AppAppearanceOption(rawValue: rawAppearance)
        {
            appearance.select(option)
        }
        if let rawLight = prefs.terminalThemeLight,
            let option = TerminalThemeOption(rawValue: rawLight)
        {
            terminal.themes.select(option, for: .light)
        }
        if let rawDark = prefs.terminalThemeDark,
            let option = TerminalThemeOption(rawValue: rawDark)
        {
            terminal.themes.select(option, for: .dark)
        }
        if let rawFont = prefs.terminalFont,
            let option = TerminalFontOption(rawValue: rawFont)
                ?? TerminalFontOption.retiredRawValues[rawFont]
        {
            terminal.fonts.select(option)
        }
        if let rawChatFont = prefs.chatFont,
            let option = ChatFontOption(rawValue: rawChatFont)
        {
            defaults.set(option.rawValue, forKey: ChatTextSettings.fontKey)
        }
        if let folds = prefs.chatFoldsFinishedTurns {
            defaults.set(folds, forKey: ChatFoldSettings.defaultsKey)
        }
        if let rawSurface = prefs.agentDetailSurface,
            let surface = AgentDetailSurface(rawValue: rawSurface)
        {
            detailSurface?.select(surface)
        }
        if let rawMode = prefs.agentInputMode,
            let mode = AgentInputMode(rawValue: rawMode)
        {
            inputMode?.select(mode)
        }

        var skippedLayouts = false
        var failedLayouts = false
        if let layouts = prefs.agentRowLayouts, !layouts.isEmpty {
            if console.rowLayouts.catalogLoadError != nil {
                skippedLayouts = true
            } else {
                let validChanges = layouts.reduce(into: Dictionary<Host.ID, AgentRowLayout?>()) { result, pair in
                    let normalized = pair.value.normalizedForConsole()
                    if (try? normalized.validate()) != nil {
                        result[pair.key] = normalized
                    }
                }
                if validChanges.isEmpty {
                    failedLayouts = true
                } else {
                    do {
                        try console.rowLayouts.setLayouts(validChanges)
                    } catch {
                        failedLayouts = true
                    }
                }
            }
        }

        if plan.addedLaunchPresetCount > 0 {
            console.launchPresets.applyMerged(plan.mergedLaunchPresets)
        }

        if let gitHubPrefs = prefs.gitHub {
            console.setGitHubEnabled(gitHubPrefs.isEnabled)
            console.gitHub.settings.rememberMergeDeletesBranch(gitHubPrefs.mergeDeletesBranch)
            console.gitHub.settings.setFilter(gitHubPrefs.pullRequestFilter, for: .pullRequest)
            console.gitHub.settings.setFilter(gitHubPrefs.issueFilter, for: .issue)
            if let hostID = gitHubPrefs.selectedHostID,
                hostStore.hosts.contains(where: { $0.id == hostID })
            {
                console.gitHub.settings.selectHost(hostID)
            }
        }

        if let usagePrefs = prefs.agentUsage {
            console.setUsageEnabled(usagePrefs.isEnabled)
            for (hostID, choiceDTO) in usagePrefs.hostChoices
            where hostStore.hosts.contains(where: { $0.id == hostID }) {
                console.usageSettings.setChoice(choiceDTO.hostChoice, for: [hostID])
            }
        }

        if applyNotificationRelayURL,
            let relayURL = prefs.notificationRelayURL,
            let parsed = ConfigurationPreferencesSnapshot.validatedNotificationRelayURL(relayURL),
            relaySettings.relayURL?.absoluteString != parsed.absoluteString
        {
            relaySettings.rawValue = relayURL
        }

        if let voicePrefs = prefs.voiceInput, let voiceSettings = voiceInput?.settings {
            let resolved = voiceServiceAndCustom(from: voicePrefs)
            voiceSettings.applyImportedNonSecretSettings(
                service: resolved.service,
                custom: resolved.custom,
                requestOptions: voicePrefs.requestOptions,
                keywords: voicePrefs.keywords,
                prompt: voicePrefs.prompt,
                onDeviceLanguage: voicePrefs.onDeviceLanguage)
        }

        var outcomeSettingsSections = plan.settingsSections
        if skippedLayouts || failedLayouts {
            outcomeSettingsSections.removeAll { $0 == ConfigurationMerger.agentListFieldsSectionTitle }
        }
        if !applyNotificationRelayURL {
            outcomeSettingsSections.removeAll { $0 == ConfigurationMerger.pushRelaySectionTitle }
        }

        let liveFollowUps = currentFollowUps(
            for: plan,
            hostStore: hostStore,
            overlayNetworks: skippedOverlays ? nil : overlayNetworks,
            voiceInput: voiceInput,
            rsaKeys: rsaKeys)

        return ConfigurationImportOutcome(
            addedHostCount: plan.addedHostCount,
            matchedHostCount: plan.matchedHostCount,
            addedOverlayCount: appliedOverlayCount,
            matchedOverlayCount: matchedOverlayCount,
            addedSnippetCount: appliedSnippetCount,
            matchedSnippetCount: matchedSnippetCount,
            addedLaunchPresetCount: plan.addedLaunchPresetCount,
            matchedLaunchPresetCount: plan.matchedLaunchPresetCount,
            addedUnknownHostCount: plan.addedUnknownHostEntries.count,
            settingsSections: outcomeSettingsSections,
            skippedOverlaysBecauseCatalogUnreadable: skippedOverlays,
            skippedSnippetsBecauseCatalogUnreadable: skippedSnippets,
            skippedAgentLayoutsBecauseCatalogUnreadable: skippedLayouts,
            followUpItems: liveFollowUps)
    }

    private static func voiceServiceAndCustom(
        from prefs: ConfigurationPreferencesSnapshot.VoiceInputPreferences?
    ) -> (service: VoiceInputService?, custom: VoiceInputCustomService?) {
        guard let prefs else { return (nil, nil) }
        let service = prefs.service.flatMap(VoiceInputService.init(storageValue:))
        let custom: VoiceInputCustomService?
        if prefs.customBaseURL != nil || prefs.customModel != nil {
            custom = VoiceInputCustomService(
                baseURL: prefs.customBaseURL ?? "",
                model: prefs.customModel ?? "")
        } else {
            custom = nil
        }
        return (service, custom)
    }

    static func currentFollowUps(
        for plan: ConfigurationMergePlan,
        hostStore: HostStore,
        overlayNetworks: OverlayNetworkStore?,
        voiceInput: VoiceInputSession?,
        rsaKeys: RSAKeyStore = RSAKeyStore()
    ) -> [ImportFollowUpItem] {
        let passwordHostIDs = Set(hostStore.hosts.filter {
            $0.authMethod == .password && hostStore.hasPassword(for: $0.id)
        }.map(\.id))

        let liveOverlays: [ConfigurationOverlayNetwork]
        let overlayIDsWithSecret: Set<UUID>
        let tailscaleIDsWithLogin: Set<UUID>
        if let overlayNetworks, overlayNetworks.catalogLoadError == nil {
            liveOverlays = overlayNetworks.networks.compactMap(toDTO)
            overlayIDsWithSecret = Set(overlayNetworks.networks.filter(overlayNetworks.hasSecret(for:)).map(\.id))
            tailscaleIDsWithLogin = Set(overlayNetworks.networks.filter {
                overlayNetworks.hasKnownTailscaleLogin(for: $0.id)
            }.map(\.id))
        } else {
            liveOverlays = []
            overlayIDsWithSecret = []
            tailscaleIDsWithLogin = []
        }

        let credentials = LocalCredentialState(
            passwordHostIDs: passwordHostIDs,
            hasRSAKey: rsaKeys.hasStoredKey(),
            overlayIDsWithSecret: overlayIDsWithSecret,
            tailscaleIDsWithLogin: tailscaleIDsWithLogin,
            voiceInputReady: voiceInput?.settings.isReady ?? false)

        return ConfigurationMerger.followUps(
            hosts: hostStore.hosts,
            addedHostIDs: plan.addedHostIDs,
            touchedHostIDs: plan.touchedHostIDs,
            overlays: liveOverlays,
            touchedOverlayIDs: plan.touchedOverlayIDs,
            importedVoiceInputService: plan.importedVoiceInputService,
            credentials: credentials)
    }

    // MARK: - Overlay DTO Conversion

    static func toDTO(_ network: OverlayNetwork) -> ConfigurationOverlayNetwork? {
        let settings: ConfigurationOverlayNetwork.Settings
        switch network.settings {
        case .tailscale(_, let controlURL):
            if let controlURL {
                guard let safeURL = ConfigurationOverlayNetwork.sanitizedControlURL(controlURL) else {
                    return nil
                }
                settings = .tailscale(controlURL: safeURL)
            } else {
                settings = .tailscale(controlURL: nil)
            }
        case .zerotier(let networkID, let moons, let planet):
            let moonDTOs = moons.map {
                ConfigurationOverlayNetwork.ZeroTierMoonDTO(
                    worldID: OverlayNetwork.hex($0.worldID, digits: 16),
                    seed: OverlayNetwork.hex($0.seed, digits: 10))
            }
            let safePlanet = planet.flatMap {
                (try? OverlayNetworkStore.validateZeroTierPlanet($0)) != nil ? $0 : nil
            }
            settings = .zerotier(networkID: networkID.lowercased(), moons: moonDTOs, planet: safePlanet)
        case .easytier(let networkName, let peers, _, _):
            settings = .easytier(networkName: networkName, peers: peers)
        case .easytierConfigServer(let server, _, _, let requireEncryption):
            guard let origin = OverlayNetwork.easyTierConfigServerOrigin(server) else { return nil }
            settings = .easytierConfigServer(server: origin, requireEncryption: requireEncryption)
        case .tailcat:
            settings = .tailcat
        }
        return ConfigurationOverlayNetwork(id: network.id, name: network.name, settings: settings)
    }

    static func fromDTO(
        _ dto: ConfigurationOverlayNetwork,
        existing: OverlayNetwork?
    ) -> OverlayNetwork? {
        let settings: OverlayNetwork.Settings
        switch dto.settings {
        case .tailscale(let controlURL):
            let localHostname: String
            let localControlURL: URL?
            if case .tailscale(let hostname, let existingURL)? = existing?.settings {
                localHostname = hostname
                localControlURL = existingURL
            } else {
                localHostname = OverlayNetworkDraft.defaultHostname
                localControlURL = controlURL
            }
            settings = .tailscale(hostname: localHostname, controlURL: localControlURL)

        case .zerotier(let networkID, let moonDTOs, let planet):
            guard OverlayNetwork.zeroTierNetworkID(networkID) != nil else { return nil }
            let moons: [ZeroTierMoon] = moonDTOs.compactMap { moon in
                guard let worldID = OverlayNetwork.zeroTierMoonWorldID(moon.worldID),
                    let seed = OverlayNetwork.zeroTierMoonSeed(moon.seed)
                else { return nil }
                return ZeroTierMoon(worldID: worldID, seed: seed)
            }
            let validatedPlanet = planet.flatMap {
                (try? OverlayNetworkStore.validateZeroTierPlanet($0)) != nil ? $0 : nil
            }
            settings = .zerotier(
                networkID: networkID.trimmingCharacters(in: .whitespaces).lowercased(),
                moons: moons,
                planet: validatedPlanet)

        case .easytier(let networkName, let peers):
            let validPeers = peers.filter(OverlayNetworkDraft.isValidPeer)
            guard !networkName.trimmingCharacters(in: .whitespaces).isEmpty, !validPeers.isEmpty else {
                return existing
            }
            let localHostname: String
            let localIPv4: String?
            if case .easytier(_, _, let hostname, let ipv4)? = existing?.settings {
                localHostname = hostname
                localIPv4 = ipv4
            } else {
                localHostname = OverlayNetworkDraft.defaultHostname
                localIPv4 = nil
            }
            settings = .easytier(
                networkName: networkName,
                peers: validPeers,
                hostname: localHostname,
                ipv4: localIPv4)

        case .easytierConfigServer(let server, let requireEncryption):
            let localServer: String
            let localMachineID: UUID
            let localHostname: String
            let localRequireEncryption: Bool
            if case .easytierConfigServer(let existingServer, let machineID, let hostname, let existingEncryption)? = existing?.settings {
                localServer = existingServer
                localMachineID = machineID
                localHostname = hostname
                localRequireEncryption = existingEncryption
            } else {
                guard let origin = OverlayNetwork.easyTierConfigServerOrigin(server) else {
                    return existing
                }
                localServer = origin
                localMachineID = UUID()
                localHostname = OverlayNetworkDraft.defaultHostname
                localRequireEncryption = requireEncryption
            }
            settings = .easytierConfigServer(
                server: localServer,
                machineID: localMachineID,
                hostname: localHostname,
                requireEncryption: localRequireEncryption)

        case .tailcat:
            settings = .tailcat
        }
        return OverlayNetwork(id: dto.id, name: dto.name, settings: settings)
    }
}
