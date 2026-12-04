import Foundation

package enum TerminalRunningCount {
    package static func text(_ count: Int) -> String {
        String(
            localized: "Terminals running count", defaultValue: "\(count) running",
            comment: "Shells running a command in a collapsed Workspace or Host of the Terminals list.")
    }
}

