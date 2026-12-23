import Foundation
import HeelerCore

struct AgySwarmNames: Equatable, Sendable {
    let coordinator: String
    private let exact: [String: String]
    private let groups: [String: [String]]
    private let roles: Set<String>
    private let joined: [String: Int]

    init(_ members: [AgySwarmEvidence.Member] = [], posts: [AgySwarmEvidence.Post] = []) {
        var exact: [String: String] = [:]
        var groups: [String: [String]] = [:]
        var roles: Set<String> = []
        for member in members {
            let key = member.name.lowercased()
            if exact[key] == nil { exact[key] = member.name }
            if let dash = key.lastIndex(of: "-") {
                let suffix = key[key.index(after: dash)...]
                let prefix = String(key[..<dash])
                if !prefix.isEmpty, !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) {
                    groups[prefix, default: []].append(member.name)
                }
            }
            if AgySwarmMember.Role(member) != .worker { roles.insert(member.name) }
        }
        coordinator = members.first(where: \.isCoordinator)?.name ?? "coordinator"
        exact[coordinator.lowercased()] = coordinator
        self.exact = exact
        self.groups = groups
        self.roles = roles
        joined = groups.isEmpty ? [:] : Self.joined(posts, exact: exact)
    }

    func named(_ token: String) -> String? { exact[token.lowercased()] }

    func resolved(_ token: String, in post: Int = .max) -> [String] {
        let token = token.lowercased()
        if let found = matches(token, in: post) { return found }
        let written = String(token.prefix(while: Self.isNameCharacter))
        guard written.count < token.count, !written.isEmpty else { return [] }
        return matches(written, in: post) ?? []
    }

    func isAgent(_ name: String) -> Bool { name == coordinator || name == "coordinator" }

    func isWorker(_ name: String) -> Bool {
        !isAgent(name) && !roles.contains(name) && !AgySwarmParser.isRoleWorkerName(name)
    }

    static func isNameCharacter(_ character: Character) -> Bool {
        guard let value = character.asciiValue else { return false }
        switch value {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
            return true
        default:
            return false
        }
    }

    private func matches(_ token: String, in post: Int) -> [String]? {
        var found: [String] = []
        if let name = exact[token] { found.append(name) }
        for name in groups[token] ?? [] where !found.contains(name) && (joined[name] ?? .min) < post { found.append(name) }
        return found.isEmpty ? nil : found
    }

    private static func joined(_ posts: [AgySwarmEvidence.Post], exact: [String: String]) -> [String: Int] {
        var joined: [String: Int] = [:]
        for post in posts where post.isBrief && post.text.hasPrefix("@") {
            let token = post.text.dropFirst().prefix(while: isNameCharacter)
            guard let name = exact[token.lowercased()] else { continue }
            joined[name] = min(joined[name] ?? .max, post.seq)
        }
        return joined
    }
}

extension AgySwarmMember.Role {
    init(_ member: AgySwarmEvidence.Member) {
        switch AgySwarmParser.effectiveRole(name: member.name, storedRole: member.role) {
        case "monitor": self = .monitor
        case "narrator": self = .narrator
        default: self = .worker
        }
    }
}
