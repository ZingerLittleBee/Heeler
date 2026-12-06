import Foundation

package struct LiveActivityHostSnapshot: Codable, Equatable, Sendable {
    package static let currentVersion = 1

    package var v: Int
    package var hosts: [Entry]

    package struct Entry: Codable, Equatable, Sendable {
        package var id: String
        package var name: String
        package var label: String?

        package init(id: String, name: String, label: String? = nil) {
            self.id = id
            self.name = name
            self.label = label
        }
    }

    package func name(forHostID hostID: String) -> String? {
        hosts.first { $0.id == hostID }?.name
    }

    package func label(forHostID hostID: String) -> String? {
        hosts.first { $0.id == hostID }?.label
    }

    package init(v: Int, hosts: [Entry]) {
        self.v = v
        self.hosts = hosts
    }
}

package struct LiveActivityHostSnapshotStore: Sendable {
    private enum ContainerLocation: Sendable {
        case sharedAppGroup
        case explicit(URL?)
    }

    private var location: ContainerLocation

    package var containerURL: URL? {
        get {
            switch location {
            case .sharedAppGroup: SharedAppGroupContainer.sharedURL
            case .explicit(let url): url
            }
        }
        set {
            location = .explicit(newValue)
        }
    }

    package init() {
        location = .sharedAppGroup
    }

    package init(containerURL: URL?) {
        location = .explicit(containerURL)
    }

    private var fileURL: URL? {
        containerURL?.appendingPathComponent("live-activity-hosts.json")
    }

    package func read() -> LiveActivityHostSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url),
            let snapshot = try? JSONDecoder().decode(LiveActivityHostSnapshot.self, from: data),
            snapshot.v == LiveActivityHostSnapshot.currentVersion
        else { return nil }
        return snapshot
    }

    package func write(_ snapshot: LiveActivityHostSnapshot) {
        guard var url = fileURL, let data = try? JSONEncoder().encode(snapshot) else { return }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        } catch {
            return
        }
    }
}
