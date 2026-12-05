import Foundation

/// Names from `show-environment -s`, filtered on the Host so no value crosses
/// SSH (ADR 0045).
///
/// The Host script strips values from Bourne shell output (`NAME="..."; export NAME;`
/// and `unset NAME;`) and prints one `NAME` per assigned POSIX variable name, or
/// `-NAME` for a name a session removed. Empty assignments (`NAME=""`) still
/// count as set. Any line with `=` or a name `UsageAccountFile.isVariable`
/// rejects is ignored.
package enum TmuxEnvironment {
    package struct Scope: Equatable, Sendable {
        package var assigned: Set<String>
        package var removed: Set<String>

        package init(assigned: Set<String>, removed: Set<String>) {
            self.assigned = assigned
            self.removed = removed
        }
    }

    package static func parse(_ stdout: Data) -> Scope {
        var assigned: Set<String> = []
        var removed: Set<String> = []
        let text = String(decoding: stdout, as: UTF8.self)
        for line in text.split(whereSeparator: \.isNewline) {
            let row = line.trimmingCharacters(in: .whitespaces)
            if row.hasPrefix("-") {
                let name = String(row.dropFirst())
                if UsageAccountFile.isVariable(name) { removed.insert(name) }
            } else if UsageAccountFile.isVariable(row) {
                assigned.insert(row)
            }
        }
        return Scope(assigned: assigned, removed: removed)
    }

    package static func parseBatch(_ stdout: Data, nonce: String) -> (global: Scope, sessions: [String: Scope])? {
        let text = String(decoding: stdout, as: UTF8.self)
        let globalHeader = "\(nonce) global"
        let sessionPrefix = "\(nonce) session "
        var currentTarget: String?
        var sawGlobal = false
        var global = Scope(assigned: [], removed: [])
        var sessions: [String: Scope] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line == globalHeader {
                sawGlobal = true
                currentTarget = ""
                continue
            }
            if line.hasPrefix(sessionPrefix) {
                let id = String(line.dropFirst(sessionPrefix.count))
                currentTarget = id
                sessions[id] = sessions[id] ?? Scope(assigned: [], removed: [])
                continue
            }
            guard let target = currentTarget else { continue }
            let row = line.trimmingCharacters(in: .whitespaces)
            var scope = target.isEmpty ? global : (sessions[target] ?? Scope(assigned: [], removed: []))
            if row.hasPrefix("-") {
                let name = String(row.dropFirst())
                if UsageAccountFile.isVariable(name) { scope.removed.insert(name) }
            } else if UsageAccountFile.isVariable(row) {
                scope.assigned.insert(row)
            }
            if target.isEmpty {
                global = scope
            } else {
                sessions[target] = scope
            }
        }
        guard sawGlobal else { return nil }
        return (global, sessions)
    }

    /// Names a new pane in the session gets. The session listing is a delta:
    /// a removal drops a global name, and a session assignment wins when both
    /// name it.
    package static func inherited(global: Scope, session: Scope) -> Set<String> {
        global.assigned.subtracting(session.removed).union(session.assigned)
    }

    /// The names ADR 0034's notice is about, from a set of environment names.
    package static func leaked(in names: Set<String>) -> Set<String> {
        names.filter { name in
            HerdrCoreEnvironmentCheck.names.contains(name)
                || HerdrCoreEnvironmentCheck.prefixes.contains { name.hasPrefix($0) }
        }
    }

    /// One server's leaked names. `sessions` is each user session's delta.
    /// A leak in the global environment stays even when one session removes
    /// it, because a new session inherits the global names.
    package static func reading(global: Scope, sessions: [String: Scope]) -> Set<String> {
        var found = leaked(in: global.assigned)
        for delta in sessions.values {
            found.formUnion(leaked(in: inherited(global: global, session: delta)))
        }
        return found
    }
}
