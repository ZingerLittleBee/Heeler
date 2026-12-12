import Foundation

package enum HostSortOrder: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case manual
    case nameAscending
    case nameDescending

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .manual: String(localized: "Manual")
        case .nameAscending: String(localized: "Name (A–Z)")
        case .nameDescending: String(localized: "Name (Z–A)")
        }
    }

    package static func orderedMachines(
        _ machines: [HostMachine],
        by sortOrder: HostSortOrder,
        manualOrder: [Host.ID] = []
    ) -> [HostMachine] {
        switch sortOrder {
        case .manual:
            guard !manualOrder.isEmpty else { return machines }
            let positions = Dictionary(
                manualOrder.enumerated().map { ($1, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            return machines.enumerated().sorted { lhs, rhs in
                let lhsRank = lhs.element.members.compactMap { positions[$0.id] }.min()
                let rhsRank = rhs.element.members.compactMap { positions[$0.id] }.min()
                switch (lhsRank, rhsRank) {
                case (let left?, let right?):
                    return left != right ? left < right : lhs.offset < rhs.offset
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                case (nil, nil):
                    return lhs.offset < rhs.offset
                }
            }.map(\.element)
        case .nameAscending:
            return machines.sorted { lhs, rhs in
                compareByName(lhs, rhs, ascending: true)
            }
        case .nameDescending:
            return machines.sorted { lhs, rhs in
                compareByName(lhs, rhs, ascending: false)
            }
        }
    }

    package static func orderedHosts(
        _ hosts: [Host],
        by sortOrder: HostSortOrder,
        manualOrder: [Host.ID] = []
    ) -> [Host] {
        if sortOrder == .manual, manualOrder.isEmpty {
            return hosts
        }
        return orderedMachines(
            HostMachine.grouped(hosts),
            by: sortOrder,
            manualOrder: manualOrder
        ).flatMap(\.members)
    }

    private static func compareByName(
        _ lhs: HostMachine,
        _ rhs: HostMachine,
        ascending: Bool
    ) -> Bool {
        let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
        if nameOrder != .orderedSame {
            return ascending ? nameOrder == .orderedAscending : nameOrder == .orderedDescending
        }
        let summaryOrder = lhs.connectionSummary.localizedStandardCompare(rhs.connectionSummary)
        if summaryOrder != .orderedSame {
            return summaryOrder == .orderedAscending
        }
        return lhs.representative.id.uuidString < rhs.representative.id.uuidString
    }
}
