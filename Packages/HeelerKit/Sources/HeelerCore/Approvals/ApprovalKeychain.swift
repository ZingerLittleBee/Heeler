import CryptoKit
import Foundation
import LocalAuthentication
import Security

package protocol ApprovalKeyProvider: Sendable {
    func makeKey() throws -> (stored: Data, publicKey: P256.KeyAgreement.PublicKey)
    func key(stored: Data, reason: String) throws -> any ApprovalKeyAgreement
}

package enum ApprovalKeyError: Error, Equatable {
    case biometryUnavailable
    case canceled
    case keyLost
}

package struct EnclaveApprovalKeyProvider: ApprovalKeyProvider {
    package init() {}

    package func makeKey() throws -> (stored: Data, publicKey: P256.KeyAgreement.PublicKey) {
        guard SecureEnclave.isAvailable,
            LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
            let access = SecAccessControlCreateWithFlags(
                nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, Self.flags, nil)
        else { throw ApprovalKeyError.biometryUnavailable }
        let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
        return (key.dataRepresentation, key.publicKey)
    }

    package func key(stored: Data, reason: String) throws -> any ApprovalKeyAgreement {
        let context = LAContext()
        context.localizedReason = reason
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        do {
            return EnclaveApprovalKey(
                key: try .init(dataRepresentation: stored, authenticationContext: context), context: context,
                reason: reason)
        } catch {
            throw ApprovalKeyError.keyLost
        }
    }

    #if targetEnvironment(simulator)
    private static let flags: SecAccessControlCreateFlags = [.privateKeyUsage]
    #else
    private static let flags: SecAccessControlCreateFlags = [.privateKeyUsage, .biometryCurrentSet]
    #endif
}

private struct EnclaveApprovalKey: ApprovalKeyAgreement, @unchecked Sendable {
    let key: SecureEnclave.P256.KeyAgreement.PrivateKey
    let context: LAContext
    let reason: String

    var publicKey: P256.KeyAgreement.PublicKey { key.publicKey }

    func sharedSecret(with other: P256.KeyAgreement.PublicKey) async throws -> SharedSecret {
        do {
            #if targetEnvironment(simulator)
            guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
            else { throw ApprovalKeyError.canceled }
            #endif
            return try await Task.detached { [self] in
                try key.sharedSecretFromKeyAgreement(with: other)
            }.value
        } catch let error as LAError
            where [.userCancel, .appCancel, .systemCancel, .userFallback, .authenticationFailed].contains(error.code)
        {
            throw ApprovalKeyError.canceled
        } catch let error as LAError where [.biometryNotAvailable, .biometryNotEnrolled, .biometryLockout, .passcodeNotSet].contains(error.code) {
            throw ApprovalKeyError.biometryUnavailable
        } catch let error as ApprovalKeyError {
            throw error
        } catch {
            throw ApprovalKeyError.keyLost
        }
    }
}
