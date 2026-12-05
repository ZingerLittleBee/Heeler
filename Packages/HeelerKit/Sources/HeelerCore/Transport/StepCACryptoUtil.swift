import CryptoKit
import Foundation
import Security

package enum StepCACryptoUtil {
    package enum CryptoError: Error, Equatable, Sendable {
        case randomGenerationFailed(OSStatus)
    }

    package static func randomBytes(count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            throw CryptoError.randomGenerationFailed(status)
        }
        return Data(bytes)
    }

    package static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Strictly decodes unpadded Base64URL (RFC 4648 §5), rejecting standard Base64 `+`, `/`, or `=`.
    package static func base64URLDecode(_ string: String) -> Data? {
        guard !string.isEmpty else { return Data() }
        if string.contains("+") || string.contains("/") || string.contains("=") {
            return nil
        }
        var s = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = s.count % 4
        if rem == 1 { return nil }
        if rem > 0 { s += String(repeating: "=", count: 4 - rem) }
        return Data(base64Encoded: s)
    }

    package static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    package static func sha256Base64URL(_ data: Data) -> String {
        base64URLEncode(Data(SHA256.hash(data: data)))
    }

    package static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }

    /// Strict RFC 3986 unreserved-character percent-encoding for `application/x-www-form-urlencoded`.
    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    package static func formEncodedBody(_ pairs: [(String, String)]) -> Data {
        let encoded = pairs.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: rfc3986Unreserved) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        return Data(encoded.utf8)
    }

    /// Parses all valid X.509 PEM certificate blocks from a PEM bundle (validating each via Security.framework).
    package static func decodePEMCertificates(_ pem: String) -> [Data] {
        let begin = "-----BEGIN CERTIFICATE-----"
        let end = "-----END CERTIFICATE-----"
        var certs: [Data] = []
        var searchRange = pem.startIndex..<pem.endIndex
        while let startRange = pem.range(of: begin, range: searchRange),
              let endRange = pem.range(of: end, range: startRange.upperBound..<pem.endIndex)
        {
            let body = pem[startRange.upperBound..<endRange.lowerBound]
                .components(separatedBy: .whitespacesAndNewlines)
                .joined()
            if let der = Data(base64Encoded: body),
               SecCertificateCreateWithData(nil, der as CFData) != nil
            {
                certs.append(der)
            }
            searchRange = endRange.upperBound..<pem.endIndex
        }
        return certs
    }

    /// Decodes the JSON payload of a strict 3-part JWS (`header.payload.signature`)
    /// with a valid signed header (`alg` present and never `"none"`) and non-empty signature.
    package static func decodeJWTPayload(_ jwt: String) -> [String: Any]? {
        let parts = jwt.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              !parts[0].isEmpty,
              !parts[1].isEmpty,
              !parts[2].isEmpty,
              let headerData = base64URLDecode(String(parts[0])),
              let header = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              let alg = header["alg"] as? String,
              !alg.isEmpty,
              alg.lowercased() != "none",
              let payloadData = base64URLDecode(String(parts[1])),
              let json = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any]
        else {
            return nil
        }
        return json
    }

    /// Strips control characters and caps length for error strings returned by remote CAs/IdPs.
    package static func sanitizeRemoteError(_ raw: String?, maxLength: Int = 300) -> String? {
        guard let raw else { return nil }
        let scalars = raw.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) || scalar == " "
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.count <= maxLength {
            return cleaned
        }
        return String(cleaned.prefix(maxLength)) + "…"
    }

    /// Extracts an identity hint (`email` -> `preferred_username` -> `sub`) from a strict 3-part JWT.
    package static func extractJWTIdentityHint(_ jwt: String) -> String? {
        guard let json = decodeJWTPayload(jwt) else { return nil }
        for key in ["email", "preferred_username", "sub"] {
            if let value = json[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    /// Normalizes a hex SHA-256 fingerprint (strips colons/spaces, lowercases, validates 64 hex chars).
    package static func normalizedSHA256Fingerprint(_ raw: String) -> String? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
        guard cleaned.count == 64,
              cleaned.unicodeScalars.allSatisfy({
                  ("0"..."9").contains($0) || ("a"..."f").contains($0)
              })
        else {
            return nil
        }
        return cleaned
    }
}
