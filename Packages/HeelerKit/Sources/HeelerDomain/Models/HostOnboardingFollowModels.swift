import Foundation
import HeelerCore

package enum HostOnboardingCoreFollow {
    package enum Reading: Equatable {
        case notRunning
        case connected
        case other
    }

    package enum Action: Equatable {
        case none
        case runChecks
        case wakeConsole
    }

    package static func reading(_ status: EventsSessionStatus?) -> Reading {
        switch status {
        case .reconnecting(_, _, .herdrCoreNotRunning), .reconnecting(_, _, .tmuxServerNotRunning): .notRunning
        case .connected: .connected
        default: .other
        }
    }

    package static func action(
        afterConsoleReads reading: Reading, serverKind: ServerKind, phase: HostOnboardingStore.Phase,
        coreStart: CoreStartState, reportPassed: Bool, offersStart: Bool
    ) -> Action {
        guard serverKind == .herdrCore || serverKind == .tmux, phase == .finished, coreStart != .running
        else { return .none }
        switch reading {
        case .notRunning: return reportPassed ? .runChecks : .none
        case .connected: return offersStart ? .runChecks : .none
        case .other: return .none
        }
    }

    package static func action(
        afterCoreStart coreStart: CoreStartState, reportPassed: Bool, status: EventsSessionStatus?
    ) -> Action {
        guard reportPassed, case .reconnecting = status else { return .none }
        switch coreStart {
        case .started, .alreadyRunning: return .wakeConsole
        case .idle, .running, .failed: return .none
        }
    }

    package static func action(
        afterTmuxChecks reportPassed: Bool, isWaitingForServer: Bool, serverKind: ServerKind,
        status: EventsSessionStatus?
    ) -> Action {
        guard serverKind == .tmux else { return .none }
        switch status {
        case .failed(.tmuxNotInstalled), .failed(.tmuxUpdateRequired):
            return reportPassed || isWaitingForServer ? .wakeConsole : .none
        case .reconnecting:
            return reportPassed ? .wakeConsole : .none
        default:
            return .none
        }
    }
}

package enum HostOnboardingConsoleRecovery {
    package struct Input: Equatable {
        package let isArmed: Bool
        package let status: EventsSessionStatus?
        package let isManualReconnectInFlight: Bool

        package init(
            isArmed: Bool,
            status: EventsSessionStatus?,
            isManualReconnectInFlight: Bool
        ) {
            self.isArmed = isArmed
            self.status = status
            self.isManualReconnectInFlight = isManualReconnectInFlight
        }
    }

    package enum Action: Equatable {
        case wait
        case disarm
        case retry
    }

    package static func action(for input: Input) -> Action {
        guard input.isArmed, !input.isManualReconnectInFlight else { return .wait }
        switch input.status {
        case .failed, .reconnecting:
            return .retry
        case .connecting:
            return .wait
        case .connected, .suspended, .ended, nil:
            return .disarm
        }
    }
}
