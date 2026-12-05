import Foundation

package struct TerminalRunningCommands {
    package static let delay: Duration = .seconds(1)

    private var busySince: [ConsoleTerminal.ID: ContinuousClock.Instant] = [:]

    package init() {}

    package mutating func settle(
        _ terminals: [ConsoleTerminal], now: ContinuousClock.Instant
    ) -> (terminals: [ConsoleTerminal], nextCheck: ContinuousClock.Instant?) {
        var stillBusy: [ConsoleTerminal.ID: ContinuousClock.Instant] = [:]
        var nextCheck: ContinuousClock.Instant?
        let settled = terminals.map { terminal in
            var terminal = terminal
            guard let command = terminal.foregroundCommand else {
                terminal.runningCommand = nil
                return terminal
            }
            let since = busySince[terminal.id] ?? now
            stillBusy[terminal.id] = since
            let due = since + Self.delay
            if due <= now {
                terminal.runningCommand = command
            } else {
                terminal.runningCommand = nil
                nextCheck = min(nextCheck ?? due, due)
            }
            return terminal
        }
        busySince = stillBusy
        return (settled, nextCheck)
    }
}
