import Foundation

package enum HostFilesFailure: Equatable, Sendable {
    case unavailable
    case missing
    case denied
    case other(String)

    private static let noSuchFile: UInt64 = 2
    private static let permissionDenied: UInt64 = 3

    package init(_ error: any Error) {
        switch error {
        case TransportError.hostFeatureUnavailable:
            self = .unavailable
        case TransportError.hostFileUnreadable(Self.noSuchFile):
            self = .missing
        case TransportError.hostFileUnreadable(Self.permissionDenied):
            self = .denied
        case TransportError.hostFileUnreadable(let status):
            self = .other(String(localized: "The Host refused the read (SFTP status \(status))."))
        case TransportError.hostFileTimedOut, TransportError.timedOut:
            self = .other(String(localized: "The Host did not answer in time."))
        case TransportError.channelFailed:
            self = .other(String(localized: "The connection to the Host dropped."))
        case let error as TransportError:
            self = .other(error.presentation.message)
        default:
            self = .other(error.localizedDescription)
        }
    }

    package var fileMessage: String {
        switch self {
        case .unavailable: String(localized: "This Host's SSH server offers no SFTP, which Files reads through.")
        case .missing: String(localized: "This file is no longer on the Host.")
        case .denied: String(localized: "The Host's account is not allowed to read this file.")
        case .other(let message): message
        }
    }

    package static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if case TransportError.cancelled = error { return true }
        return false
    }
}
