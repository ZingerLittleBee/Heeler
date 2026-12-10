import Foundation

/// Editable state of one route in `HostFormView` (ADR 0022). Text-field
/// friendly like `HostDraft`.
package struct HostRouteDraft: Identifiable, Equatable, Sendable {
    package var id = UUID()
    package var address = ""
    package var port = "22"
    /// Blank means the device dials the Host itself. When set, Address/Port
    /// are resolved from the Jump Host, not from this device.
    package var jumpAddress = ""
    package var jumpPort = "22"
    /// Blank reuses the Host's own username.
    package var jumpUsername = ""
    /// nil connects over this device's network; otherwise the Overlay
    /// Network carrying the first hop.
    package var overlayNetworkID: UUID?

    package init() {}

    package init(route: HostRoute) {
        id = route.id
        address = route.address
        port = String(route.port)
        jumpAddress = route.jumpAddress
        jumpPort = String(route.jumpPort)
        jumpUsername = route.jumpUsername
        overlayNetworkID = route.overlayNetworkID
    }

    package var portNumber: Int? {
        guard let value = Int(port), (1...65535).contains(value) else { return nil }
        return value
    }

    package var jumpPortNumber: Int? {
        guard let value = Int(jumpPort), (1...65535).contains(value) else { return nil }
        return value
    }

    package var usesJumpHost: Bool {
        !jumpAddress.trimmingCharacters(in: .whitespaces).isEmpty
    }

    package var isValid: Bool {
        !address.trimmingCharacters(in: .whitespaces).isEmpty
            && portNumber != nil
            // A blank jump address disables the hop entirely, so its port only
            // has to parse when the hop is actually in use.
            && (!usesJumpHost || jumpPortNumber != nil)
    }

    /// The route this draft describes, or nil while invalid.
    package func makeRoute() -> HostRoute? {
        guard isValid, let portNumber else { return nil }
        return HostRoute(
            id: id,
            address: address.trimmingCharacters(in: .whitespaces),
            port: portNumber,
            jumpAddress: jumpAddress.trimmingCharacters(in: .whitespaces),
            jumpPort: jumpPortNumber ?? 22,
            jumpUsername: jumpUsername.trimmingCharacters(in: .whitespaces),
            overlayNetworkID: overlayNetworkID)
    }
}

/// Editable form state behind `HostFormView`, validated before it becomes a
/// catalog Host. Text-field friendly (port is a string) so the view stays
/// dumb and the rules stay testable.
package struct HostDraft: Equatable, Sendable {
    package var name = ""
    package var icon: HostIcon = .server
    package var username = ""
    package var authMethod: Host.AuthMethod = .deviceKey
    package var certificateProfileID: String? = nil
    /// A new record holds a Host with no Server on, unconfirmed until one is
    /// turned on (ADR 0047). Set from the record being edited. Nothing in the
    /// form changes it.
    package private(set) var serverKind: ServerKind = .unconfirmed
    /// Blank means "keep the stored password" when editing.
    package var password = ""
    package var sessionName = ""
    /// The Pairing Code's herdr endpoint, carried through Edit unchanged; nil
    /// for every other Host.
    package var herdrEndpoint: HerdrEndpoint?
    /// A tmux Host's resolved paths, carried through Edit unchanged. They stop
    /// counting once the socket name names another socket (ADR 0044).
    package private(set) var tmuxPaths: TmuxPaths?
    /// A Rex Host's socket, carried through Edit unchanged (ADR 0049).
    package private(set) var rexSocket: RexSocket?
    /// The Host's routes in order. A new Host starts with none and cannot
    /// be saved until Add Route gives it one; the forwarding properties
    /// below create the first route when set.
    package var routes: [HostRouteDraft] = []

    package init() {}

    /// Prefill for editing an existing Host.
    package init(host: Host) {
        name = host.name
        icon = host.icon
        username = host.username
        authMethod = host.authMethod
        certificateProfileID = host.certificateProfileID
        serverKind = host.serverKind
        sessionName = host.sessionName
        herdrEndpoint = host.herdrEndpoint
        tmuxPaths = host.tmuxPaths
        rexSocket = host.rexSocket
        routes = host.routes.map(HostRouteDraft.init(route:))
    }

    /// The first route; blank while there is none.
    package var primaryRoute: HostRouteDraft {
        get { routes.first ?? HostRouteDraft() }
        set {
            if routes.isEmpty {
                routes = [newValue]
            } else {
                routes[0] = newValue
            }
        }
    }

    package var address: String {
        get { primaryRoute.address }
        set { primaryRoute.address = newValue }
    }

    package var port: String {
        get { primaryRoute.port }
        set { primaryRoute.port = newValue }
    }

    package var jumpAddress: String {
        get { primaryRoute.jumpAddress }
        set { primaryRoute.jumpAddress = newValue }
    }

    package var jumpPort: String {
        get { primaryRoute.jumpPort }
        set { primaryRoute.jumpPort = newValue }
    }

    package var jumpUsername: String {
        get { primaryRoute.jumpUsername }
        set { primaryRoute.jumpUsername = newValue }
    }

    package var overlayNetworkID: UUID? {
        get { primaryRoute.overlayNetworkID }
        set { primaryRoute.overlayNetworkID = newValue }
    }

    package var portNumber: Int? { primaryRoute.portNumber }

    package var jumpPortNumber: Int? { primaryRoute.jumpPortNumber }

    package var usesJumpHost: Bool { primaryRoute.usesJumpHost }

    /// Removes the routes at `offsets`, keeping at least one.
    package mutating func removeRoutes(atOffsets offsets: IndexSet) {
        guard offsets.count < routes.count else { return }
        for index in offsets.sorted(by: >) where routes.indices.contains(index) {
            routes.remove(at: index)
        }
    }

    /// Reorders routes as a list's move gesture does.
    package mutating func moveRoutes(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.sorted().compactMap { routes.indices.contains($0) ? routes[$0] : nil }
        let insertion = destination - source.filter { $0 < destination }.count
        for index in source.sorted(by: >) where routes.indices.contains(index) {
            routes.remove(at: index)
        }
        routes.insert(contentsOf: moving, at: max(0, min(insertion, routes.count)))
    }

    package var isValid: Bool {
        return !routes.isEmpty
            && routes.allSatisfy(\.isValid)
            && !username.trimmingCharacters(in: .whitespaces).isEmpty
            && (herdrEndpoint == nil ? serverKind : .herdrTUI).isValidSessionName(sessionName)
    }

    /// Why this Host cannot use its session name, nil when it can. A herdr-core
    /// Host on native Windows takes fewer names than the core does, which only a
    /// Host already found there can know (`HerdrCoreSessionName.windowsRefusal`).
    package func sessionNameRefusal(onNativeWindows: Bool = false) -> String? {
        let kind = herdrEndpoint == nil ? serverKind : .herdrTUI
        if let refusal = kind.sessionNameRefusal(sessionName) { return refusal }
        guard onNativeWindows, kind == .herdrCore else { return nil }
        return HerdrCoreSessionName.windowsRefusal(sessionName)
    }

    /// Form-level validity including credential intent. A blank password can
    /// only mean "keep current" when the existing Host already used password
    /// authentication; new Hosts and Device Key -> Password changes require
    /// an actual secret to persist.
    package func canSave(editing existingHost: Host?, onNativeWindows: Bool = false) -> Bool {
        guard isValid, sessionNameRefusal(onNativeWindows: onNativeWindows) == nil else { return false }
        guard authMethod == .password, password.isEmpty else { return true }
        return existingHost?.authMethod == .password
    }

    /// The catalog Host this draft describes, or nil while invalid. Pass the
    /// existing id when editing so the Host keeps its identity (and its
    /// Keychain password account).
    package func makeHost(id: UUID = UUID()) -> Host? {
        guard isValid else { return nil }
        let routes = routes.compactMap { $0.makeRoute() }
        guard routes.count == self.routes.count else { return nil }
        return Host(
            id: id,
            name: name.trimmingCharacters(in: .whitespaces),
            icon: icon,
            username: username.trimmingCharacters(in: .whitespaces),
            authMethod: authMethod,
            certificateProfileID: authMethod == .deviceKey ? certificateProfileID : nil,
            serverKind: serverKind,
            sessionName: serverKind.storedSessionName(sessionName),
            herdrEndpoint: herdrEndpoint,
            tmuxPaths: tmuxPaths,
            rexSocket: rexSocket,
            routes: routes)
    }

    /// What to hand `HostStore.add/update` as the password argument: a new
    /// secret to store, or nil for "leave storage as it is".
    package var passwordUpdate: String? {
        guard authMethod == .password, !password.isEmpty else { return nil }
        return password
    }
}
