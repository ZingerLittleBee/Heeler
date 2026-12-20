import Foundation
import HeelerCore

package struct HostMergeProposal: Identifiable, Equatable, Sendable {
    package struct ID: Hashable, Sendable {
        package let keep: HostMachine.Connection
        package let fold: HostMachine.Connection
    }

    package let keep: HostMachine
    package let fold: HostMachine
    package let sharedKey: HostKeyFingerprint

    package var id: ID { ID(keep: keep.id, fold: fold.id) }

    package var dismissalKey: String {
        [keep, fold].compactMap { $0.members.first?.id.uuidString }.sorted().joined(separator: "+")
    }
}

package struct HostMergePlan: Equatable, Sendable {
    package struct Fold: Equatable, Sendable {
        package let from: Host.ID
        package let into: Host.ID

        package init(from: Host.ID, into: Host.ID) {
            self.from = from
            self.into = into
        }
    }

    package let name: String
    package let icon: HostIcon
    package let routes: [HostRoute]
    package let survivors: [Host.ID]
    package let folds: [Fold]
    package let foldedMachineMembers: [Host.ID]

    package init(keep: HostMachine, fold: HostMachine) {
        let kept = Set(keep.representative.routes.map(HostMachine.Connection.Route.init))
        var seen = kept
        var merged = keep.representative.routes
        for route in fold.representative.routes {
            guard seen.insert(HostMachine.Connection.Route(route)).inserted else { continue }
            merged.append(route)
        }
        routes = merged
        let givenName = keep.givenName.isEmpty ? fold.givenName : keep.givenName
        name = givenName
        icon = keep.icon == .server ? fold.icon : keep.icon
        var taken = Set(keep.members.compactMap(\.serverKey))
        var hasSpare = keep.spareRecord != nil
        var adopted: [Host.ID] = []
        var folds: [Fold] = []
        for record in fold.members {
            if let key = record.serverKey {
                if taken.insert(key).inserted {
                    adopted.append(record.id)
                } else if let into = keep.record(of: key) ?? fold.members.first(where: { $0.serverKey == key && adopted.contains($0.id) }) {
                    folds.append(Fold(from: record.id, into: into.id))
                }
            } else if hasSpare, let spare = keep.spareRecord {
                folds.append(Fold(from: record.id, into: spare.id))
            } else {
                hasSpare = true
                adopted.append(record.id)
            }
        }
        survivors = keep.members.map(\.id) + adopted
        self.folds = folds
        foldedMachineMembers = fold.members.map(\.id)
    }
}

package enum HostMergeFinder {
    package static func proposals(
        machines: [HostMachine],
        trustedKeys: [Host.ID: Set<HostKeyFingerprint>],
        hasNotificationKey: (Host.ID) -> Bool = { _ in false },
        dismissed: Set<String> = []
    ) -> [HostMergeProposal] {
        let keys = machines.map { machine in
            machine.members.reduce(into: Set<HostKeyFingerprint>()) { $0.formUnion(trustedKeys[$1.id] ?? []) }
        }
        var used = Set<Int>()
        var found: [HostMergeProposal] = []
        for first in machines.indices where !used.contains(first) {
            for second in machines.indices where second > first && !used.contains(second) {
                guard sameAccount(machines[first], machines[second]),
                    let shared = keys[first].intersection(keys[second])
                        .sorted(by: { $0.displayString < $1.displayString }).first
                else { continue }
                let firstHasKey = machines[first].members.contains { hasNotificationKey($0.id) }
                let secondHasKey = machines[second].members.contains { hasNotificationKey($0.id) }
                let secondKeeps = secondHasKey && !firstHasKey
                let proposal = HostMergeProposal(
                    keep: secondKeeps ? machines[second] : machines[first],
                    fold: secondKeeps ? machines[first] : machines[second],
                    sharedKey: shared)
                guard !dismissed.contains(proposal.dismissalKey) else { continue }
                found.append(proposal)
                used.insert(first)
                used.insert(second)
                break
            }
        }
        return found
    }

    private static func sameAccount(_ first: HostMachine, _ second: HostMachine) -> Bool {
        let one = first.representative
        let other = second.representative
        return one.username.trimmingCharacters(in: .whitespaces)
            == other.username.trimmingCharacters(in: .whitespaces)
            && one.authMethod == other.authMethod
            && one.certificateProfileID == other.certificateProfileID
    }
}

extension HostStore {
    package func merge(_ plan: HostMergePlan) throws {
        let hosts = self.hosts
        guard let primary = hosts.first(where: { $0.id == plan.survivors.first }) else {
            throw HostStoreError.unknownHost
        }
        let source = primary
        var fallbackPassword: String?
        if source.authMethod == .password {
            for id in plan.foldedMachineMembers where fallbackPassword == nil {
                if let record = hosts.first(where: { $0.id == id }) { fallbackPassword = try password(for: record) }
            }
        }
        for id in plan.survivors {
            guard var record = hosts.first(where: { $0.id == id }) else { throw HostStoreError.unknownHost }
            record.name = plan.name
            record.icon = plan.icon
            record.username = source.username
            record.authMethod = source.authMethod
            record.certificateProfileID = source.certificateProfileID
            record.routes = plan.routes
            let stored = record.authMethod == .password ? try password(for: record) : nil
            try update(record, password: stored == nil ? fallbackPassword : nil)
        }
    }

    package func removeFolded(_ plan: HostMergePlan) throws {
        for fold in plan.folds {
            moveUsageChoice(from: fold.from, to: fold.into)
            try remove(fold.from)
        }
    }
}
