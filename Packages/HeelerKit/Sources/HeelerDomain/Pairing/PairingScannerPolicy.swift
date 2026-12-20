import Foundation

package enum PairingScannerBackend: Equatable, Sendable {
    case visionKit
    case avCapture
    case unavailable
}

package enum PairingCameraAuthorization: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

package enum PairingCameraAccess: Equatable, Sendable {
    case undetermined
    case needsPermission
    case authorized
    case denied
    case unavailable
}

package enum PairingPasteControlMode: Equatable, Sendable {
    case pasteButton
    case standardButton
}

package enum PairingScannerPolicy {
    package static func backend(
        isDataScannerSupported: Bool,
        hasVideoCamera: Bool
    ) -> PairingScannerBackend {
        if isDataScannerSupported { return .visionKit }
        return hasVideoCamera ? .avCapture : .unavailable
    }

    package static func resolveCameraAccess(
        backend: PairingScannerBackend,
        authorization: PairingCameraAuthorization,
        sessionFailed: Bool = false
    ) -> PairingCameraAccess {
        guard !sessionFailed, backend != .unavailable else {
            return .unavailable
        }
        return switch authorization {
        case .authorized: .authorized
        case .notDetermined: .needsPermission
        case .denied, .restricted: .denied
        }
    }

    package static func pasteControlMode(
        isiOSAppOnMac: Bool,
        isMacCatalyst: Bool
    ) -> PairingPasteControlMode {
        (isiOSAppOnMac || isMacCatalyst) ? .standardButton : .pasteButton
    }

    package static var currentPasteControlMode: PairingPasteControlMode {
        #if targetEnvironment(macCatalyst)
        pasteControlMode(
            isiOSAppOnMac: ProcessInfo.processInfo.isiOSAppOnMac, isMacCatalyst: true)
        #elseif os(iOS)
        pasteControlMode(
            isiOSAppOnMac: ProcessInfo.processInfo.isiOSAppOnMac, isMacCatalyst: false)
        #else
        pasteControlMode(isiOSAppOnMac: false, isMacCatalyst: false)
        #endif
    }
}

package struct PairingScanDeduplicator: Sendable {
    private let cooldown: TimeInterval
    private var lastAcceptedAt: [String: TimeInterval] = [:]

    package init(cooldown: TimeInterval = 1.5) {
        self.cooldown = cooldown
    }

    package mutating func shouldAccept(_ payload: String, at timestamp: TimeInterval) -> Bool {
        let trimmed = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        lastAcceptedAt = lastAcceptedAt.filter {
            timestamp >= $0.value && timestamp - $0.value < cooldown
        }
        guard lastAcceptedAt[trimmed] == nil else { return false }
        lastAcceptedAt[trimmed] = timestamp
        return true
    }
}
