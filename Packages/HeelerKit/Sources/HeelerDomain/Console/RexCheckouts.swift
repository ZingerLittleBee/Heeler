import HeelerCore
import HeelerTransport

package struct RexCheckouts: Sendable, Equatable {
    package enum Place: Sendable, Equatable {
        case checkout(HostCheckout)
        case unanswered(String)
        case folder
        case unread
    }

    private var checkouts: [String: HostCheckout] = [:]
    private var folders: Set<String> = []

    package init() {}

    package subscript(path: String) -> HostCheckout? { checkouts[path] }

    package func place(of session: RexInventory.Session) -> Place {
        for terminal in session.terminals {
            if terminal.details.awaitsForeground { return .unread }
            guard let directory = terminal.details.directory, !directory.isEmpty, directory != session.home,
                RemoteFilePath.isAcceptable(directory), !folders.contains(directory)
            else { continue }
            return checkouts[directory].map(Place.checkout) ?? .unanswered(directory)
        }
        return .folder
    }

    package func unansweredDirectories(in inventory: RexInventory) -> [String] {
        Set(
            inventory.sessions.compactMap { session in
                guard case .unanswered(let directory) = place(of: session) else { return nil }
                return directory
            }
        ).sorted()
    }

    package mutating func note(_ answers: [String: HostCheckout], for asked: [String]) {
        for directory in asked {
            guard let checkout = answers[directory] else {
                folders.insert(directory)
                continue
            }
            note(checkout, at: directory)
        }
    }

    package mutating func note(_ checkout: HostCheckout, at directory: String) {
        for path in [directory, checkout.root] {
            checkouts[path] = checkout
            folders.remove(path)
        }
    }

    package mutating func forget(_ path: String) {
        checkouts[path] = nil
        folders.remove(path)
    }

    package mutating func forgetFolders() {
        folders = []
    }
}
