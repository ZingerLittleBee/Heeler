import CryptoKit
import Foundation

package protocol ApprovalKeyAgreement: Sendable {
    var publicKey: P256.KeyAgreement.PublicKey { get }
    func sharedSecret(with other: P256.KeyAgreement.PublicKey) async throws -> SharedSecret
}

package struct SoftwareApprovalKey: ApprovalKeyAgreement {
    package let key: P256.KeyAgreement.PrivateKey

    package init(key: P256.KeyAgreement.PrivateKey = .init()) {
        self.key = key
    }

    package var publicKey: P256.KeyAgreement.PublicKey { key.publicKey }

    package func sharedSecret(with other: P256.KeyAgreement.PublicKey) async throws -> SharedSecret {
        try key.sharedSecretFromKeyAgreement(with: other)
    }
}

package enum ApprovalSeal {
    package enum Purpose: String, Sendable {
        case box = "heeler approval box 1"
        case answer = "heeler approval answer 1"
    }

    private static let pointSize = 65
    private static let nonceSize = 12
    private static let tagSize = 16

    package static func seal(
        _ plaintext: Data, to recipient: P256.KeyAgreement.PublicKey, purpose: Purpose
    ) throws -> Data {
        let once = P256.KeyAgreement.PrivateKey()
        let key = derive(
            try once.sharedSecretFromKeyAgreement(with: recipient), once: once.publicKey, recipient: recipient,
            purpose: purpose)
        let sealed = try AES.GCM.seal(plaintext, using: key)
        return once.publicKey.x963Representation + Data(sealed.nonce) + sealed.ciphertext + sealed.tag
    }

    package static func open(
        _ sealed: Data, with key: some ApprovalKeyAgreement, purpose: Purpose
    ) async throws -> Data {
        let sealed = Data(sealed)
        guard sealed.count > pointSize + nonceSize + tagSize,
            let once = try? P256.KeyAgreement.PublicKey(x963Representation: sealed.prefix(pointSize)),
            let box = try? AES.GCM.SealedBox(combined: sealed.dropFirst(pointSize))
        else { throw ApprovalError.malformed }
        let secret = try await key.sharedSecret(with: once)
        let symmetric = derive(secret, once: once, recipient: key.publicKey, purpose: purpose)
        do {
            return try AES.GCM.open(box, using: symmetric)
        } catch {
            throw ApprovalError.notForThisDevice
        }
    }

    private static func derive(
        _ secret: SharedSecret, once: P256.KeyAgreement.PublicKey, recipient: P256.KeyAgreement.PublicKey,
        purpose: Purpose
    ) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: once.x963Representation + recipient.x963Representation,
            sharedInfo: Data(purpose.rawValue.utf8), outputByteCount: 32)
    }
}
