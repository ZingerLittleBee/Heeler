import Foundation

/// Which live scanner implementation `PairingScanView` uses.
package enum PairingScannerBackend: Equatable, Sendable {
    case visionKit
    case avCapture
    case unavailable
}

/// Normalized camera authorization states used by `PairingScannerPolicy`.
package enum PairingCameraAuthorization: Equatable, Sendable {
    case notDetermined
    case authorized
    case denied
    case restricted
}

/// View-layer camera access state for `PairingScanView`.
package enum PairingCameraAccess: Equatable, Sendable {
    case undetermined
    case needsPermission
    case authorized
    case denied
    case unavailable
}

/// Which paste control renders on the current runtime.
package enum PairingPasteControlMode: Equatable, Sendable {
    /// Zero-prompt system `PasteButton` / `UIPasteControl` (iOS and iPadOS).
    case pasteButton
    /// Standard button reading `UIPasteboard.general.string` (macOS).
    case standardButton
}

package enum PairingScannerPolicy {
    /// Prefers VisionKit when supported, falls back to AVFoundation when a
    /// video camera exists (for example a Mac webcam under Designed for iPad),
    /// and otherwise reports unavailable.
    package static func backend(
        isDataScannerSupported: Bool,
        hasVideoCamera: Bool
    ) -> PairingScannerBackend {
        if isDataScannerSupported { return .visionKit }
        return hasVideoCamera ? .avCapture : .unavailable
    }

    /// Maps backend capability, authorization status, and session failure
    /// into the state shown by `PairingScanView`.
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

    /// Uses a standard button on macOS (Designed for iPad or Mac Catalyst),
    /// where `UIPasteControl` can fail to render.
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

/// Drops repeated scans of the same QR payload inside a short cooldown so
/// continuous `AVCaptureMetadataOutput` callbacks do not spam parse errors.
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
