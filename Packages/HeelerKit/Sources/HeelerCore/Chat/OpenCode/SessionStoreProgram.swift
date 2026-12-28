import Foundation

package enum SessionStoreProgram: Sendable {
    case opencode
    case grok

    var busyDatabase: String {
        switch self {
        case .opencode: String(localized: "OpenCode's database is busy.")
        case .grok: String(localized: "Grok Build's database is busy.")
        }
    }

    var unopenedDatabase: String {
        switch self {
        case .opencode: String(localized: "OpenCode's database couldn't be opened.")
        case .grok: String(localized: "Grok Build's database couldn't be opened.")
        }
    }

    var unreadableDatabase: String {
        switch self {
        case .opencode: String(localized: "OpenCode's database file isn't one Chat can read.")
        case .grok: String(localized: "Grok Build's database file isn't one Chat can read.")
        }
    }

    func readerExit(_ status: Int32) -> String {
        switch self {
        case .opencode: String(localized: "OpenCode's database reader exited with status \(status).")
        case .grok: String(localized: "Grok Build's database reader exited with status \(status).")
        }
    }
}
