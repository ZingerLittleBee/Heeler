import Foundation
import Observation
import HeelerCore

@MainActor
@Observable
package final class WorkspaceDirectories {
    package var connection: HostMachine.Connection? {
        didSet {
            if connection != oldValue { reload() }
        }
    }
    package private(set) var saved: [String] = []
    package private(set) var recent: [String] = []

    @ObservationIgnored private let recents: RecentLaunchStore

    package init(recents: RecentLaunchStore, connection: HostMachine.Connection? = nil) {
        self.recents = recents
        self.connection = connection
        reload()
    }

    package var isEmpty: Bool { saved.isEmpty && recent.isEmpty }

    package func isSaved(_ path: String) -> Bool {
        saved.contains(path)
    }

    package func use(_ path: String) {
        update { recents.useDirectory(path, for: $0) }
    }

    package func save(_ path: String) {
        update { recents.saveDirectory(path, for: $0) }
    }

    package func unsave(_ path: String) {
        update { recents.unsaveDirectory(path, for: $0) }
    }

    package func forgetRecent(_ path: String) {
        update { recents.forgetRecentDirectory(path, for: $0) }
    }

    private func update(_ change: (HostMachine.Connection) -> Void) {
        guard let connection else { return }
        change(connection)
        reload()
    }

    private func reload() {
        let remembered = connection.map(recents.directories(for:)) ?? RecentLaunchStore.RememberedDirectories()
        saved = remembered.saved
        recent = remembered.recent
    }
}
