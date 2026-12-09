import CryptoKit
import Foundation

package enum DeviceKeyCertificateError: LocalizedError, Equatable, Sendable {
    case invalidFormat
    case unsupportedType(String)
    case notUserCertificate(UInt32)
    case truncated
    case trailingData
    case publicKeyMismatch

    package var errorDescription: String? {
        switch self {
        case .publicKeyMismatch:
            String(localized: "This certificate was signed for a different public key, not this Device Key.")
        case .notUserCertificate:
            String(localized: "This is a host certificate, not a user certificate.")
        case .unsupportedType:
            String(localized: "Only Ed25519 OpenSSH user certificates (ssh-ed25519-cert-v01@openssh.com) are supported.")
        case .invalidFormat, .truncated, .trailingData:
            String(localized: "Could not read an OpenSSH user certificate from that text.")
        }
    }
}

/// Parses and validates an OpenSSH `ssh-ed25519-cert-v01@openssh.com` user
/// certificate (`PROTOCOL.certkeys`) bound to a local Ed25519 `DeviceKey`.
package struct DeviceKeyCertificate: Sendable, Equatable {
    package enum Validity: Equatable, Sendable {
        case valid
        case notYetValid(validAfter: Date)
        case expired(expiredAt: Date)
    }

    package static let algorithm = "ssh-ed25519-cert-v01@openssh.com"
    private static let userCertType: UInt32 = 1
    private static let maxExpiringSoonLead: TimeInterval = 24 * 60 * 60
    private static let defaultExpiringSoonLead: TimeInterval = 60 * 60
    private static let maxWireBlobBytes = 65_536
    private static let maxPrincipals = 256
    private static let maxDisplaySeconds: Double = 365.0 * 99.0 * 86_400.0

    package let wireBlob: Data
    package let publicKeyRaw: Data
    package let serial: UInt64
    package let keyID: String
    package let validPrincipals: [String]
    package let validAfter: UInt64
    package let validBefore: UInt64

    package init(openSSHLine: String, matching deviceKey: DeviceKey? = nil) throws {
        let trimmed = openSSHLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("\n"), !trimmed.contains("\r") else {
            throw DeviceKeyCertificateError.invalidFormat
        }
        let fields = trimmed.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 2 else {
            throw DeviceKeyCertificateError.invalidFormat
        }
        let prefix = String(fields[0])
        guard prefix == Self.algorithm else {
            throw DeviceKeyCertificateError.unsupportedType(prefix)
        }
        guard let blob = Data(base64Encoded: String(fields[1])) else {
            throw DeviceKeyCertificateError.invalidFormat
        }
        try self.init(wireBlob: blob, matching: deviceKey)
    }

    package init(wireBlob: Data, matching deviceKey: DeviceKey? = nil) throws {
        guard wireBlob.count <= Self.maxWireBlobBytes else {
            throw DeviceKeyCertificateError.invalidFormat
        }
        var reader = WireReader(wireBlob)
        let certTypeName = try reader.readUTF8String()
        guard certTypeName == Self.algorithm else {
            throw DeviceKeyCertificateError.unsupportedType(certTypeName)
        }
        _ = try reader.readString()  // nonce
        let rawKey = try reader.readString()
        guard rawKey.count == 32 else {
            throw DeviceKeyCertificateError.invalidFormat
        }
        if let deviceKey, rawKey != deviceKey.privateKey.publicKey.rawRepresentation {
            throw DeviceKeyCertificateError.publicKeyMismatch
        }
        let serial = try reader.readUInt64()
        let certType = try reader.readUInt32()
        guard certType == Self.userCertType else {
            throw DeviceKeyCertificateError.notUserCertificate(certType)
        }
        let keyID = try reader.readUTF8String()
        guard !keyID.utf8.contains(0) else {
            throw DeviceKeyCertificateError.invalidFormat
        }
        let principalsBlob = try reader.readString()
        var principalsReader = WireReader(principalsBlob)
        var principals: [String] = []
        while !principalsReader.isAtEnd {
            guard principals.count < Self.maxPrincipals else {
                throw DeviceKeyCertificateError.invalidFormat
            }
            let principal = try principalsReader.readUTF8String()
            guard !principal.utf8.contains(0) else {
                throw DeviceKeyCertificateError.invalidFormat
            }
            principals.append(principal)
        }
        let validAfter = try reader.readUInt64()
        let validBefore = try reader.readUInt64()
        guard validAfter <= validBefore else {
            throw DeviceKeyCertificateError.invalidFormat
        }
        let criticalOptionsBlob = try reader.readString()
        try Self.validateNameValuePairs(criticalOptionsBlob)
        let extensionsBlob = try reader.readString()
        try Self.validateNameValuePairs(extensionsBlob)
        let reserved = try reader.readString()
        guard reserved.isEmpty else {
            throw DeviceKeyCertificateError.invalidFormat
        }
        let signatureKey = try reader.readString()
        let signature = try reader.readString()
        guard !signatureKey.isEmpty, !signature.isEmpty else {
            throw DeviceKeyCertificateError.invalidFormat
        }
        guard reader.isAtEnd else {
            throw DeviceKeyCertificateError.trailingData
        }

        self.wireBlob = wireBlob
        self.publicKeyRaw = rawKey
        self.serial = serial
        self.keyID = keyID
        self.validPrincipals = principals
        self.validAfter = validAfter
        self.validBefore = validBefore
    }

    /// Lower bound of the certificate's validity window, or `nil` when open-ended (`0`).
    package var validAfterDate: Date? {
        validAfter == 0 ? nil : Date(timeIntervalSince1970: TimeInterval(validAfter))
    }

    /// Upper bound of the certificate's validity window, or `nil` when open-ended (`UInt64.max`).
    package var expiresAt: Date? {
        validBefore == UInt64.max ? nil : Date(timeIntervalSince1970: TimeInterval(validBefore))
    }

    private static func validateNameValuePairs(_ blob: Data) throws {
        var reader = WireReader(blob)
        var count = 0
        while !reader.isAtEnd {
            guard count < maxPrincipals else {
                throw DeviceKeyCertificateError.invalidFormat
            }
            let name = try reader.readUTF8String()
            guard !name.isEmpty, !name.utf8.contains(0) else {
                throw DeviceKeyCertificateError.invalidFormat
            }
            _ = try reader.readString()
            count += 1
        }
    }

    /// Evaluates the certificate's validity window (`validAfter <= now < validBefore`) at `date`.
    package func validity(at date: Date = Date()) -> Validity {
        let rawSeconds = floor(date.timeIntervalSince1970)
        let now: UInt64
        if !rawSeconds.isFinite || rawSeconds <= 0 {
            now = 0
        } else if rawSeconds >= 18_446_744_073_709_549_568.0 {
            now = UInt64.max
        } else {
            now = UInt64(rawSeconds)
        }
        if now < validAfter {
            return .notYetValid(validAfter: Date(timeIntervalSince1970: TimeInterval(validAfter)))
        }
        if now >= validBefore {
            return .expired(expiredAt: Date(timeIntervalSince1970: TimeInterval(validBefore)))
        }
        return .valid
    }

    package func isValid(at date: Date = Date()) -> Bool {
        validity(at: date) == .valid
    }

    /// True when the certificate is currently valid but nearing expiry: within
    /// 20% of its total lifetime (capped at 24 hours), or within 1 hour when no
    /// start time was set. Short-lived CA certificates (e.g. 8–12 hours) stay
    /// green when freshly issued instead of warning immediately.
    package func isExpiringSoon(at date: Date = Date()) -> Bool {
        guard validity(at: date) == .valid, let expiresAt else { return false }
        let remaining = expiresAt.timeIntervalSince(date)
        guard remaining > 0 else { return false }
        let threshold: TimeInterval
        if validAfter > 0, validBefore > validAfter {
            let lifetime = TimeInterval(validBefore - validAfter)
            threshold = min(Self.maxExpiringSoonLead, lifetime * 0.2)
        } else {
            threshold = Self.defaultExpiringSoonLead
        }
        return remaining <= threshold
    }

    /// Short, locale-aware date and time for certificate timestamps in UI and errors.
    package static func formatTimestamp(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }

    /// Concise relative countdown/elapsed label (e.g. "5h 12m", "45m", "< 1m").
    package static func formatDuration(seconds rawSeconds: TimeInterval) -> String {
        guard rawSeconds.isFinite, rawSeconds > 0 else {
            return String(localized: "< 1m")
        }
        if rawSeconds >= Self.maxDisplaySeconds {
            return String(localized: "> 99y")
        }
        let seconds = Int(rawSeconds.rounded(.down))
        if seconds < 60 {
            return String(localized: "< 1m")
        }
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        if days > 0 {
            return hours > 0
                ? String(localized: "\(days)d \(hours)h")
                : String(localized: "\(days)d")
        }
        if hours > 0 {
            return minutes > 0
                ? String(localized: "\(hours)h \(minutes)m")
                : String(localized: "\(hours)h")
        }
        return String(localized: "\(minutes)m")
    }

    /// Spoken VoiceOver duration (e.g. "5 hours, 12 minutes") using Foundation pluralization.
    package static func formatAccessibleDuration(seconds rawSeconds: TimeInterval) -> String {
        guard rawSeconds.isFinite, rawSeconds > 0 else {
            return String(localized: "less than 1 minute")
        }
        if rawSeconds >= Self.maxDisplaySeconds {
            return String(localized: "more than 99 years")
        }
        let seconds = Int(rawSeconds.rounded(.down))
        if seconds < 60 {
            return String(localized: "less than 1 minute")
        }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 2
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3_600
        let minutes = (seconds % 3_600) / 60
        var components = DateComponents()
        if days > 0 {
            formatter.allowedUnits = hours > 0 ? [.day, .hour] : [.day]
            components.day = days
            if hours > 0 { components.hour = hours }
        } else if hours > 0 {
            formatter.allowedUnits = minutes > 0 ? [.hour, .minute] : [.hour]
            components.hour = hours
            if minutes > 0 { components.minute = minutes }
        } else {
            formatter.allowedUnits = [.minute]
            components.minute = minutes
        }
        return formatter.string(from: components) ?? formatDuration(seconds: rawSeconds)
    }

    /// Spoken VoiceOver status string matching `expirySummary(at:)`.
    package func expiryAccessibilitySummary(at date: Date = Date()) -> String {
        switch validity(at: date) {
        case .valid:
            guard let expiresAt else {
                return String(localized: "No expiration")
            }
            let remaining = Self.formatAccessibleDuration(seconds: expiresAt.timeIntervalSince(date))
            return String(localized: "Expires in \(remaining)")
        case .notYetValid(let validAfter):
            let until = Self.formatAccessibleDuration(seconds: validAfter.timeIntervalSince(date))
            return String(localized: "Valid in \(until)")
        case .expired(let expiredAt):
            let elapsed = Self.formatAccessibleDuration(seconds: date.timeIntervalSince(expiredAt))
            return String(localized: "Expired \(elapsed) ago")
        }
    }

    /// Compact single-line status string for detail rows and badges.
    package func expirySummary(at date: Date = Date()) -> String {
        switch validity(at: date) {
        case .valid:
            guard let expiresAt else {
                return String(localized: "No expiration")
            }
            let remaining = Self.formatDuration(seconds: expiresAt.timeIntervalSince(date))
            return String(localized: "Expires in \(remaining)")
        case .notYetValid(let validAfter):
            let until = Self.formatDuration(seconds: validAfter.timeIntervalSince(date))
            return String(localized: "Valid in \(until)")
        case .expired(let expiredAt):
            let elapsed = Self.formatDuration(seconds: date.timeIntervalSince(expiredAt))
            return String(localized: "Expired \(elapsed) ago")
        }
    }
}

private struct WireReader {
    private let bytes: [UInt8]
    private var offset = 0

    init(_ data: Data) {
        self.bytes = Array(data)
    }

    var isAtEnd: Bool { offset == bytes.count }

    mutating func readUInt32() throws -> UInt32 {
        guard bytes.count - offset >= 4 else { throw DeviceKeyCertificateError.truncated }
        let value =
            (UInt32(bytes[offset]) << 24)
            | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8)
            | UInt32(bytes[offset + 3])
        offset += 4
        return value
    }

    mutating func readUInt64() throws -> UInt64 {
        let hi = UInt64(try readUInt32())
        let lo = UInt64(try readUInt32())
        return (hi << 32) | lo
    }

    mutating func readString() throws -> Data {
        let rawLength = try readUInt32()
        guard let length = Int(exactly: rawLength), bytes.count - offset >= length else {
            throw DeviceKeyCertificateError.truncated
        }
        let slice = Data(bytes[offset..<(offset + length)])
        offset += length
        return slice
    }

    mutating func readUTF8String() throws -> String {
        let data = try readString()
        guard let str = String(data: data, encoding: .utf8) else {
            throw DeviceKeyCertificateError.invalidFormat
        }
        return str
    }
}
