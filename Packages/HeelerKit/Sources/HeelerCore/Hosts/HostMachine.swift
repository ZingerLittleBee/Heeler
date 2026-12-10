import Foundation

/// Which of a Host's Servers a catalog record targets: the kind, and the name
/// that picks one among several of that kind (ADR 0047).
package struct HostServerKey: Hashable, Codable, Sendable {
    package let kind: ServerKind
    /// The session or socket name, as the kind stores it. Blank is Herdr TUI's
    /// default session, and Rex's only Server: a Host has one, whatever socket
    /// its record holds (ADR 0049).
    package let name: String
    /// The socket of a Pairing Code endpoint (ADR 0023), which is a herdr of
    /// its own beside the one on the SSH PATH.
    package let endpointSocketPath: String?

    package init(kind: ServerKind, name: String, endpointSocketPath: String? = nil) {
        self.kind = kind
        self.name = kind.storedSessionName(name)
        self.endpointSocketPath = endpointSocketPath
    }

    /// The name, when it is not the one the kind uses unasked.
    package var distinguishingName: String? {
        switch kind {
        case .herdrTUI: name.isEmpty ? nil : name
        case .herdrCore: name == HerdrCoreSessionName.normalized("") ? nil : name
        case .tmux: name == TmuxSocketName.defaultName ? nil : name
        // A Host has one Rex Server, which names no session (ADR 0049).
        case .rex, .unconfirmed: nil
        }
    }

    /// What tells this Server from its Host's others: `tmux`, `tmux · work`,
    /// `Herdr TUI · work`.
    package var label: String {
        guard let distinguishingName else { return kind.displayName }
        return "\(kind.displayName) · \(distinguishingName)"
    }
}

package extension Host {
    /// The Server this record targets, nil while it holds a Host with none on.
    var serverKey: HostServerKey? {
        guard serverKind.isConfirmed else { return nil }
        if let herdrEndpoint {
            return HostServerKey(
                kind: .herdrTUI, name: herdrEndpoint.session, endpointSocketPath: herdrEndpoint.socketPath)
        }
        return HostServerKey(kind: serverKind, name: sessionName)
    }
}

/// A Host as the Hosts tab shows it: every catalog record that reaches one
/// machine the same way. Each Server that is on has a record of its own, so the
/// Console, notifications and older builds keep seeing one Host for each; a
/// Host with no Server on is held by one unconfirmed record (ADR 0047).
package struct HostMachine: Identifiable, Hashable, Sendable {
    /// What makes two catalog records one Host: the account, how it
    /// authenticates, and the Routes in order.
    package struct Connection: Hashable, Codable, Sendable {
        package struct Route: Hashable, Codable, Sendable {
            package let address: String
            package let port: Int
            package let jumpAddress: String
            package let jumpPort: Int
            package let jumpUsername: String
            package let overlayNetworkID: UUID?

            package init(_ route: HostRoute) {
                address = route.address.trimmingCharacters(in: .whitespaces).lowercased()
                port = route.port
                overlayNetworkID = route.overlayNetworkID
                // A blank jump address is no hop at all, whatever the fields
                // beside it still hold.
                if route.usesJumpHost {
                    jumpAddress = route.jumpAddress.trimmingCharacters(in: .whitespaces).lowercased()
                    jumpPort = route.jumpPort
                    jumpUsername = route.jumpUsername.trimmingCharacters(in: .whitespaces)
                } else {
                    jumpAddress = ""
                    jumpPort = 22
                    jumpUsername = ""
                }
            }
        }

        package let username: String
        package let authMethod: Host.AuthMethod
        package let routes: [Route]

        package init(_ host: Host) {
            username = host.username.trimmingCharacters(in: .whitespaces)
            authMethod = host.authMethod
            routes = host.routes.map(Route.init)
        }
    }

    package let id: Connection
    /// The records in catalog order, never empty.
    package let members: [Host]

    /// The records of the Servers that are on.
    package var servers: [Host] { members.filter(\.serverKind.isConfirmed) }

    /// A record with no Server yet: the next Server to be turned on takes it.
    package var spareRecord: Host? { members.first { !$0.serverKind.isConfirmed } }

    /// The record whose trust, password and connection settings stand for the
    /// Host's: every record of a Host holds the same.
    package var representative: Host {
        // `members` is never empty; the fallback only satisfies the compiler.
        servers.first ?? members.first ?? Host(address: "", username: "")
    }

    /// The name the user gave the Host, blank when they gave none. Records
    /// named apart before they were one Host keep their own; the first names it.
    package var givenName: String {
        members.lazy.map { $0.name.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
    }

    package var icon: HostIcon {
        members.lazy.map(\.icon).first { $0 != .server } ?? .server
    }

    /// The Host's name, or `user@address`.
    package var name: String {
        let givenName = givenName
        return givenName.isEmpty ? representative.machineName : givenName
    }

    package var connectionSummary: String { representative.connectionSummary }

    package func contains(_ id: Host.ID) -> Bool {
        members.contains { $0.id == id }
    }

    /// The record of `server`, when it is on.
    package func record(of server: HostServerKey) -> Host? {
        members.first { $0.serverKey == server }
    }

    /// Whether turning `server` on adds a record to the catalog: it is off, and
    /// no record is waiting for a Server.
    package func needsRecord(for server: HostServerKey) -> Bool {
        record(of: server) == nil && spareRecord == nil
    }

    /// `hosts` as the Hosts they reach, each where its first record stands.
    package static func grouped(_ hosts: [Host]) -> [HostMachine] {
        var order: [Connection] = []
        var members: [Connection: [Host]] = [:]
        for host in hosts {
            let connection = Connection(host)
            if members[connection] == nil { order.append(connection) }
            members[connection, default: []].append(host)
        }
        return order.map { HostMachine(id: $0, members: members[$0] ?? []) }
    }

    /// What each record is called beside the Host's name. Only records that
    /// would read alike take one: a Host with one Server on, or records the
    /// user named apart, are told apart already.
    package static func serverLabels(for hosts: [Host]) -> [Host.ID: String] {
        var labels: [Host.ID: String] = [:]
        for machine in grouped(hosts) {
            let alike = Dictionary(grouping: machine.servers, by: \.machineName)
            for records in alike.values where records.count > 1 {
                for record in records {
                    labels[record.id] = record.serverKey?.label
                }
            }
        }
        return labels
    }

    /// The Host's name for each record that would not give it by its own
    /// `machineName`: one the user named apart before it was one Host with
    /// the others, or left unnamed beside a named one.
    package static func sharedNames(for hosts: [Host]) -> [Host.ID: String] {
        var names: [Host.ID: String] = [:]
        for machine in grouped(hosts) {
            let name = machine.name
            for record in machine.members where record.machineName != name {
                names[record.id] = name
            }
        }
        return names
    }

    package init(id: Connection, members: [Host]) {
        self.id = id
        self.members = members
    }
}
