import CryptoKit
import Foundation

/// An OpenSSH-style host key fingerprint: SHA-256 over the SSH wire-format
/// public key blob. This is what the user confirms on first connect and what
/// the known-hosts store persists for TOFU.
package struct HostKeyFingerprint: Sendable, Hashable {
    /// Marker for legacy entries that predate algorithm-aware persistence.
    package static let unknownAlgorithm = "*"

    /// The 32-byte SHA-256 digest.
    package let digest: Data
    /// SSH key algorithm encoded as the first string in the public-key blob.
    package let algorithm: String

    package init(publicKeyBlob: Data) {
        digest = Data(SHA256.hash(data: publicKeyBlob))
        algorithm = Self.readAlgorithm(from: publicKeyBlob) ?? Self.unknownAlgorithm
    }

    /// Reconstructs a fingerprint from a previously stored digest.
    package init(digest: Data, algorithm: String = HostKeyFingerprint.unknownAlgorithm) {
        self.digest = digest
        self.algorithm = algorithm
    }

    /// The presentation OpenSSH prints: `SHA256:<base64 without padding>`.
    package var displayString: String {
        "SHA256:" + digest.base64EncodedString().trimmingCharacters(in: ["="])
    }

    /// Prints the fingerprint of the macOS or Linux host key of this key's
    /// type, which sshd serves. A command the user runs, not copy: it stays the
    /// same in every locale.
    package var printCommand: String {
        let keyType =
            if algorithm.contains("ecdsa") {
                "ecdsa"
            } else if algorithm.contains("rsa") {
                "rsa"
            } else {
                "ed25519"
            }
        return "ssh-keygen -lf /etc/ssh/ssh_host_\(keyType)_key.pub"
    }

    package static func == (lhs: HostKeyFingerprint, rhs: HostKeyFingerprint) -> Bool {
        lhs.digest == rhs.digest
    }

    package func hash(into hasher: inout Hasher) {
        hasher.combine(digest)
    }

    private static func readAlgorithm(from blob: Data) -> String? {
        guard blob.count >= MemoryLayout<UInt32>.size else { return nil }
        let length = blob.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length > 0, length <= 256, blob.count >= 4 + Int(length) else { return nil }
        let start = blob.index(blob.startIndex, offsetBy: 4)
        let end = blob.index(start, offsetBy: Int(length))
        guard let algorithm = String(data: blob[start..<end], encoding: .utf8) else { return nil }
        return algorithm.unicodeScalars.allSatisfy { $0.isASCII && !$0.properties.isWhitespace }
            ? algorithm : nil
    }
}
