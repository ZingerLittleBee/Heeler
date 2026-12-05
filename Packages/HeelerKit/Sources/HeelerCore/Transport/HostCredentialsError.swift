import Foundation

package enum HostCredentialsError: Error, Equatable {
    /// The Host authenticates by password but none is stored.
    case passwordNotSet
    /// A Device Key certificate is stored, and its validity window has ended.
    /// Connecting fails explicitly rather than silently falling back to the raw key.
    case deviceCertificateExpired(expiredAt: Date, profileName: String? = nil)
    /// A Device Key certificate is stored, and its validity window has not started yet.
    case deviceCertificateNotYetValid(validAfter: Date, profileName: String? = nil)
    /// The Host is explicitly assigned to a Certificate Profile, but no certificate has been issued/pasted yet.
    case deviceCertificateMissing(profileID: String, profileName: String? = nil)
    /// The stored certificate for the assigned Certificate Profile is corrupt or does not match the current Device Key.
    case deviceCertificateCorrupt(profileID: String, profileName: String? = nil)
}
