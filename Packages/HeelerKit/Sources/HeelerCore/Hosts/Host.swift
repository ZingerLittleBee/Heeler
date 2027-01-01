import Foundation

/// One way to reach a Host (ADR 0022): the address to dial, and optionally a
/// Jump Host in front of it and an Overlay Network carrying the first hop. A
/// Host lists one or more; the Console races them and keeps whichever reaches
/// the Host first, so a Host can be dialled on its LAN address at home and
/// through an Overlay Network or Jump Host elsewhere without any rule saying
/// which applies where.
package struct HostRoute: Identifiable, Codable, Hashable, Sendable {
    package struct JumpHost: Hashable, Sendable {
        package let address: String
        package var port: Int
        package var username: String

        package init?(
            address: String,
            port: Int = 22,
            username: String = ""
        ) {
            guard !address.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            self.address = address
            self.port = port
            self.username = username
        }
    }

    package let id: UUID
    package var address: String
    package var port: Int
    package var jumpHost: JumpHost?
    package var overlayNetworkID: UUID?
    package var isOff = false

    private enum CodingKeys: String, CodingKey {
        case id, address, port, jumpAddress, jumpPort, jumpUsername, overlayNetworkID, isOff
    }

    package init(
        id: UUID = UUID(),
        address: String,
        port: Int = 22,
        jumpHost: JumpHost?,
        overlayNetworkID: UUID? = nil
    ) {
        self.id = id
        self.address = address
        self.port = port
        self.jumpHost = jumpHost
        self.overlayNetworkID = overlayNetworkID
    }

    package init(
        id: UUID = UUID(),
        address: String,
        port: Int = 22,
        jumpAddress: String = "",
        jumpPort: Int = 22,
        jumpUsername: String = "",
        overlayNetworkID: UUID? = nil
    ) {
        self.init(
            id: id,
            address: address,
            port: port,
            jumpHost: JumpHost(address: jumpAddress, port: jumpPort, username: jumpUsername),
            overlayNetworkID: overlayNetworkID
        )
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        address = try container.decode(String.self, forKey: .address)
        port = try container.decode(Int.self, forKey: .port)
        let rawJumpAddress = try container.decodeIfPresent(String.self, forKey: .jumpAddress) ?? ""
        let rawJumpPort = try container.decodeIfPresent(Int.self, forKey: .jumpPort) ?? 22
        let rawJumpUsername = try container.decodeIfPresent(String.self, forKey: .jumpUsername) ?? ""
        jumpHost = JumpHost(address: rawJumpAddress, port: rawJumpPort, username: rawJumpUsername)
        overlayNetworkID = try container.decodeIfPresent(UUID.self, forKey: .overlayNetworkID)
        isOff = try container.decodeIfPresent(Bool.self, forKey: .isOff) ?? false
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(address, forKey: .address)
        try container.encode(port, forKey: .port)
        try container.encode(jumpHost?.address ?? "", forKey: .jumpAddress)
        try container.encode(jumpHost?.port ?? 22, forKey: .jumpPort)
        try container.encode(jumpHost?.username ?? "", forKey: .jumpUsername)
        try container.encodeIfPresent(overlayNetworkID, forKey: .overlayNetworkID)
        if isOff { try container.encode(true, forKey: .isOff) }
    }

    package var jumpAddress: String {
        get { jumpHost?.address ?? "" }
        set {
            jumpHost = JumpHost(
                address: newValue,
                port: jumpHost?.port ?? 22,
                username: jumpHost?.username ?? ""
            )
        }
    }

    package var jumpPort: Int {
        get { jumpHost?.port ?? 22 }
        set { jumpHost?.port = newValue }
    }

    package var jumpUsername: String {
        get { jumpHost?.username ?? "" }
        set { jumpHost?.username = newValue }
    }

    package var usesJumpHost: Bool {
        jumpHost != nil
    }

    package var isDirect: Bool {
        jumpHost == nil && overlayNetworkID == nil
    }

    package var firstHopAddress: String {
        jumpHost?.address ?? address
    }

    package var endpointDescription: String {
        port == 22 ? address : "\(address):\(port)"
    }
}

/// Which server a Host's Agents live in (ADR 0031). A Host keeps its kind once
/// confirmed: neither a connection nor an edit switches it.
package enum ServerKind: String, Codable, Hashable, Sendable {
    case herdrTUI
    case herdrCore
    /// A tmux server the user runs, named by its socket (ADR 0044).
    case tmux
    /// A Rex server already running on a macOS or Linux Host, found by its
    /// socket (ADR 0049).
    case rex
    /// Added by hand and waiting for the user to confirm one of the others. It
    /// stays in the shared catalog, and only its Host detail ever dials it.
    case unconfirmed

    package var isConfirmed: Bool { self != .unconfirmed }

    package var hasHostIntegrations: Bool {
        switch self {
        case .herdrTUI, .herdrCore, .tmux, .rex: true
        case .unconfirmed: false
        }
    }

    package func isValidSessionName(_ value: String) -> Bool {
        sessionNameRefusal(value) == nil
    }

    /// Why this kind's server would refuse `value`, in words for the user. An
    /// unconfirmed Host answers to no rule yet: confirming asks this again. A
    /// Rex Host names no session: its server is the one on its socket, and
    /// what it holds is listed, never typed.
    package func sessionNameRefusal(_ value: String) -> String? {
        switch self {
        case .herdrTUI:
            let name = value.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, !HerdrSessionName.isValid(name) else { return nil }
            return String(localized: "Herdr refuses the session name \"\(name)\". Its names use letters, digits, \".\", \"_\" and \"-\", up to \(HerdrSessionName.maximumUTF8Length) bytes.")
        case .herdrCore:
            return HerdrCoreSessionName.refusal(value)
        case .tmux:
            return TmuxSocketName.refusal(value)
        case .rex, .unconfirmed:
            return nil
        }
    }

    /// `value` as this kind stores it. A Rex Host stores none.
    package func storedSessionName(_ value: String) -> String {
        switch self {
        case .herdrCore: HerdrCoreSessionName.normalized(value)
        case .tmux: TmuxSocketName.normalized(value)
        case .rex: ""
        case .herdrTUI, .unconfirmed: value.trimmingCharacters(in: .whitespaces)
        }
    }

    package var displayName: String {
        switch self {
        case .herdrTUI: String(localized: "Herdr TUI")
        case .herdrCore: "Herdr Core"
        case .tmux: "Tmux"
        case .rex: "Rex"
        case .unconfirmed: String(localized: "Not confirmed")
        }
    }

    /// Short backend identifier rendered by the `backend` Agent List Field.
    package var agentBackend: AgentBackend? {
        switch self {
        case .herdrCore: .core
        case .herdrTUI: .tui
        case .tmux: .tmux
        case .rex: .rex
        case .unconfirmed: nil
        }
    }
}

/// A user-added Host (CONTEXT.md): who the machine is, how to authenticate,
/// which herdr session to reach, and the Routes it can be reached on. Never
/// carries a secret — the password lives in the Keychain keyed by `id`, and
/// private keys live in `DeviceKeyStore` or `RSAKeyStore`.
package struct Host: Identifiable, Codable, Hashable, Sendable {
    package enum AuthMethod: String, Codable, Sendable {
        case deviceKey
        case rsaKey
        case password
    }

    package enum AuthConfig: Hashable, Sendable {
        case deviceKey(certificateProfileID: String? = nil)
        case rsaKey
        case password

        package init(method: AuthMethod, certificateProfileID: String? = nil) {
            switch method {
            case .deviceKey:
                let normalized = certificateProfileID?.isEmpty == false ? certificateProfileID : nil
                self = .deviceKey(certificateProfileID: normalized)
            case .rsaKey:
                self = .rsaKey
            case .password:
                self = .password
            }
        }

        package var method: AuthMethod {
            switch self {
            case .deviceKey: .deviceKey
            case .rsaKey: .rsaKey
            case .password: .password
            }
        }

        package var certificateProfileID: String? {
            switch self {
            case .deviceKey(let profileID): profileID
            case .rsaKey, .password: nil
            }
        }
    }

    package enum ServerConfig: Hashable, Sendable {
        case herdrTUI(sessionName: String = "", endpoint: HerdrEndpoint? = nil)
        case herdrCore(sessionName: String = "")
        case tmux(socketName: String = "", paths: TmuxPaths? = nil)
        case rex(socket: RexSocket? = nil)
        case rexEndpoint(scheme: RexEndpoint.Scheme)
        case unconfirmed(sessionName: String = "")

        package init(
            kind: ServerKind,
            sessionName: String = "",
            herdrEndpoint: HerdrEndpoint? = nil,
            tmuxPaths: TmuxPaths? = nil,
            rexSocket: RexSocket? = nil
        ) {
            if let herdrEndpoint {
                self = .herdrTUI(sessionName: sessionName, endpoint: herdrEndpoint)
                return
            }
            switch kind {
            case .herdrTUI:
                self = .herdrTUI(sessionName: sessionName, endpoint: nil)
            case .herdrCore:
                self = .herdrCore(sessionName: sessionName)
            case .tmux:
                self = .tmux(socketName: sessionName, paths: tmuxPaths)
            case .rex:
                self = .rex(socket: rexSocket)
            case .unconfirmed:
                self = .unconfirmed(sessionName: sessionName)
            }
        }

        package var kind: ServerKind {
            switch self {
            case .herdrTUI: .herdrTUI
            case .herdrCore: .herdrCore
            case .tmux: .tmux
            case .rex, .rexEndpoint: .rex
            case .unconfirmed: .unconfirmed
            }
        }

        package var sessionName: String {
            switch self {
            case .herdrTUI(let name, _), .herdrCore(let name), .tmux(let name, _), .unconfirmed(let name):
                name
            case .rex, .rexEndpoint:
                ""
            }
        }

        package var herdrEndpoint: HerdrEndpoint? {
            switch self {
            case .herdrTUI(_, let endpoint): endpoint
            case .herdrCore, .tmux, .rex, .rexEndpoint, .unconfirmed: nil
            }
        }

        package var tmuxPaths: TmuxPaths? {
            switch self {
            case .tmux(_, let paths): paths
            case .herdrTUI, .herdrCore, .rex, .rexEndpoint, .unconfirmed: nil
            }
        }

        package var rexSocket: RexSocket? {
            switch self {
            case .rex(let socket): socket
            case .herdrTUI, .herdrCore, .tmux, .rexEndpoint, .unconfirmed: nil
            }
        }
    }

    package let id: UUID
    package var name: String
    package var icon: HostIcon
    package var username: String
    package var authConfig: AuthConfig
    package var serverConfig: ServerConfig
    package var routes: [HostRoute]
    package var serverLabel: String?
    package var sharedHostName: String?
    package var isHostOff = false
    package var isServerOff = false

    package var isOff: Bool { isHostOff || isServerOff }

    package var routesInUse: [HostRoute] {
        let on = routes.filter { !$0.isOff }
        return on.isEmpty ? routes : on
    }

    package var authMethod: AuthMethod {
        get { authConfig.method }
        set {
            authConfig = AuthConfig(
                method: newValue,
                certificateProfileID: newValue == .deviceKey ? authConfig.certificateProfileID : nil
            )
        }
    }

    package var certificateProfileID: String? {
        get { authConfig.certificateProfileID }
        set {
            guard case .deviceKey = authConfig else { return }
            let normalized = newValue?.isEmpty == false ? newValue : nil
            authConfig = .deviceKey(certificateProfileID: normalized)
        }
    }

    package var serverKind: ServerKind {
        get { serverConfig.kind }
        set {
            guard newValue != serverConfig.kind else { return }
            serverConfig = ServerConfig(
                kind: newValue,
                sessionName: serverConfig.sessionName,
                herdrEndpoint: newValue == .herdrTUI ? serverConfig.herdrEndpoint : nil,
                tmuxPaths: newValue == .tmux ? serverConfig.tmuxPaths : nil,
                rexSocket: newValue == .rex ? serverConfig.rexSocket : nil
            )
        }
    }

    package var sessionName: String {
        get { serverConfig.sessionName }
        set {
            switch serverConfig {
            case .herdrTUI(_, let endpoint):
                serverConfig = .herdrTUI(sessionName: newValue, endpoint: endpoint)
            case .herdrCore:
                serverConfig = .herdrCore(sessionName: newValue)
            case .tmux(_, let paths):
                serverConfig = .tmux(socketName: newValue, paths: paths)
            case .rex, .rexEndpoint:
                break
            case .unconfirmed:
                serverConfig = .unconfirmed(sessionName: newValue)
            }
        }
    }

    package var herdrEndpoint: HerdrEndpoint? {
        get { serverConfig.herdrEndpoint }
        set {
            if let newValue {
                serverConfig = .herdrTUI(sessionName: serverConfig.sessionName, endpoint: newValue)
            } else if case .herdrTUI(let name, _) = serverConfig {
                serverConfig = .herdrTUI(sessionName: name, endpoint: nil)
            }
        }
    }

    package var tmuxPaths: TmuxPaths? {
        get { serverConfig.tmuxPaths }
        set {
            guard case .tmux(let socketName, _) = serverConfig else { return }
            serverConfig = .tmux(socketName: socketName, paths: newValue)
        }
    }

    package var rexSocket: RexSocket? {
        get { serverConfig.rexSocket }
        set {
            guard case .rex = serverConfig else { return }
            serverConfig = .rex(socket: newValue)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case herdrEndpoint
        case id, name, icon, username, authMethod, certificateProfileID, serverKind, sessionName
        case unconfirmedSessionName
        case tmuxPaths
        case rexSocket
        case rexEndpointScheme
        case routes
        case isHostOff, isServerOff
        case address, port, jumpAddress, jumpPort, jumpUsername
        case overlayNetworkID
    }

    package init(
        id: UUID = UUID(),
        name: String = "",
        icon: HostIcon = .server,
        username: String,
        authConfig: AuthConfig,
        serverConfig: ServerConfig,
        routes: [HostRoute]
    ) {
        precondition(!routes.isEmpty, "A Host needs at least one route")
        self.id = id
        self.name = name
        self.icon = icon
        self.username = username
        self.authConfig = authConfig
        self.serverConfig = serverConfig
        self.routes = routes
    }

    package init(
        id: UUID = UUID(),
        name: String = "",
        icon: HostIcon = .server,
        username: String,
        authMethod: AuthMethod = .deviceKey,
        certificateProfileID: String? = nil,
        serverKind: ServerKind = .herdrTUI,
        sessionName: String = "",
        herdrEndpoint: HerdrEndpoint? = nil,
        tmuxPaths: TmuxPaths? = nil,
        rexSocket: RexSocket? = nil,
        routes: [HostRoute]
    ) {
        self.init(
            id: id,
            name: name,
            icon: icon,
            username: username,
            authConfig: AuthConfig(method: authMethod, certificateProfileID: certificateProfileID),
            serverConfig: ServerConfig(
                kind: serverKind,
                sessionName: sessionName,
                herdrEndpoint: herdrEndpoint,
                tmuxPaths: tmuxPaths,
                rexSocket: rexSocket
            ),
            routes: routes
        )
    }

    package init(
        id: UUID = UUID(),
        name: String = "",
        address: String,
        port: Int = 22,
        username: String,
        authMethod: AuthMethod = .deviceKey,
        certificateProfileID: String? = nil,
        serverKind: ServerKind = .herdrTUI,
        sessionName: String = "",
        jumpAddress: String = "",
        jumpPort: Int = 22,
        jumpUsername: String = "",
        herdrEndpoint: HerdrEndpoint? = nil,
        tmuxPaths: TmuxPaths? = nil,
        rexSocket: RexSocket? = nil,
        overlayNetworkID: UUID? = nil
    ) {
        self.init(
            id: id,
            name: name,
            username: username,
            authMethod: authMethod,
            certificateProfileID: certificateProfileID,
            serverKind: serverKind,
            sessionName: sessionName,
            herdrEndpoint: herdrEndpoint,
            tmuxPaths: tmuxPaths,
            rexSocket: rexSocket,
            routes: [
                HostRoute(
                    id: id,
                    address: address,
                    port: port,
                    jumpAddress: jumpAddress,
                    jumpPort: jumpPort,
                    jumpUsername: jumpUsername,
                    overlayNetworkID: overlayNetworkID)
            ])
    }

    package init(
        id: UUID = UUID(), name: String = "", icon: HostIcon = .server, rexEndpoint endpoint: RexEndpoint,
        overlayNetworkID: UUID? = nil
    ) {
        self.init(
            id: id,
            name: name,
            icon: icon,
            username: "",
            authConfig: .deviceKey(),
            serverConfig: .rexEndpoint(scheme: endpoint.scheme),
            routes: [
                HostRoute(
                    id: id, address: endpoint.host, port: endpoint.port, overlayNetworkID: overlayNetworkID)
            ])
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        isHostOff = (try? container.decodeIfPresent(Bool.self, forKey: .isHostOff)) ?? false
        isServerOff = (try? container.decodeIfPresent(Bool.self, forKey: .isServerOff)) ?? false
        let decodedIcon = (try? container.decodeIfPresent(String.self, forKey: .icon)) ?? nil
        icon = decodedIcon.flatMap(HostIcon.init(rawValue:)) ?? .server
        username = try container.decode(String.self, forKey: .username)
        let authMethodValue = try container.decode(String.self, forKey: .authMethod)
        guard let decodedAuthMethod = AuthMethod(rawValue: authMethodValue) else {
            throw DecodingError.dataCorruptedError(
                forKey: .authMethod,
                in: container,
                debugDescription: "Unknown authentication method: \(authMethodValue)")
        }
        let decodedCertProfileID = try container.decodeIfPresent(String.self, forKey: .certificateProfileID)
        authConfig = AuthConfig(method: decodedAuthMethod, certificateProfileID: decodedCertProfileID)
        let decodedKind = try container.decodeIfPresent(ServerKind.self, forKey: .serverKind)
        var decodedSessionName = try container.decodeIfPresent(String.self, forKey: .sessionName) ?? ""
        let decodedEndpoint = try container.decodeIfPresent(HerdrEndpoint.self, forKey: .herdrEndpoint)
        let effectiveKind: ServerKind = decodedEndpoint == nil ? decodedKind ?? .herdrTUI : .herdrTUI
        let decodedTmuxPaths =
            effectiveKind == .tmux
            ? (try? container.decodeIfPresent(TmuxPaths.self, forKey: .tmuxPaths)) ?? nil : nil
        let decodedRexSocket =
            effectiveKind == .rex
            ? (try? container.decodeIfPresent(RexSocket.self, forKey: .rexSocket)) ?? nil : nil
        if effectiveKind == .unconfirmed,
            let unconfirmedName = try container.decodeIfPresent(String.self, forKey: .unconfirmedSessionName)
        {
            decodedSessionName = unconfirmedName
        }
        if effectiveKind == .rex,
            let scheme = try container.decodeIfPresent(String.self, forKey: .rexEndpointScheme)
        {
            serverConfig = .rexEndpoint(scheme: RexEndpoint.Scheme(rawValue: scheme) ?? .https)
        } else {
            serverConfig = ServerConfig(
                kind: effectiveKind,
                sessionName: decodedSessionName,
                herdrEndpoint: decodedEndpoint,
                tmuxPaths: decodedTmuxPaths,
                rexSocket: decodedRexSocket
            )
        }
        if let decodedRoutes = try container.decodeIfPresent([HostRoute].self, forKey: .routes),
           !decodedRoutes.isEmpty
        {
            routes = decodedRoutes
        } else {
            routes = [
                HostRoute(
                    id: id,
                    address: try container.decode(String.self, forKey: .address),
                    port: try container.decode(Int.self, forKey: .port),
                    jumpAddress: try container.decodeIfPresent(String.self, forKey: .jumpAddress) ?? "",
                    jumpPort: try container.decodeIfPresent(Int.self, forKey: .jumpPort) ?? 22,
                    jumpUsername: try container.decodeIfPresent(String.self, forKey: .jumpUsername) ?? "",
                    overlayNetworkID: try container.decodeIfPresent(UUID.self, forKey: .overlayNetworkID))
            ]
        }

        guard effectiveKind.isValidSessionName(decodedSessionName) else {
            throw DecodingError.dataCorruptedError(
                forKey: .sessionName, in: container,
                debugDescription: "Invalid session name for this Server Kind")
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if isHostOff { try container.encode(true, forKey: .isHostOff) }
        if isServerOff { try container.encode(true, forKey: .isServerOff) }
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        if icon != .server {
            try container.encode(icon, forKey: .icon)
        }
        try container.encode(username, forKey: .username)
        try container.encode(authConfig.method, forKey: .authMethod)
        if case .deviceKey(let profileID) = authConfig {
            try container.encodeIfPresent(profileID, forKey: .certificateProfileID)
        }
        try container.encode(serverConfig.kind, forKey: .serverKind)
        switch serverConfig {
        case .herdrTUI(let name, let endpoint):
            try container.encode(name, forKey: .sessionName)
            try container.encodeIfPresent(endpoint, forKey: .herdrEndpoint)
        case .herdrCore(let name):
            try container.encode(name, forKey: .sessionName)
        case .tmux(let socketName, let paths):
            try container.encode(socketName, forKey: .sessionName)
            try container.encodeIfPresent(paths, forKey: .tmuxPaths)
        case .rex(let socket):
            try container.encode("", forKey: .sessionName)
            try container.encodeIfPresent(socket, forKey: .rexSocket)
        case .rexEndpoint(let scheme):
            try container.encode("", forKey: .sessionName)
            try container.encode(scheme, forKey: .rexEndpointScheme)
        case .unconfirmed(let name):
            if !ServerKind.herdrTUI.isValidSessionName(name) {
                try container.encode("", forKey: .sessionName)
                try container.encode(name, forKey: .unconfirmedSessionName)
            } else {
                try container.encode(name, forKey: .sessionName)
            }
        }
        try container.encode(routes, forKey: .routes)
        let primary = primaryRoute
        try container.encode(primary.address, forKey: .address)
        try container.encode(primary.port, forKey: .port)
        try container.encode(primary.jumpAddress, forKey: .jumpAddress)
        try container.encode(primary.jumpPort, forKey: .jumpPort)
        try container.encode(primary.jumpUsername, forKey: .jumpUsername)
        try container.encodeIfPresent(primary.overlayNetworkID, forKey: .overlayNetworkID)
    }

    package var primaryRoute: HostRoute {
        routes.first ?? HostRoute(id: id, address: "")
    }

    package var address: String { primaryRoute.address }

    package var port: Int { primaryRoute.port }

    package var rexEndpoint: RexEndpoint? {
        guard case .rexEndpoint(let scheme) = serverConfig else { return nil }
        return RexEndpoint(scheme: scheme, host: address, port: port)
    }

    package var usesSSH: Bool { rexEndpoint == nil }

    package func jumpUsername(on route: HostRoute) -> String {
        guard let jumpHost = route.jumpHost else { return username }
        let trimmed = jumpHost.username.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? username : trimmed
    }

    package func answers(toAddress address: String) -> Bool {
        let wanted = address.trimmingCharacters(in: .whitespaces)
        return routes.contains {
            $0.address.trimmingCharacters(in: .whitespaces)
                .caseInsensitiveCompare(wanted) == .orderedSame
        }
    }

    package var machineName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard trimmed.isEmpty else { return trimmed }
        return rexEndpoint?.machineLabel ?? "\(username)@\(address)"
    }

    package var displayName: String {
        guard let serverLabel else { return machineName }
        return "\(machineName) · \(serverLabel)"
    }

    package var hostName: String { sharedHostName ?? machineName }

    package var connectionSummary: String {
        if let rexEndpoint { return rexEndpoint.authority }
        guard routes.count == 1 else {
            return String(localized: "\(username) · \(routes.count) routes")
        }
        return port == 22 ? "\(username)@\(address)" : "\(username)@\(address):\(port)"
    }

    package var tmuxSocketName: String { TmuxSocketName.normalized(sessionName) }

    package var storedTmuxPaths: TmuxPaths? {
        guard case .tmux(let socketName, let paths?) = serverConfig,
            paths.serves(socketName: socketName)
        else { return nil }
        return paths
    }

    package var socketLocation: HerdrSocketLocation {
        if case .herdrTUI(_, let endpoint?) = serverConfig {
            return .absolutePath(endpoint.socketPath)
        }
        let trimmed = sessionName.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? .defaultSession : .namedSession(trimmed)
    }
}

/// A herdr instance a Host runs outside the user's own config home, such as
/// one bundled inside a desktop app with its own `XDG_CONFIG_HOME`. Carried
/// by a Pairing Code v2 (`plugin/README.md`, ADR 0023). Both paths are
/// validated on construction and on decode, so a value always satisfies the
/// v2 rules.
package struct HerdrEndpoint: Codable, Hashable, Sendable {
    /// Absolute path of the herdr API socket. Always in herdr's own layout,
    /// `…/herdr/herdr.sock` or `…/herdr/sessions/<name>/herdr.sock`, so the
    /// plugin's hooks can name the session it serves (ADR 0020).
    package let socketPath: String
    /// Absolute path of an executable that behaves as `herdr` for this
    /// endpoint. It runs as a positional argument of a POSIX `/bin/sh -c`
    /// body, never spliced into one, and never falls back to PATH.
    package let executablePath: String

    /// The longest socket path every supported Host can bind and connect.
    /// Attach and wake reach herdr's client socket, named by inserting
    /// `-client` before `.sock`, so that sibling must fit too: macOS
    /// `sun_path` holds 104 bytes including the terminating NUL, leaving
    /// 103 for the client socket and 96 for this one.
    package static let maximumSocketPathUTF8Length = 96

    /// nil when either path breaks the v2 rules: both must be absolute and
    /// quotable as one remote shell word, and the socket must be in herdr's
    /// layout and short enough to connect.
    package init?(socketPath: String, executablePath: String) {
        guard RemoteShellPath.isQuotableAbsolute(socketPath), RemoteShellPath.isQuotableAbsolute(executablePath),
            socketPath.utf8.count <= Self.maximumSocketPathUTF8Length,
            Self.session(fromSocketPath: socketPath) != nil
        else { return nil }
        self.socketPath = socketPath
        self.executablePath = executablePath
    }

    private enum CodingKeys: String, CodingKey {
        case socketPath, executablePath
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let socketPath = try container.decode(String.self, forKey: .socketPath)
        let executablePath = try container.decode(String.self, forKey: .executablePath)
        guard let endpoint = HerdrEndpoint(socketPath: socketPath, executablePath: executablePath)
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .socketPath, in: container,
                debugDescription: "Invalid herdr endpoint")
        }
        self = endpoint
    }

    /// The herdr session this endpoint's hooks report: `""` for the default
    /// session, otherwise the session name.
    package var session: String {
        Self.session(fromSocketPath: socketPath) ?? ""
    }

    /// The session a hook whose `HERDR_SOCKET_PATH` is `socketPath` reports,
    /// mirroring the plugin's `sessionFromSocketPath` (`plugin/src/session.js`)
    /// and its shared vectors: unset or empty is the default session `""`;
    /// `…/herdr/sessions/<name>/herdr.sock` with a valid name is `<name>`,
    /// checked first so a session named `herdr` is not read as the default;
    /// `…/herdr/herdr.sock` is `""`; any other shape is unknown (nil).
    package static func session(fromSocketPath socketPath: String?) -> String? {
        guard let socketPath, !socketPath.isEmpty else { return "" }
        let socketSuffix = "/herdr.sock"
        if socketPath.hasSuffix(socketSuffix) {
            let directory = socketPath.dropLast(socketSuffix.count)
            if let slash = directory.lastIndex(of: "/") {
                let name = String(directory[directory.index(after: slash)...])
                if directory[..<slash].hasSuffix("/herdr/sessions"), HerdrSessionName.isValid(name) {
                    return name
                }
            }
        }
        return socketPath.hasSuffix("/herdr/herdr.sock") ? "" : nil
    }
}
