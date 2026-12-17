import Foundation
import Testing

import HeelerDomain

@Suite("Pairing scanner policy")
struct PairingScannerPolicyTests {
    @Test func selectsBackendFromVisionKitAndCameraAvailability() {
        #expect(
            PairingScannerPolicy.backend(isDataScannerSupported: true, hasVideoCamera: true)
                == .visionKit)
        #expect(
            PairingScannerPolicy.backend(isDataScannerSupported: true, hasVideoCamera: false)
                == .visionKit)
        #expect(
            PairingScannerPolicy.backend(isDataScannerSupported: false, hasVideoCamera: true)
                == .avCapture)
        #expect(
            PairingScannerPolicy.backend(isDataScannerSupported: false, hasVideoCamera: false)
                == .unavailable)
    }

    @Test func resolvesCameraAccessAcrossBackendsAndFailures() {
        #expect(
            PairingScannerPolicy.resolveCameraAccess(
                backend: .unavailable, authorization: .authorized) == .unavailable)
        #expect(
            PairingScannerPolicy.resolveCameraAccess(
                backend: .unavailable, authorization: .notDetermined) == .unavailable)
        #expect(
            PairingScannerPolicy.resolveCameraAccess(
                backend: .avCapture, authorization: .notDetermined) == .needsPermission)
        #expect(
            PairingScannerPolicy.resolveCameraAccess(
                backend: .avCapture, authorization: .authorized) == .authorized)
        #expect(
            PairingScannerPolicy.resolveCameraAccess(
                backend: .avCapture, authorization: .denied) == .denied)
        #expect(
            PairingScannerPolicy.resolveCameraAccess(
                backend: .avCapture, authorization: .restricted) == .denied)
        #expect(
            PairingScannerPolicy.resolveCameraAccess(
                backend: .visionKit, authorization: .authorized, sessionFailed: true)
                == .unavailable)
        #expect(
            PairingScannerPolicy.resolveCameraAccess(
                backend: .avCapture, authorization: .authorized, sessionFailed: true)
                == .unavailable)
    }

    @Test func selectsStandardPasteButtonOnMacRuntimesOnly() {
        #expect(
            PairingScannerPolicy.pasteControlMode(isiOSAppOnMac: false, isMacCatalyst: false)
                == .pasteButton)
        #expect(
            PairingScannerPolicy.pasteControlMode(isiOSAppOnMac: true, isMacCatalyst: false)
                == .standardButton)
        #expect(
            PairingScannerPolicy.pasteControlMode(isiOSAppOnMac: false, isMacCatalyst: true)
                == .standardButton)
        #expect(
            PairingScannerPolicy.pasteControlMode(isiOSAppOnMac: true, isMacCatalyst: true)
                == .standardButton)
    }

    @Test func deduplicatorSuppressesRapidDuplicatePayloads() {
        var deduplicator = PairingScanDeduplicator(cooldown: 1.5)

        let empty = deduplicator.shouldAccept("", at: 10.0)
        #expect(!empty)
        let whitespace = deduplicator.shouldAccept("  \n ", at: 10.0)
        #expect(!whitespace)
        let first = deduplicator.shouldAccept("qr-one", at: 10.0)
        #expect(first)
        let duplicateSoon = deduplicator.shouldAccept("qr-one", at: 10.4)
        #expect(!duplicateSoon)
        let trimmedDuplicate = deduplicator.shouldAccept("  qr-one\n", at: 11.4)
        #expect(!trimmedDuplicate)
        let different = deduplicator.shouldAccept("qr-two", at: 11.4)
        #expect(different)
        let previousBeforeCooldown = deduplicator.shouldAccept("qr-one", at: 11.45)
        #expect(!previousBeforeCooldown)
        let afterCooldown = deduplicator.shouldAccept("qr-one", at: 11.5)
        #expect(afterCooldown)
        let secondStillSuppressed = deduplicator.shouldAccept("qr-two", at: 11.5)
        #expect(!secondStillSuppressed)
    }

    @Test func deduplicatorSuppressesMultiplePayloadsInSameFrame() {
        var deduplicator = PairingScanDeduplicator(cooldown: 1.5)

        let firstA = deduplicator.shouldAccept("qr-a", at: 10.0)
        #expect(firstA)
        let firstB = deduplicator.shouldAccept("qr-b", at: 10.0)
        #expect(firstB)
        let nextFrameA = deduplicator.shouldAccept("qr-a", at: 10.03)
        #expect(!nextFrameA)
        let nextFrameB = deduplicator.shouldAccept("qr-b", at: 10.03)
        #expect(!nextFrameB)
        let afterCooldownA = deduplicator.shouldAccept("qr-a", at: 11.5)
        #expect(afterCooldownA)
        let afterCooldownB = deduplicator.shouldAccept("qr-b", at: 11.5)
        #expect(afterCooldownB)
    }

    @Test func deduplicatorDoesNotLockOutIfTimestampMovesBackward() {
        var deduplicator = PairingScanDeduplicator(cooldown: 1.5)

        let first = deduplicator.shouldAccept("qr-one", at: 10.0)
        #expect(first)
        let backward = deduplicator.shouldAccept("qr-one", at: 9.0)
        #expect(backward)
    }
}
