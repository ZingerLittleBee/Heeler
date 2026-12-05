import Foundation

/// One way to reach a Host (ADR 0022): the address to dial, and optionally a
/// Jump Host in front of it and an Overlay Network carrying the first hop. A
/// Host lists one or more; the Console races them and keeps whichever reaches
/// the Host first, so a Host can be dialled on its LAN address at home and
/// through an Overlay Network or Jump Host elsewhere without any rule saying
/// which applies where.
package struct HostRoute: Identifiable, Codable, Hashable, Sendable {
    package let id: UUID
    package var address: String
    package var port: Int
    /// Optional Jump Host this route goes through. Blank means the device
    /// dials `address`/`port` itself; when set, they are resolved from the
    /// Jump Host and normally point at a loopback port held open by a
    /// reverse tunnel.
    package var jumpAddress: String
    package var jumpPort: Int
    /// Account on the Jump Host. Blank reuses the Host's `username`, which is
    /// the common case only when both machines share an account name.
    package var jumpUsername: String
    /// Optional Overlay Network carrying the first hop — the Host, or the
    /// Jump Host when one is set (ADR 0021). nil dials over the device's own
    /// network. With an overlay, the first hop's address is its overlay IP or
    /// name (MagicDNS, for Tailscale).
    package var overlayNetworkID: UUID?

    package init(
        id: UUID = UUID(),
        address: String,
        port: Int = 22,
        jumpAddress: String = "",
        jumpPort: Int = 22,
        jumpUsername: String = "",
        overlayNetworkID: UUID? = nil
    ) {
        self.id = id
        self.address = address
        self.port = port
        self.jumpAddress = jumpAddress
        self.jumpPort = jumpPort
        self.jumpUsername = jumpUsername
        self.overlayNetworkID = overlayNetworkID
    }

    /// Whether this route goes through a Jump Host.
    package var usesJumpHost: Bool {
        !jumpAddress.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Whether the device dials the Host itself over its own network, as
    /// `SSHRoute.isDirect` has it for the route this becomes.
    package var isDirect: Bool {
        !usesJumpHost && overlayNetworkID == nil
    }

    /// The address the device itself dials: the Jump Host's when there is
    /// one, otherwise the Host's. An Overlay Network carries this hop.
    package var firstHopAddress: String {
        usesJumpHost ? jumpAddress : address
    }

    /// `address`, with the port when it is not 22.
    package var endpointDescription: String {
        port == 22 ? address : "\(address):\(port)"
    }

    /// One line naming how this route reaches the Host:
    /// `100.64.0.5 · home`, `127.0.0.1:2222 via vps.example`.
    package func summary(networkName: (UUID) -> String) -> String {
        var summary = endpointDescription
        if usesJumpHost {
            let jump = jumpAddress.trimmingCharacters(in: .whitespaces)
            let jumpEndpoint = jumpPort == 22 ? jump : "\(jump):\(jumpPort)"
            summary = String(localized: "\(summary) via \(jumpEndpoint)")
        }
        if let overlayNetworkID {
            summary += " · \(networkName(overlayNetworkID))"
        }
        return summary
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
    /// How the app authenticates against this Host. OpenSSH key import is
    /// deliberately absent (out of scope per spec #20).
    package enum AuthMethod: String, Codable, Sendable {
        case deviceKey
        case rsaKey
        case password
    }

    package let id: UUID
    /// Optional display label; blank falls back to `user@address`.
    package var name: String
    package var username: String
    package var authMethod: AuthMethod
    /// Optional SSH Certificate Profile ID paired with `deviceKey` authentication.
    /// `nil` uses the standard raw Device Key.
    package var certificateProfileID: String?
    package var serverKind: ServerKind
    /// Persisted session selection; onboarding discovers available sessions,
    /// while this field remains editable for older herdr versions. Blank
    /// means the default herdr session. On a tmux Host it is the server's
    /// socket name, which is never called a session there (ADR 0044).
    package var sessionName: String
    /// The Host's own herdr endpoint, from a Pairing Code v2 (ADR 0023). When
    /// set it wins over `sessionName`: every connection uses its socket and
    /// every herdr exec its launcher. nil keeps the home-relative session
    /// socket and the `herdr` on the SSH PATH.
    package var herdrEndpoint: HerdrEndpoint?
    /// A tmux Host's tmux and socket, as its login shell last resolved them
    /// (ADR 0044). Nil until then, and on every other kind. Read them through
    /// `storedTmuxPaths`, which knows the socket name they were resolved for.
    package var tmuxPaths: TmuxPaths?
    /// A Rex Host's server socket, as detection found it (ADR 0049). Nil on
    /// every other kind, and when a stored one did not read: the next
    /// connection looks it up again.
    package var rexSocket: RexSocket?
    /// The ways to reach this Host, in the user's order: never empty. The
    /// first is the primary route, which names the Host where one address
    /// is shown and is what builds without Routes connect to.
    package var routes: [HostRoute]
    /// What tells this record from its Host's other Servers where they would
    /// read alike, as `HostMachine.serverLabels` words it. The catalog sets it
    /// and never stores it: it follows from the other records (ADR 0047). A
    /// label that appears or goes is a rename to everything holding this
    /// record, which is what it is on screen.
    package var serverLabel: String?
    /// The name of the Host this record is a Server of, where it is not this
    /// record's own `machineName`: records the user named apart before they
    /// were one Host go by the name the Hosts tab gives that Host, as
    /// `HostMachine.sharedNames` words it. Set and never stored as
    /// `serverLabel` is (ADR 0047).
    package var sharedHostName: String?

    /// `socatPath` is deliberately absent: Hosts serialized before ADR 0011
    /// still carry it on disk, and leaving it out of the keys both ignores it
    /// on decode and drops it on the Host's next save.
    private enum CodingKeys: String, CodingKey {
        case herdrEndpoint
        case id, name, username, authMethod, certificateProfileID, serverKind, sessionName
        // An unconfirmed Host's name when herdr would refuse it. Builds before
        // Server Kinds ignore the kind and fail their whole catalog on such a
        // name in `sessionName`.
        case unconfirmedSessionName
        case tmuxPaths
        case rexSocket
        case routes
        // The primary route, flattened as Hosts were saved before Routes
        // (ADR 0022), so a build without them still decodes and connects it.
        case address, port, jumpAddress, jumpPort, jumpUsername
        case overlayNetworkID
    }

    package init(
        id: UUID = UUID(),
        name: String = "",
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
        precondition(!routes.isEmpty, "A Host needs at least one route")
        self.id = id
        self.name = name
        self.username = username
        self.authMethod = authMethod
        self.certificateProfileID = authMethod == .deviceKey ? certificateProfileID : nil
        self.serverKind = herdrEndpoint == nil ? serverKind : .herdrTUI
        self.sessionName = sessionName
        self.herdrEndpoint = herdrEndpoint
        self.tmuxPaths = self.serverKind == .tmux ? tmuxPaths : nil
        self.rexSocket = self.serverKind == .rex ? rexSocket : nil
        self.routes = routes
    }

    /// A Host with a single route, as every Host was before Routes.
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

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        username = try container.decode(String.self, forKey: .username)
        let authMethodValue = try container.decode(String.self, forKey: .authMethod)
        guard let decodedAuthMethod = AuthMethod(rawValue: authMethodValue) else {
            throw DecodingError.dataCorruptedError(
                forKey: .authMethod,
                in: container,
                debugDescription: "Unknown authentication method: \(authMethodValue)")
        }
        authMethod = decodedAuthMethod
        let decodedCertProfileID = try container.decodeIfPresent(String.self, forKey: .certificateProfileID)
        certificateProfileID =
            decodedAuthMethod == .deviceKey && decodedCertProfileID?.isEmpty == false
            ? decodedCertProfileID : nil
        let decodedKind = try container.decodeIfPresent(ServerKind.self, forKey: .serverKind)
        sessionName = try container.decodeIfPresent(String.self, forKey: .sessionName) ?? ""
        // Absent in Hosts saved before Pairing Code v2, and in every Host not
        // paired from one. The encoder omits nil for those Hosts.
        herdrEndpoint = try container.decodeIfPresent(HerdrEndpoint.self, forKey: .herdrEndpoint)
        // A Host saved without a kind is a Herdr TUI Host, and so is any Host
        // with a Herdr Endpoint, which only a Pairing Code gives it.
        serverKind = herdrEndpoint == nil ? decodedKind ?? .herdrTUI : .herdrTUI
        // Paths that do not read are only a lookup to make again, never a Host
        // to hide: the next connection resolves them (ADR 0044).
        tmuxPaths =
            serverKind == .tmux
            ? (try? container.decodeIfPresent(TmuxPaths.self, forKey: .tmuxPaths)) ?? nil : nil
        // So is a Rex socket that does not read (ADR 0049).
        rexSocket =
            serverKind == .rex
            ? (try? container.decodeIfPresent(RexSocket.self, forKey: .rexSocket)) ?? nil : nil
        if serverKind == .unconfirmed,
            let name = try container.decodeIfPresent(String.self, forKey: .unconfirmedSessionName)
        {
            sessionName = name
        }
        if let routes = try container.decodeIfPresent([HostRoute].self, forKey: .routes),
           !routes.isEmpty
        {
            self.routes = routes
        } else {
            // Saved before Routes, or since by a build without them (which
            // drops `routes`): the flat fields are the Host's one route. It
            // takes the Host's id, so decoding it again names the same route.
            routes = [
                HostRoute(
                    id: id,
                    address: try container.decode(String.self, forKey: .address),
                    port: try container.decode(Int.self, forKey: .port),
                    // Absent in Hosts saved before jump-host support; a blank
                    // address decodes as the direct connection they had.
                    jumpAddress: try container.decodeIfPresent(String.self, forKey: .jumpAddress)
                        ?? "",
                    jumpPort: try container.decodeIfPresent(Int.self, forKey: .jumpPort) ?? 22,
                    jumpUsername: try container.decodeIfPresent(
                        String.self, forKey: .jumpUsername) ?? "",
                    // Absent in Hosts saved before Overlay Networks.
                    overlayNetworkID: try container.decodeIfPresent(
                        UUID.self, forKey: .overlayNetworkID))
            ]
        }

        guard serverKind.isValidSessionName(sessionName) else {
            throw DecodingError.dataCorruptedError(
                forKey: .sessionName, in: container,
                debugDescription: "Invalid session name for this Server Kind")
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(username, forKey: .username)
        try container.encode(authMethod, forKey: .authMethod)
        if authMethod == .deviceKey {
            try container.encodeIfPresent(certificateProfileID, forKey: .certificateProfileID)
        }
        try container.encode(serverKind, forKey: .serverKind)
        if serverKind == .unconfirmed, !ServerKind.herdrTUI.isValidSessionName(sessionName) {
            try container.encode("", forKey: .sessionName)
            try container.encode(sessionName, forKey: .unconfirmedSessionName)
        } else {
            try container.encode(sessionName, forKey: .sessionName)
        }
        try container.encodeIfPresent(herdrEndpoint, forKey: .herdrEndpoint)
        if serverKind == .tmux { try container.encodeIfPresent(tmuxPaths, forKey: .tmuxPaths) }
        if serverKind == .rex { try container.encodeIfPresent(rexSocket, forKey: .rexSocket) }
        try container.encode(routes, forKey: .routes)
        let primary = primaryRoute
        try container.encode(primary.address, forKey: .address)
        try container.encode(primary.port, forKey: .port)
        try container.encode(primary.jumpAddress, forKey: .jumpAddress)
        try container.encode(primary.jumpPort, forKey: .jumpPort)
        try container.encode(primary.jumpUsername, forKey: .jumpUsername)
        try container.encodeIfPresent(primary.overlayNetworkID, forKey: .overlayNetworkID)
    }

    /// The first route: the one that names the Host where a single address
    /// is shown.
    package var primaryRoute: HostRoute {
        // `routes` is never empty; the fallback only satisfies the compiler.
        routes.first ?? HostRoute(id: id, address: "")
    }

    /// The primary route's address.
    package var address: String { primaryRoute.address }

    /// The primary route's port.
    package var port: Int { primaryRoute.port }

    /// The Jump Host account on `route`, falling back to the Host's own
    /// username.
    package func jumpUsername(on route: HostRoute) -> String {
        let trimmed = route.jumpUsername.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? username : trimmed
    }

    /// Whether `address` names this Host on any of its routes, ignoring
    /// case and surrounding spaces.
    package func answers(toAddress address: String) -> Bool {
        let wanted = address.trimmingCharacters(in: .whitespaces)
        return routes.contains {
            $0.address.trimmingCharacters(in: .whitespaces)
                .caseInsensitiveCompare(wanted) == .orderedSame
        }
    }

    /// The name of the Host this record reaches: the user's, or `user@address`.
    package var machineName: String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "\(username)@\(address)" : trimmed
    }

    /// This one record among its Host's Servers: the Host's name, and which
    /// of its Servers where that alone would not tell. What a picker of
    /// Servers, a notification or a problem with this Server names.
    package var displayName: String {
        guard let serverLabel else { return machineName }
        return "\(machineName) · \(serverLabel)"
    }

    /// What the Agents and Terminals lists file this record's Agents and
    /// Terminals under: its Host's name alone, as the Hosts tab shows it,
    /// whichever of the Host's Servers this is (ADR 0047).
    package var hostName: String { sharedHostName ?? machineName }

    /// One line for how the Host is reached: `user@address`, with the port
    /// when it is not 22. With several routes the Console does not yet know
    /// which one a connection took, so naming the primary route's address
    /// could show one that did not answer; the line names the routes instead.
    package var connectionSummary: String {
        guard routes.count == 1 else {
            return String(localized: "\(username) · \(routes.count) routes")
        }
        return port == 22 ? "\(username)@\(address)" : "\(username)@\(address):\(port)"
    }

    /// The socket name of a tmux Host's server, `default` when none is typed.
    package var tmuxSocketName: String { TmuxSocketName.normalized(sessionName) }

    /// The stored tmux paths, if they were resolved for this Host's socket name.
    /// Editing the name leaves paths that name another socket, which count as none.
    package var storedTmuxPaths: TmuxPaths? {
        guard serverKind == .tmux, let tmuxPaths, tmuxPaths.serves(socketName: sessionName) else { return nil }
        return tmuxPaths
    }

    /// The herdr socket this Host targets: its endpoint's socket when it has
    /// one, otherwise the socket its session name points at.
    package var socketLocation: HerdrSocketLocation {
        if let herdrEndpoint {
            return .absolutePath(herdrEndpoint.socketPath)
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
        guard Self.isValidPath(socketPath), Self.isValidPath(executablePath),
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

    /// Absolute and quotable as one remote shell word: no `'`, `\`, or
    /// ASCII control characters (the `RemoteShellPath` rule). Spaces are fine.
    package static func isValidPath(_ path: String) -> Bool {
        RemoteShellPath.isQuotableAbsolute(path)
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
