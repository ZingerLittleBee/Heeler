import CryptoKit
import Foundation
import Testing

@testable import Heeler

@Suite("Device key certificate")
struct DeviceKeyCertificateTests {
    /// Real OpenSSH certificate generated with:
    /// `TZ=UTC ssh-keygen -s ca -I heeler-test-vector -n alice,deploy -z 42 -V 20260101000000:20260102000000 user.pub`
    private static let realOpenSSHCertLine =
        "ssh-ed25519-cert-v01@openssh.com "
        + "AAAAIHNzaC1lZDI1NTE5LWNlcnQtdjAxQG9wZW5zc2guY29tAAAAILooqEEvOi5Mo+ExZ86tLffoTa9FNI8g/rUKQybgDOle"
        + "AAAAIB75C2WpfC3nvj+bt4dYQ7So54cwt2fjyg6bb6lX0G5ZAAAAAAAAACoAAAABAAAAEmhlZWxlci10ZXN0LXZlY3RvcgAA"
        + "ABMAAAAFYWxpY2UAAAAGZGVwbG95AAAAAGlVuQAAAAAAaVcKgAAAAAAAAACCAAAAFXBlcm1pdC1YMTEtZm9yd2FyZGluZwAA"
        + "AAAAAAAXcGVybWl0LWFnZW50LWZvcndhcmRpbmcAAAAAAAAAFnBlcm1pdC1wb3J0LWZvcndhcmRpbmcAAAAAAAAACnBlcm1p"
        + "dC1wdHkAAAAAAAAADnBlcm1pdC11c2VyLXJjAAAAAAAAAAAAAAAzAAAAC3NzaC1lZDI1NTE5AAAAIHVSqSud4aK9UV2JJm4Q"
        + "2B65nv6Ni1sp9/DwLE045oqgAAAAUwAAAAtzc2gtZWQyNTUxOQAAAEBzKec2UpSj8nwLfZby2YcmB186mSTcX4saTCuSS9Jj"
        + "5UVSqefssbIg+Ubny/EUCrosRc0iXKt3oej4f/IR5+IH heeler-test"

    @Test func parsesRealOpenSSHCertificateFields() throws {
        let cert = try DeviceKeyCertificate(openSSHLine: Self.realOpenSSHCertLine)

        #expect(cert.serial == 42)
        #expect(cert.keyID == "heeler-test-vector")
        #expect(cert.validPrincipals == ["alice", "deploy"])
        #expect(cert.validAfter == 1_767_225_600)
        #expect(cert.validBefore == 1_767_312_000)
        #expect(cert.publicKeyRaw.count == 32)
        #expect(cert.expiresAt == Date(timeIntervalSince1970: 1_767_312_000))
        #expect(cert.validAfterDate == Date(timeIntervalSince1970: 1_767_225_600))
    }

    @Test func parsesMatchingDeviceKeyCertificateLineWithWhitespace() throws {
        let key = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let line = makeCertificateLine(
            publicKeyRaw: key.privateKey.publicKey.rawRepresentation,
            serial: 7,
            keyID: "alex@phone",
            principals: ["alex", "root"],
            validAfter: 1_000,
            validBefore: 5_000)

        let cert = try DeviceKeyCertificate(openSSHLine: "  \(line)  optional-comment\n", matching: key)

        #expect(cert.serial == 7)
        #expect(cert.keyID == "alex@phone")
        #expect(cert.validPrincipals == ["alex", "root"])
        #expect(cert.publicKeyRaw == key.privateKey.publicKey.rawRepresentation)
    }

    @Test func rejectsCertificateForDifferentDeviceKey() throws {
        let owner = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let other = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let line = makeCertificateLine(publicKeyRaw: owner.privateKey.publicKey.rawRepresentation)

        #expect(throws: DeviceKeyCertificateError.publicKeyMismatch) {
            try DeviceKeyCertificate(openSSHLine: line, matching: other)
        }
    }

    @Test func rejectsHostCertificate() throws {
        let key = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let line = makeCertificateLine(
            publicKeyRaw: key.privateKey.publicKey.rawRepresentation,
            certType: 2)

        #expect(throws: DeviceKeyCertificateError.notUserCertificate(2)) {
            try DeviceKeyCertificate(openSSHLine: line, matching: key)
        }
    }

    @Test func rejectsPlainPublicKeyAndMalformedInputs() throws {
        let key = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())

        #expect(throws: DeviceKeyCertificateError.unsupportedType("ssh-ed25519")) {
            try DeviceKeyCertificate(openSSHLine: key.openSSHPublicKey, matching: key)
        }
        #expect(throws: DeviceKeyCertificateError.invalidFormat) {
            try DeviceKeyCertificate(openSSHLine: "ssh-ed25519-cert-v01@openssh.com", matching: key)
        }
        #expect(throws: DeviceKeyCertificateError.invalidFormat) {
            try DeviceKeyCertificate(openSSHLine: "ssh-ed25519-cert-v01@openssh.com !!!not-base64!!!", matching: key)
        }

        let validBlob = makeCertificateBlob(publicKeyRaw: key.privateKey.publicKey.rawRepresentation)
        #expect(throws: DeviceKeyCertificateError.truncated) {
            try DeviceKeyCertificate(wireBlob: validBlob.dropLast(5), matching: key)
        }
        #expect(throws: DeviceKeyCertificateError.trailingData) {
            try DeviceKeyCertificate(wireBlob: validBlob + Data([0x00]), matching: key)
        }
        #expect(throws: DeviceKeyCertificateError.invalidFormat) {
            let shortKeyBlob = makeCertificateBlob(publicKeyRaw: Data(repeating: 0xAA, count: 31))
            try DeviceKeyCertificate(wireBlob: shortKeyBlob)
        }
    }

    @Test func evaluatesValidityWindowBoundaries() throws {
        let key = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let start: UInt64 = 1_700_000_000
        let end: UInt64 = start + 8 * 3_600
        let cert = try DeviceKeyCertificate(
            wireBlob: makeCertificateBlob(
                publicKeyRaw: key.privateKey.publicKey.rawRepresentation,
                validAfter: start,
                validBefore: end),
            matching: key)

        let before = Date(timeIntervalSince1970: TimeInterval(start - 1))
        let atStart = Date(timeIntervalSince1970: TimeInterval(start))
        let middle = Date(timeIntervalSince1970: TimeInterval(start + 3_600))
        let atEnd = Date(timeIntervalSince1970: TimeInterval(end))
        let afterEnd = Date(timeIntervalSince1970: TimeInterval(end + 60))

        #expect(cert.validity(at: before) == .notYetValid(validAfter: atStart))
        #expect(!cert.isValid(at: before))

        #expect(cert.validity(at: atStart) == .valid)
        #expect(cert.isValid(at: atStart))

        #expect(cert.validity(at: middle) == .valid)
        #expect(cert.isValid(at: middle))

        #expect(cert.validity(at: atEnd) == .expired(expiredAt: atEnd))
        #expect(!cert.isValid(at: atEnd))

        #expect(cert.validity(at: afterEnd) == .expired(expiredAt: atEnd))
        #expect(!cert.isValid(at: afterEnd))
    }

    @Test func openEndedCertificateNeverExpiresOrWarns() throws {
        let key = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let cert = try DeviceKeyCertificate(
            wireBlob: makeCertificateBlob(
                publicKeyRaw: key.privateKey.publicKey.rawRepresentation,
                validAfter: 0,
                validBefore: UInt64.max),
            matching: key)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(cert.validAfterDate == nil)
        #expect(cert.expiresAt == nil)
        #expect(cert.validity(at: now) == .valid)
        #expect(!cert.isExpiringSoon(at: now))
        #expect(cert.expirySummary(at: now) == "No expiration")
    }

    @Test func expiringSoonAdaptsToShortLivedAndLongLivedCertificates() throws {
        let key = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let raw = key.privateKey.publicKey.rawRepresentation

        // Short-lived 8-hour CA certificate: warns in final 20% (1h 36m).
        let shortStart: UInt64 = 1_700_000_000
        let shortEnd: UInt64 = shortStart + 8 * 3_600
        let shortCert = try DeviceKeyCertificate(
            wireBlob: makeCertificateBlob(publicKeyRaw: raw, validAfter: shortStart, validBefore: shortEnd),
            matching: key)

        // Fresh (7h remaining) -> green, not warning yet.
        #expect(!shortCert.isExpiringSoon(at: Date(timeIntervalSince1970: TimeInterval(shortStart + 3_600))))
        // 1h remaining (< 1h 36m) -> expiring soon.
        #expect(shortCert.isExpiringSoon(at: Date(timeIntervalSince1970: TimeInterval(shortEnd - 3_600))))
        // Expired -> not "expiring soon" (it is already expired).
        #expect(!shortCert.isExpiringSoon(at: Date(timeIntervalSince1970: TimeInterval(shortEnd + 1))))

        // Long-lived 30-day certificate: lead time capped at 24h.
        let longStart: UInt64 = 1_700_000_000
        let longEnd: UInt64 = longStart + 30 * 86_400
        let longCert = try DeviceKeyCertificate(
            wireBlob: makeCertificateBlob(publicKeyRaw: raw, validAfter: longStart, validBefore: longEnd),
            matching: key)

        #expect(!longCert.isExpiringSoon(at: Date(timeIntervalSince1970: TimeInterval(longEnd - 48 * 3_600))))
        #expect(longCert.isExpiringSoon(at: Date(timeIntervalSince1970: TimeInterval(longEnd - 12 * 3_600))))
    }

    @Test func extremeTimestampsDoNotOverflow() throws {
        let key = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let raw = key.privateKey.publicKey.rawRepresentation
        let now = Date(timeIntervalSince1970: 1_767_225_600)

        let farFutureCert = try DeviceKeyCertificate(
            wireBlob: makeCertificateBlob(
                publicKeyRaw: raw,
                validAfter: 0,
                validBefore: UInt64.max - 1),
            matching: key)
        #expect(farFutureCert.validity(at: now) == .valid)
        #expect(farFutureCert.expirySummary(at: now).contains("> 99y"))

        let notYetValidFarFuture = try DeviceKeyCertificate(
            wireBlob: makeCertificateBlob(
                publicKeyRaw: raw,
                validAfter: UInt64.max,
                validBefore: UInt64.max),
            matching: key)
        #expect(notYetValidFarFuture.expirySummary(at: now).contains("> 99y"))
        #expect(DeviceKeyCertificate.formatDuration(seconds: .infinity) == "< 1m")
        #expect(DeviceKeyCertificate.formatDuration(seconds: .nan) == "< 1m")
        #expect(DeviceKeyCertificate.formatDuration(seconds: -50) == "< 1m")
    }

    @Test func rejectsMalformedHardeningCases() throws {
        let key = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let raw = key.privateKey.publicKey.rawRepresentation

        #expect(throws: DeviceKeyCertificateError.invalidFormat) {
            _ = try DeviceKeyCertificate(
                wireBlob: makeCertificateBlob(publicKeyRaw: raw, validAfter: 2_000, validBefore: 1_000),
                matching: key)
        }

        #expect(throws: DeviceKeyCertificateError.invalidFormat) {
            _ = try DeviceKeyCertificate(
                wireBlob: makeCertificateBlob(publicKeyRaw: raw, keyID: "bad\0id"),
                matching: key)
        }

        #expect(throws: DeviceKeyCertificateError.invalidFormat) {
            _ = try DeviceKeyCertificate(
                wireBlob: makeCertificateBlob(publicKeyRaw: raw, principals: ["ok", "bad\0user"]),
                matching: key)
        }

        let tooMany = (0..<257).map { "u\($0)" }
        #expect(throws: DeviceKeyCertificateError.invalidFormat) {
            _ = try DeviceKeyCertificate(
                wireBlob: makeCertificateBlob(publicKeyRaw: raw, principals: tooMany),
                matching: key)
        }

        let oversized = Data(repeating: 0x00, count: 65_537)
        #expect(throws: DeviceKeyCertificateError.invalidFormat) {
            _ = try DeviceKeyCertificate(wireBlob: oversized, matching: key)
        }
    }

    @Test func formatsDurationsAndExpirySummaries() throws {
        #expect(DeviceKeyCertificate.formatDuration(seconds: 30) == "< 1m")
        #expect(DeviceKeyCertificate.formatDuration(seconds: 45 * 60) == "45m")
        #expect(DeviceKeyCertificate.formatDuration(seconds: 5 * 3_600 + 12 * 60) == "5h 12m")
        #expect(DeviceKeyCertificate.formatDuration(seconds: 2 * 86_400 + 3 * 3_600) == "2d 3h")

        let key = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let start: UInt64 = 1_700_000_000
        let end: UInt64 = start + 6 * 3_600
        let cert = try DeviceKeyCertificate(
            wireBlob: makeCertificateBlob(
                publicKeyRaw: key.privateKey.publicKey.rawRepresentation,
                validAfter: start,
                validBefore: end),
            matching: key)

        #expect(cert.expirySummary(at: Date(timeIntervalSince1970: TimeInterval(start - 1_800))) == "Valid in 30m")
        #expect(cert.expirySummary(at: Date(timeIntervalSince1970: TimeInterval(start + 2_880))) == "Expires in 5h 12m")
        #expect(cert.expirySummary(at: Date(timeIntervalSince1970: TimeInterval(end + 7_200))) == "Expired 2h ago")

        // DateComponentsFormatter handles singular/plural naturally without manual English strings.
        #expect(DeviceKeyCertificate.formatAccessibleDuration(seconds: 60).contains("1 minute"))
        #expect(DeviceKeyCertificate.formatAccessibleDuration(seconds: 3_600).contains("1 hour"))
        #expect(DeviceKeyCertificate.formatAccessibleDuration(seconds: 86_400).contains("1 day"))
        #expect(DeviceKeyCertificate.formatAccessibleDuration(seconds: 2 * 3_600).contains("2 hours"))
    }

    @Test func hardensMultilinePasteOptionsFramingAndDistantDates() throws {
        let key = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let validLine = makeCertificateLine(
            publicKeyRaw: key.privateKey.publicKey.rawRepresentation,
            validAfter: 1_700_000_000,
            validBefore: 1_700_003_600)

        // Multi-line clipboard pastes must be rejected.
        #expect(throws: DeviceKeyCertificateError.invalidFormat) {
            _ = try DeviceKeyCertificate(openSSHLine: "\(validLine)\nextra-line", matching: key)
        }
        #expect(throws: DeviceKeyCertificateError.invalidFormat) {
            _ = try DeviceKeyCertificate(openSSHLine: "\(validLine)\rextra-line", matching: key)
        }

        // Corrupt criticalOptions framing (claims 100 bytes when only 1 byte follows) must be rejected.
        var badOptions = Data()
        var bogusLen = UInt32(100).bigEndian
        badOptions.append(Data(bytes: &bogusLen, count: 4))
        badOptions.append(Data([0x41]))
        let badBlob = makeCertificateBlob(
            publicKeyRaw: key.privateKey.publicKey.rawRepresentation,
            validAfter: 1_700_000_000,
            validBefore: 1_700_003_600,
            criticalOptions: badOptions)
        #expect(throws: DeviceKeyCertificateError.truncated) {
            _ = try DeviceKeyCertificate(wireBlob: badBlob, matching: key)
        }

        // Extreme Date values (.distantFuture / .distantPast) must not trap UInt64 conversion.
        let cert = try DeviceKeyCertificate(openSSHLine: validLine, matching: key)
        if case .expired = cert.validity(at: .distantFuture) {
            // expected
        } else {
            Issue.record("Expected .expired at Date.distantFuture")
        }
        if case .notYetValid = cert.validity(at: .distantPast) {
            // expected
        } else {
            Issue.record("Expected .notYetValid at Date.distantPast")
        }

        // LocalizedError conformance supplies human-readable messages.
        #expect(DeviceKeyCertificateError.publicKeyMismatch.errorDescription?.isEmpty == false)
        #expect(DeviceKeyCertificateError.notUserCertificate(2).errorDescription?.isEmpty == false)
        #expect(DeviceKeyCertificateError.invalidFormat.errorDescription?.isEmpty == false)
    }
}

func makeCertificateLine(
    publicKeyRaw: Data,
    serial: UInt64 = 1,
    certType: UInt32 = 1,
    keyID: String = "test-cert",
    principals: [String] = ["dev"],
    validAfter: UInt64 = 0,
    validBefore: UInt64 = UInt64.max
) -> String {
    let blob = makeCertificateBlob(
        publicKeyRaw: publicKeyRaw,
        serial: serial,
        certType: certType,
        keyID: keyID,
        principals: principals,
        validAfter: validAfter,
        validBefore: validBefore)
    return "\(DeviceKeyCertificate.algorithm) \(blob.base64EncodedString())"
}

func makeCertificateBlob(
    publicKeyRaw: Data,
    serial: UInt64 = 1,
    certType: UInt32 = 1,
    keyID: String = "test-cert",
    principals: [String] = ["dev"],
    validAfter: UInt64 = 0,
    validBefore: UInt64 = UInt64.max,
    criticalOptions: Data = Data()
) -> Data {
    var out = Data()
    appendSSHString(&out, Data(DeviceKeyCertificate.algorithm.utf8))
    appendSSHString(&out, Data(repeating: 0x11, count: 32))  // nonce
    appendSSHString(&out, publicKeyRaw)
    appendUInt64(&out, serial)
    appendUInt32(&out, certType)
    appendSSHString(&out, Data(keyID.utf8))
    var principalsBlob = Data()
    for principal in principals {
        appendSSHString(&principalsBlob, Data(principal.utf8))
    }
    appendSSHString(&out, principalsBlob)
    appendUInt64(&out, validAfter)
    appendUInt64(&out, validBefore)
    appendSSHString(&out, criticalOptions)  // critical options
    appendSSHString(&out, Data())  // extensions
    appendSSHString(&out, Data())  // reserved
    appendSSHString(&out, Data(repeating: 0x22, count: 16))  // signature key
    appendSSHString(&out, Data(repeating: 0x33, count: 64))  // signature
    return out
}

private func appendUInt32(_ data: inout Data, _ value: UInt32) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}

private func appendUInt64(_ data: inout Data, _ value: UInt64) {
    var big = value.bigEndian
    withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
}

private func appendSSHString(_ data: inout Data, _ payload: Data) {
    appendUInt32(&data, UInt32(payload.count))
    data.append(payload)
}
