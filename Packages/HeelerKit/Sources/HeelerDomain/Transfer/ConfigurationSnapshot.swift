import Foundation
import HeelerCore
import HeelerExtensionCore

/// Errors raised while encoding, decoding, or validating a `.heelerconfig` file.
package enum ConfigurationTransferError: Error, Equatable, Sendable {
    case unsupportedSchemaVersion(Int)
    case malformedData
    case fileTooLarge(limitBytes: Int)
    case unreadableCatalog

    package var message: String {
        switch self {
        case .unsupportedSchemaVersion(let version):
            String(
                localized:
                    "This configuration file uses format version \(version), which requires a newer version of Heeler."
            )
        case .malformedData:
            String(localized: "This file is not a valid Heeler configuration.")
        case .fileTooLarge(let limitBytes):
            String(
                localized:
                    "This configuration file is larger than the \(limitBytes / 1_048_576) MB limit."
            )
        case .unreadableCatalog:
            String(
                localized:
                    "The saved Host catalog cannot be read right now, so settings cannot be exported or merged."
            )
        }
    }
}

/// Non-secret configuration envelope shared by `.heelerconfig` Export/Import
/// and future per-record sync layers. Contains zero passwords, private keys,
/// certificate profile IDs, TOFU fingerprints, overlay secrets, or API keys.
package struct ConfigurationSnapshot: Codable, Equatable, Sendable {
    package static let currentSchemaVersion = 1
    package static let fileExtension = "heelerconfig"
    package static let contentTypeIdentifier = "dev.bybee.heeler.configuration"
    package static let maximumFileBytes = 8 * 1_048_576

    package var schemaVersion: Int
    package var exportedAt: Date
    package var hosts: ConfigurationHostsSnapshot
    package var overlayNetworks: [ConfigurationOverlayNetwork]
    package var snippets: [Snippet]
    package var preferences: ConfigurationPreferencesSnapshot

    package init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAt: Date = Date(),
        hosts: ConfigurationHostsSnapshot = ConfigurationHostsSnapshot(),
        overlayNetworks: [ConfigurationOverlayNetwork] = [],
        snippets: [Snippet] = [],
        preferences: ConfigurationPreferencesSnapshot = ConfigurationPreferencesSnapshot()
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.hosts = hosts
        self.overlayNetworks = overlayNetworks
        self.snippets = snippets
        self.preferences = preferences
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, exportedAt, hosts, overlayNetworks, snippets, preferences
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        guard version >= 1, version <= Self.currentSchemaVersion else {
            throw ConfigurationTransferError.unsupportedSchemaVersion(version)
        }
        schemaVersion = version
        exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt) ?? Date(timeIntervalSince1970: 0)
        hosts = try container.decodeIfPresent(ConfigurationHostsSnapshot.self, forKey: .hosts)
            ?? ConfigurationHostsSnapshot()
        let rawOverlays = try container.decodeIfPresent([JSONValue].self, forKey: .overlayNetworks) ?? []
        overlayNetworks = rawOverlays.compactMap(ConfigurationOverlayNetwork.decodeLeniently(from:))
        let rawSnippets = try container.decodeIfPresent([JSONValue].self, forKey: .snippets) ?? []
        snippets = rawSnippets.compactMap(Self.decodeSnippetLeniently(from:))
        preferences = try container.decodeIfPresent(ConfigurationPreferencesSnapshot.self, forKey: .preferences)
            ?? ConfigurationPreferencesSnapshot()
        preferences.notificationRelayURL = preferences.notificationRelayURL
            .flatMap { ConfigurationPreferencesSnapshot.validatedNotificationRelayURL($0)?.absoluteString }
    }

    private static func decodeSnippetLeniently(from raw: JSONValue) -> Snippet? {
        guard let data = try? JSONEncoder().encode(raw),
            let decoded = try? JSONDecoder().decode(Snippet.self, from: data)
        else { return nil }
        return try? Snippet.make(id: decoded.id, title: decoded.title, body: decoded.body)
    }

    package func encodeJSON(prettyPrinted: Bool = true) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if prettyPrinted {
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        }
        return try encoder.encode(self)
    }

    package static func decodeJSON(_ data: Data) throws -> ConfigurationSnapshot {
        guard data.count <= maximumFileBytes else {
            throw ConfigurationTransferError.fileTooLarge(limitBytes: maximumFileBytes)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(ConfigurationSnapshot.self, from: data)
        } catch let error as ConfigurationTransferError {
            throw error
        } catch {
            throw ConfigurationTransferError.malformedData
        }
    }
}

/// Hosts catalog slice. Known Hosts always strip `certificateProfileID`;
/// entries written by a newer build survive in `unknownEntries`.
package struct ConfigurationHostsSnapshot: Codable, Equatable, Sendable {
    package var hosts: [Host]
    package var unknownEntries: [JSONValue]
    package var sortOrder: HostSortOrder?
    package var manualOrder: [Host.ID]?

    package init(
        hosts: [Host] = [],
        unknownEntries: [JSONValue] = [],
        sortOrder: HostSortOrder? = nil,
        manualOrder: [Host.ID]? = nil
    ) {
        self.hosts = hosts.map(Self.sanitizingForTransfer)
        self.unknownEntries = unknownEntries.map(Self.sanitizingUnknownEntry)
        self.sortOrder = sortOrder
        self.manualOrder = manualOrder
    }

    private enum CodingKeys: String, CodingKey {
        case hosts, unknownEntries, sortOrder, manualOrder
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var decodedHosts: [Host] = []
        var decodedUnknown: [JSONValue] = []
        for rawUnknown in try container.decodeIfPresent([JSONValue].self, forKey: .unknownEntries) ?? [] {
            guard Self.isValidUnknownEntry(rawUnknown) else {
                throw ConfigurationTransferError.malformedData
            }
            decodedUnknown.append(Self.sanitizingUnknownEntry(rawUnknown))
        }
        let rawHosts = try container.decodeIfPresent([JSONValue].self, forKey: .hosts) ?? []
        let encoder = JSONEncoder()
        let jsonDecoder = JSONDecoder()
        for rawHost in rawHosts {
            guard let authMethodValue = rawHost["authMethod"]?.stringValue, !authMethodValue.isEmpty else {
                throw ConfigurationTransferError.malformedData
            }
            if Self.hasUnrecognizedShape(rawHost) {
                decodedUnknown.append(Self.sanitizingUnknownEntry(rawHost))
                continue
            }
            let data = try encoder.encode(rawHost)
            let host = try jsonDecoder.decode(Host.self, from: data)
            decodedHosts.append(Self.sanitizingForTransfer(host))
        }
        hosts = decodedHosts
        unknownEntries = decodedUnknown
        sortOrder = try container.decodeIfPresent(String.self, forKey: .sortOrder)
            .flatMap(HostSortOrder.init(rawValue:))
        manualOrder = try container.decodeIfPresent([Host.ID].self, forKey: .manualOrder)
    }

    /// Strips device-local `certificateProfileID` so certificate profiles stay
    /// strictly on the device that owns them.
    package static func sanitizingForTransfer(_ host: Host) -> Host {
        var sanitized = host
        if case .deviceKey = sanitized.authConfig {
            sanitized.authConfig = .deviceKey(certificateProfileID: nil)
        }
        return sanitized
    }

    package static func sanitizingUnknownEntry(_ raw: JSONValue) -> JSONValue {
        guard case .object(var fields) = raw else { return raw }
        fields.removeValue(forKey: "certificateProfileID")
        return .object(fields)
    }

    package static func hasUnrecognizedShape(_ raw: JSONValue) -> Bool {
        guard let authMethodValue = raw["authMethod"]?.stringValue else { return false }
        if Host.AuthMethod(rawValue: authMethodValue) == nil {
            return true
        }
        if let serverKind = raw["serverKind"]?.stringValue,
            ServerKind(rawValue: serverKind) == nil
        {
            return true
        }
        if let rawEndpoint = raw["herdrEndpoint"], rawEndpoint != .null,
            !isReadableEndpoint(rawEndpoint)
        {
            return true
        }
        return false
    }

    package static func isValidUnknownEntry(_ raw: JSONValue) -> Bool {
        guard let authMethodValue = raw["authMethod"]?.stringValue, !authMethodValue.isEmpty else {
            return false
        }
        return hasUnrecognizedShape(raw)
    }

    private static func isReadableEndpoint(_ rawEndpoint: JSONValue) -> Bool {
        guard let data = try? JSONEncoder().encode(rawEndpoint) else { return false }
        return (try? JSONDecoder().decode(HerdrEndpoint.self, from: data)) != nil
    }

    package static func unknownEntryID(of raw: JSONValue) -> String? {
        guard let rawID = raw["id"]?.stringValue?.trimmingCharacters(in: .whitespaces), !rawID.isEmpty else {
            return nil
        }
        return UUID(uuidString: rawID)?.uuidString.lowercased() ?? rawID.lowercased()
    }
}

/// Shared, non-secret Overlay Network fields. Per-device fields (`hostname`,
/// static EasyTier `ipv4`, EasyTier config-server `machineID`), Keychain
/// secrets, and `knownTailscaleLogins` are deliberately excluded.
package struct ConfigurationOverlayNetwork: Identifiable, Codable, Equatable, Sendable {
    package static let maxZeroTierPlanetBytes = 16_384

    package enum Kind: String, Codable, Sendable {
        case tailscale
        case zerotier
        case easytier
        case tailcat
    }

    package enum EasyTierSource: String, Codable, Sendable {
        case manual
        case configServer
    }

    package struct ZeroTierMoonDTO: Codable, Hashable, Sendable {
        package let worldID: String
        package let seed: String

        package init(worldID: String, seed: String) {
            self.worldID = worldID.trimmingCharacters(in: .whitespaces).lowercased()
            self.seed = seed.trimmingCharacters(in: .whitespaces).lowercased()
        }
    }

    package enum Settings: Equatable, Sendable {
        case tailscale(controlURL: URL?)
        case zerotier(networkID: String, moons: [ZeroTierMoonDTO] = [], planet: Data? = nil)
        case easytier(networkName: String, peers: [String])
        case easytierConfigServer(server: String, requireEncryption: Bool = true)
        case tailcat

        package var kind: Kind {
            switch self {
            case .tailscale: .tailscale
            case .zerotier: .zerotier
            case .easytier, .easytierConfigServer: .easytier
            case .tailcat: .tailcat
            }
        }

        /// Coarse compatibility tag so matching never merges manual EasyTier
        /// with a config-server EasyTier entry.
        package var compatibilityKey: String {
            switch self {
            case .tailscale: "tailscale"
            case .zerotier: "zerotier"
            case .easytier: "easytier.manual"
            case .easytierConfigServer: "easytier.configServer"
            case .tailcat: "tailcat"
            }
        }

        /// Natural identity across devices that created the same overlay
        /// separately with different UUIDs. Tailcat tunnels have no shared
        /// non-secret identifier, so they match by UUID only.
        package var naturalKey: String? {
            switch self {
            case .tailscale(let controlURL):
                return "tailscale:\(ConfigurationOverlayNetwork.normalizedOriginURL(controlURL) ?? "default")"
            case .zerotier(let networkID, _, _):
                let trimmed = networkID.trimmingCharacters(in: .whitespaces).lowercased()
                return trimmed.isEmpty ? nil : "zerotier:\(trimmed)"
            case .easytier(let networkName, _):
                let trimmed = networkName.trimmingCharacters(in: .whitespaces).lowercased()
                return trimmed.isEmpty ? nil : "easytier:\(trimmed)"
            case .easytierConfigServer(let server, _):
                guard let origin = ConfigurationOverlayNetwork.normalizedServerOrigin(server) else {
                    return nil
                }
                return "easytier-config:\(origin)"
            case .tailcat:
                return nil
            }
        }
    }

    package let id: UUID
    package var name: String
    package var settings: Settings

    package var kind: Kind { settings.kind }

    package var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { return trimmed }
        switch kind {
        case .tailscale: return "Tailscale"
        case .zerotier: return "ZeroTier"
        case .easytier: return "EasyTier"
        case .tailcat: return "tailcat"
        }
    }

    package init(id: UUID, name: String, settings: Settings) {
        self.id = id
        self.name = name
        switch settings {
        case .tailscale(let controlURL):
            self.settings = .tailscale(controlURL: controlURL.flatMap(Self.sanitizedControlURL))
        case .zerotier(let networkID, let moons, let planet):
            let boundedPlanet = planet.flatMap { (1...Self.maxZeroTierPlanetBytes).contains($0.count) ? $0 : nil }
            self.settings = .zerotier(
                networkID: networkID.trimmingCharacters(in: .whitespaces).lowercased(),
                moons: moons,
                planet: boundedPlanet)
        case .easytierConfigServer(let server, let requireEncryption):
            self.settings = .easytierConfigServer(
                server: Self.normalizedServerOrigin(server) ?? server.trimmingCharacters(in: .whitespaces),
                requireEncryption: requireEncryption)
        default:
            self.settings = settings
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, source
        case controlURL, networkID, moons, planet, networkName, peers, server, requireEncryption
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        let kindValue = try container.decode(String.self, forKey: .kind)
        guard let kind = Kind(rawValue: kindValue) else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind, in: container, debugDescription: "Unknown overlay kind")
        }
        switch kind {
        case .tailscale:
            if let rawURL = try container.decodeIfPresent(URL.self, forKey: .controlURL) {
                guard let safeURL = Self.sanitizedControlURL(rawURL) else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .controlURL, in: container, debugDescription: "Invalid Tailscale control URL")
                }
                settings = .tailscale(controlURL: safeURL)
            } else {
                settings = .tailscale(controlURL: nil)
            }
        case .zerotier:
            let networkID = try container.decode(String.self, forKey: .networkID)
                .trimmingCharacters(in: .whitespaces).lowercased()
            guard Self.isValidZeroTierNetworkID(networkID) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .networkID, in: container, debugDescription: "Invalid ZeroTier network ID")
            }
            let moons = try container.decodeIfPresent([ZeroTierMoonDTO].self, forKey: .moons) ?? []
            let rawPlanet = try container.decodeIfPresent(Data.self, forKey: .planet)
            let boundedPlanet = rawPlanet.flatMap { (1...Self.maxZeroTierPlanetBytes).contains($0.count) ? $0 : nil }
            settings = .zerotier(networkID: networkID, moons: moons, planet: boundedPlanet)
        case .easytier:
            let sourceValue = try container.decodeIfPresent(String.self, forKey: .source)
            let source = sourceValue.map(EasyTierSource.init(rawValue:)) ?? .manual
            switch source {
            case .manual:
                let networkName = try container.decode(String.self, forKey: .networkName)
                guard !networkName.trimmingCharacters(in: .whitespaces).isEmpty else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .networkName, in: container, debugDescription: "Empty EasyTier network name")
                }
                let rawPeers = try container.decodeIfPresent([String].self, forKey: .peers) ?? []
                let validPeers = rawPeers.filter(Self.isValidEasyTierPeer)
                guard !validPeers.isEmpty else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .peers, in: container, debugDescription: "EasyTier network has no valid peers")
                }
                settings = .easytier(networkName: networkName, peers: validPeers)
            case .configServer:
                let rawServer = try container.decode(String.self, forKey: .server)
                guard let origin = Self.normalizedServerOrigin(rawServer) else {
                    throw DecodingError.dataCorruptedError(
                        forKey: .server, in: container, debugDescription: "Invalid config server origin")
                }
                settings = .easytierConfigServer(
                    server: origin,
                    requireEncryption: try container.decodeIfPresent(Bool.self, forKey: .requireEncryption) ?? true)
            case nil:
                throw DecodingError.dataCorruptedError(
                    forKey: .source, in: container, debugDescription: "Unknown EasyTier source")
            }
        case .tailcat:
            settings = .tailcat
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(kind.rawValue, forKey: .kind)
        switch settings {
        case .tailscale(let controlURL):
            try container.encodeIfPresent(controlURL, forKey: .controlURL)
        case .zerotier(let networkID, let moons, let planet):
            try container.encode(networkID, forKey: .networkID)
            if !moons.isEmpty {
                try container.encode(moons, forKey: .moons)
            }
            try container.encodeIfPresent(planet, forKey: .planet)
        case .easytier(let networkName, let peers):
            try container.encode(networkName, forKey: .networkName)
            try container.encode(peers, forKey: .peers)
        case .easytierConfigServer(let server, let requireEncryption):
            try container.encode(EasyTierSource.configServer.rawValue, forKey: .source)
            try container.encode(Self.normalizedServerOrigin(server) ?? server, forKey: .server)
            try container.encode(requireEncryption, forKey: .requireEncryption)
        case .tailcat:
            break
        }
    }

    package static func decodeLeniently(from raw: JSONValue) -> ConfigurationOverlayNetwork? {
        guard let data = try? JSONEncoder().encode(raw) else { return nil }
        return try? JSONDecoder().decode(ConfigurationOverlayNetwork.self, from: data)
    }

    package static func normalizedServerOrigin(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            !trimmed.unicodeScalars.contains(where: { $0.properties.isWhitespace || $0.value < 0x20 || $0.value == 0x7F }),
            let components = URLComponents(string: trimmed),
            let scheme = components.scheme?.lowercased(),
            let host = components.host?.lowercased(),
            !host.isEmpty,
            components.user == nil,
            components.password == nil,
            components.query == nil,
            components.fragment == nil
        else { return nil }
        let portSuffix: String
        switch scheme {
        case "udp", "tcp":
            guard let port = components.port, (1...65535).contains(port) else { return nil }
            portSuffix = ":\(port)"
        case "ws", "wss":
            if let port = components.port {
                guard (1...65535).contains(port) else { return nil }
                let defaultPort = scheme == "wss" ? 443 : 80
                portSuffix = port == defaultPort ? "" : ":\(port)"
            } else {
                portSuffix = ""
            }
        default:
            return nil
        }
        let bracketedHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(scheme)://\(bracketedHost)\(portSuffix)"
    }

    package static func isValidZeroTierNetworkID(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.count == 16 && trimmed.allSatisfy(\.isHexDigit)
    }

    package static func isValidEasyTierPeer(_ peer: String) -> Bool {
        guard
            let components = URLComponents(string: peer),
            let scheme = components.scheme?.lowercased(),
            scheme == "tcp" || scheme == "udp",
            let host = components.host, !host.isEmpty,
            let port = components.port, (1...65535).contains(port)
        else { return false }
        return true
    }

    package static func sanitizedControlURL(_ url: URL) -> URL? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let scheme = components.scheme?.lowercased(), scheme == "https",
            let host = components.host, !host.isEmpty,
            components.user == nil, components.password == nil
        else { return nil }
        return url
    }

    private static func normalizedOriginURL(_ url: URL?) -> String? {
        guard let url,
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            let scheme = components.scheme?.lowercased(),
            scheme == "https",
            let host = components.host?.lowercased(),
            !host.isEmpty,
            components.user == nil,
            components.password == nil
        else { return nil }
        if components.port == 443 { components.port = nil }
        components.scheme = scheme
        components.host = host
        components.query = nil
        components.fragment = nil
        var path = components.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        components.path = path == "/" ? "" : path
        return components.string?.lowercased()
    }
}

/// Non-secret user preferences. Excludes device-scoped sizing/layout values
/// (`TerminalZoomSettings`, `chat.text-size-offset`, `EdgeDockSettings`),
/// Voice Input API keys/consents/microphone choice, push/notification state,
/// seen marks, caches, `WhatsNewStore`, and window state.
package struct ConfigurationPreferencesSnapshot: Codable, Equatable, Sendable {
    package struct GitHubPreferences: Codable, Equatable, Sendable {
        package var isEnabled: Bool
        package var selectedHostID: Host.ID?
        package var mergeDeletesBranch: Bool
        package var pullRequestFilter: GitHubListFilter
        package var issueFilter: GitHubListFilter

        package init(
            isEnabled: Bool,
            selectedHostID: Host.ID? = nil,
            mergeDeletesBranch: Bool = true,
            pullRequestFilter: GitHubListFilter = GitHubListFilter(),
            issueFilter: GitHubListFilter = GitHubListFilter()
        ) {
            self.isEnabled = isEnabled
            self.selectedHostID = selectedHostID
            self.mergeDeletesBranch = mergeDeletesBranch
            self.pullRequestFilter = pullRequestFilter
            self.issueFilter = issueFilter
        }
    }

    package struct UsageHostChoiceDTO: Codable, Equatable, Sendable {
        package var readsUsage: Bool
        package var claudeLimits: Bool
        package var codexLimits: Bool
        package var agyLimits: Bool

        package init(_ choice: AgentUsageHostChoice) {
            readsUsage = choice.readsUsage
            claudeLimits = choice.limits.claude
            codexLimits = choice.limits.codex
            agyLimits = choice.limits.agy
        }

        package init(
            readsUsage: Bool = true,
            claudeLimits: Bool = false,
            codexLimits: Bool = true,
            agyLimits: Bool = true
        ) {
            self.readsUsage = readsUsage
            self.claudeLimits = claudeLimits
            self.codexLimits = codexLimits
            self.agyLimits = agyLimits
        }

        package var hostChoice: AgentUsageHostChoice {
            AgentUsageHostChoice(
                readsUsage: readsUsage,
                limits: AgentUsageLimitsChoice(
                    claude: claudeLimits, codex: codexLimits, agy: agyLimits))
        }
    }

    package struct AgentUsagePreferences: Codable, Equatable, Sendable {
        package var isEnabled: Bool
        package var hostChoices: [Host.ID: UsageHostChoiceDTO]

        package init(isEnabled: Bool, hostChoices: [Host.ID: UsageHostChoiceDTO] = [:]) {
            self.isEnabled = isEnabled
            self.hostChoices = hostChoices
        }
    }

    /// Non-secret Voice Input preferences only. Never holds API keys,
    /// recording consents, or `alwaysUsesBuiltInMicrophone`.
    package struct VoiceInputPreferences: Codable, Equatable, Sendable {
        package var service: String?
        package var customBaseURL: String?
        package var customModel: String?
        package var requestOptions: [String: VoiceInputRequestOptions]?
        package var keywords: [String]?
        package var prompt: String?
        package var onDeviceLanguage: String?

        package init(
            service: String? = nil,
            customBaseURL: String? = nil,
            customModel: String? = nil,
            requestOptions: [String: VoiceInputRequestOptions]? = nil,
            keywords: [String]? = nil,
            prompt: String? = nil,
            onDeviceLanguage: String? = nil
        ) {
            self.service = service
            self.customBaseURL = customBaseURL
            self.customModel = customModel
            self.requestOptions = requestOptions
            self.keywords = keywords
            self.prompt = prompt
            self.onDeviceLanguage = onDeviceLanguage
        }

        private enum CodingKeys: String, CodingKey {
            case service, customBaseURL, customModel, requestOptions, keywords, prompt, onDeviceLanguage
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            service = try container.decodeIfPresent(String.self, forKey: .service)
            customBaseURL = try container.decodeIfPresent(String.self, forKey: .customBaseURL)
            customModel = try container.decodeIfPresent(String.self, forKey: .customModel)
            let rawOptions = try container.decodeIfPresent([String: VoiceInputRequestOptions].self, forKey: .requestOptions)
            let validOptions = rawOptions.map(VoiceInputRequestOptions.validatedEntries)
            requestOptions = validOptions.flatMap { $0.isEmpty ? nil : $0 }
            keywords = try container.decodeIfPresent([String].self, forKey: .keywords)
            prompt = try container.decodeIfPresent(String.self, forKey: .prompt)
            onDeviceLanguage = try container.decodeIfPresent(String.self, forKey: .onDeviceLanguage)
        }
    }

    package var appAppearance: String?
    package var terminalThemeLight: String?
    package var terminalThemeDark: String?
    package var terminalFont: String?
    package var chatFont: String?
    package var chatFoldsFinishedTurns: Bool?
    package var agentRowLayouts: [Host.ID: AgentRowLayout]?
    package var agentDetailSurface: String?
    package var agentInputMode: String?
    package var launchPresets: [LaunchPreset]?
    package var gitHub: GitHubPreferences?
    package var agentUsage: AgentUsagePreferences?
    package var notificationRelayURL: String?
    package var voiceInput: VoiceInputPreferences?

    package static func validatedNotificationRelayURL(_ raw: String) -> URL? {
        guard let url = NotificationRelaySettings.validate(raw),
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
            components.user == nil,
            components.password == nil
        else { return nil }
        return url
    }

    package init(
        appAppearance: String? = nil,
        terminalThemeLight: String? = nil,
        terminalThemeDark: String? = nil,
        terminalFont: String? = nil,
        chatFont: String? = nil,
        chatFoldsFinishedTurns: Bool? = nil,
        agentRowLayouts: [Host.ID: AgentRowLayout]? = nil,
        agentDetailSurface: String? = nil,
        agentInputMode: String? = nil,
        launchPresets: [LaunchPreset]? = nil,
        gitHub: GitHubPreferences? = nil,
        agentUsage: AgentUsagePreferences? = nil,
        notificationRelayURL: String? = nil,
        voiceInput: VoiceInputPreferences? = nil
    ) {
        self.appAppearance = appAppearance
        self.terminalThemeLight = terminalThemeLight
        self.terminalThemeDark = terminalThemeDark
        self.terminalFont = terminalFont
        self.chatFont = chatFont
        self.chatFoldsFinishedTurns = chatFoldsFinishedTurns
        self.agentRowLayouts = agentRowLayouts
        self.agentDetailSurface = agentDetailSurface
        self.agentInputMode = agentInputMode
        self.launchPresets = launchPresets
        self.gitHub = gitHub
        self.agentUsage = agentUsage
        self.notificationRelayURL = notificationRelayURL
            .flatMap { Self.validatedNotificationRelayURL($0)?.absoluteString }
        self.voiceInput = voiceInput
    }
}
