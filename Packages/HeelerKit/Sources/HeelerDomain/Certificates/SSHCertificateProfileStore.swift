import Foundation
import Observation
import HeelerExtensionCore
import HeelerCore
#if canImport(UIKit)
import UIKit
#endif

/// A user-configured SSH certificate profile: either an automated `step-ca` server
/// (OIDC + PKCE) or a manual profile for certificates pasted from external CAs
/// (HashiCorp Vault, Cloudflare Access, Teleport, `ssh-keygen -s`, etc.).
package struct SSHCertificateProfile: Codable, Equatable, Identifiable, Sendable, Hashable {
    package enum Kind: Codable, Equatable, Sendable, Hashable {
        case stepCA
        case manual
        /// Forward-compatibility fallback for profile kinds created by newer builds.
        case unknown(String)

        package static var allCases: [Kind] { [.stepCA, .manual] }

        package var rawValue: String {
            switch self {
            case .stepCA: "stepCA"
            case .manual: "manual"
            case .unknown(let value): value
            }
        }

        package init(rawValue: String) {
            switch rawValue {
            case "stepCA": self = .stepCA
            case "manual": self = .manual
            default: self = .unknown(rawValue)
            }
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            self.init(rawValue: raw)
        }

        package func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    /// `step-ca`-specific settings nested under `stepCA` so future CA integrations
    /// (Vault, Cloudflare Access, Teleport, etc.) can add sibling configs cleanly.
    package struct StepCAConfig: Codable, Equatable, Sendable, Hashable {
        /// HTTPS base URL of the `step-ca` server.
        package var caURL: String
        /// Optional `step-ca` provisioner name override. Empty = auto-discover.
        package var provisioner: String
        /// Optional 64-char hex SHA-256 root CA fingerprint for private-CA TLS pinning.
        package var rootFingerprintSHA256: String
        /// Cached DER-encoded root CA certificate verified against `rootFingerprintSHA256`.
        package var pinnedRootDERBase64: String?
        /// When `true`, uses an ephemeral `ASWebAuthenticationSession` so IdP cookies are not shared with Safari.
        package var prefersEphemeralWebAuth: Bool

        package init(
            caURL: String = "",
            provisioner: String = "",
            rootFingerprintSHA256: String = "",
            pinnedRootDERBase64: String? = nil,
            prefersEphemeralWebAuth: Bool = false
        ) {
            self.caURL = caURL
            self.provisioner = provisioner
            self.rootFingerprintSHA256 = rootFingerprintSHA256
            self.pinnedRootDERBase64 = pinnedRootDERBase64
            self.prefersEphemeralWebAuth = prefersEphemeralWebAuth
        }

        private enum CodingKeys: String, CodingKey {
            case caURL, provisioner, rootFingerprintSHA256, pinnedRootDERBase64, prefersEphemeralWebAuth
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            caURL = try container.decodeIfPresent(String.self, forKey: .caURL) ?? ""
            provisioner = try container.decodeIfPresent(String.self, forKey: .provisioner) ?? ""
            rootFingerprintSHA256 = try container.decodeIfPresent(String.self, forKey: .rootFingerprintSHA256) ?? ""
            pinnedRootDERBase64 = try container.decodeIfPresent(String.self, forKey: .pinnedRootDERBase64)
            prefersEphemeralWebAuth = try container.decodeIfPresent(Bool.self, forKey: .prefersEphemeralWebAuth) ?? false
        }
    }

    package let id: String
    package var name: String
    package var kind: Kind
    /// Optional SSH principal(s) override (comma- or whitespace-separated).
    /// Empty lets the CA's OIDC template derive principals.
    package var principal: String
    package var stepCA: StepCAConfig?

    // Ergonomic forwarding accessors for `step-ca` fields.
    package var caURL: String {
        get { stepCA?.caURL ?? "" }
        set {
            var cfg = stepCA ?? StepCAConfig()
            cfg.caURL = newValue
            stepCA = cfg
        }
    }

    package var provisioner: String {
        get { stepCA?.provisioner ?? "" }
        set {
            var cfg = stepCA ?? StepCAConfig()
            cfg.provisioner = newValue
            stepCA = cfg
        }
    }

    package var rootFingerprintSHA256: String {
        get { stepCA?.rootFingerprintSHA256 ?? "" }
        set {
            var cfg = stepCA ?? StepCAConfig()
            cfg.rootFingerprintSHA256 = newValue
            stepCA = cfg
        }
    }

    package var pinnedRootDERBase64: String? {
        get { stepCA?.pinnedRootDERBase64 }
        set {
            var cfg = stepCA ?? StepCAConfig()
            cfg.pinnedRootDERBase64 = newValue
            stepCA = cfg
        }
    }

    package var prefersEphemeralWebAuth: Bool {
        get { stepCA?.prefersEphemeralWebAuth ?? false }
        set {
            var cfg = stepCA ?? StepCAConfig()
            cfg.prefersEphemeralWebAuth = newValue
            stepCA = cfg
        }
    }

    package init(
        id: String = UUID().uuidString,
        name: String,
        kind: Kind = .stepCA,
        caURL: String = "",
        provisioner: String = "",
        principal: String = "",
        rootFingerprintSHA256: String = "",
        pinnedRootDERBase64: String? = nil,
        prefersEphemeralWebAuth: Bool = false
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.principal = principal
        if kind == .stepCA || !caURL.isEmpty || !provisioner.isEmpty || !rootFingerprintSHA256.isEmpty || pinnedRootDERBase64 != nil {
            self.stepCA = StepCAConfig(
                caURL: caURL,
                provisioner: provisioner,
                rootFingerprintSHA256: rootFingerprintSHA256,
                pinnedRootDERBase64: pinnedRootDERBase64,
                prefersEphemeralWebAuth: prefersEphemeralWebAuth)
        } else {
            self.stepCA = nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, principal, stepCA
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .stepCA
        principal = try container.decodeIfPresent(String.self, forKey: .principal) ?? ""
        stepCA = try container.decodeIfPresent(StepCAConfig.self, forKey: .stepCA)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(kind, forKey: .kind)
        if !principal.isEmpty {
            try container.encode(principal, forKey: .principal)
        }
        try container.encodeIfPresent(stepCA, forKey: .stepCA)
    }

    package var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        switch kind {
        case .manual:
            return String(localized: "Manual Certificate")
        case .stepCA:
            return URL(string: caURL)?.host ?? caURL
        case .unknown(let raw):
            return raw
        }
    }

    package var pinnedRootDER: Data? {
        guard let b64 = pinnedRootDERBase64, !b64.isEmpty else { return nil }
        return Data(base64Encoded: b64)
    }

    package var parsedPrincipals: [String] {
        principal
            .components(separatedBy: CharacterSet(charactersIn: ",").union(.whitespacesAndNewlines))
            .filter { !$0.isEmpty }
    }

    package func principalsMissing(from certificate: DeviceKeyCertificate) -> [String] {
        guard kind == .stepCA, !certificate.validPrincipals.isEmpty else { return [] }
        return parsedPrincipals.filter { !certificate.validPrincipals.contains($0) }
    }
}

/// An SSH certificate profile whose stored certificate is missing, expired, or corrupt
/// and can be resolved directly by renewing or pasting a certificate.
package struct ActionableSSHCertificateIssue: Equatable, Sendable {
    package enum Reason: Equatable, Sendable {
        case expired(Date)
        case missing
        case corrupt
    }

    package let profile: SSHCertificateProfile
    package let reason: Reason

    package init(profile: SSHCertificateProfile, reason: Reason) {
        self.profile = profile
        self.reason = reason
    }

    package var isExpired: Bool {
        if case .expired = reason { return true }
        return false
    }

    /// True when a certificate already exists on disk (expired), distinguishing "Renew" from "Get".
    package var hasCertificate: Bool { isExpired }
}

/// Observable store for SSH Certificate Profiles with resilient per-element persistence
/// and an in-memory certificate cache so SwiftUI views avoid synchronous Keychain IPC in `body`.
///
/// Hosts carry their own optional `Host.certificateProfileID` (`nil` = standard Device Key).
@MainActor
@Observable
package final class SSHCertificateProfileStore {
    package static let shared = SSHCertificateProfileStore()

    package nonisolated static let profilesKey = "heeler.sshCertificateProfiles.v2"

    /// Notification posted whenever a certificate is minted, pasted, cleared, or a profile changes.
    /// `userInfo["profileID"]` contains the affected profile ID when applicable.
    package nonisolated static let certificateDidChangeNotification = Notification.Name("heeler.sshCertificateDidChange")

    private let defaults: UserDefaults
    private let credentials: HostCredentialsProvider
    package private(set) var profiles: [SSHCertificateProfile] = []
    /// Raw JSON entries from newer builds that failed typed decoding; preserved verbatim on save.
    @ObservationIgnored private var preservedUnknownEntries: [JSONValue] = []
    /// Cached per-profile certificate load state so SwiftUI view bodies never hit Keychain synchronously.
    package private(set) var certificateCache: [String: DeviceKeyCertificateStore.LoadResult] = [:]
    package private(set) var revision: Int = 0
    package private(set) var isAwaitingProtectedData = false
    @ObservationIgnored private let isProtectedDataAvailable: @MainActor () -> Bool

    package init(
        defaults: UserDefaults = .standard,
        credentials: HostCredentialsProvider = HostCredentialsProvider(),
        isProtectedDataAvailable: @escaping @MainActor () -> Bool = {
            #if canImport(UIKit)
            UIApplication.shared.isProtectedDataAvailable
            #else
            true
            #endif
        }
    ) {
        self.defaults = defaults
        self.credentials = credentials
        self.isProtectedDataAvailable = isProtectedDataAvailable
        if isProtectedDataAvailable() {
            let decoded = Self.decodeResilient(from: defaults)
            self.profiles = decoded.profiles
            self.preservedUnknownEntries = decoded.unknownEntries
            refreshCertificates()
        } else {
            isAwaitingProtectedData = true
        }
    }

    @discardableResult
    package func reloadIfAwaitingProtectedData() -> Bool {
        guard isAwaitingProtectedData, isProtectedDataAvailable() else { return false }
        isAwaitingProtectedData = false
        reload()
        return true
    }

    package func reload() {
        let decoded = Self.decodeResilient(from: defaults)
        profiles = decoded.profiles
        preservedUnknownEntries = decoded.unknownEntries
        refreshCertificates()
        revision &+= 1
    }

    /// Re-reads stored certificates for all profiles from Keychain into `certificateCache`.
    package func refreshCertificates(profileID: String? = nil) {
        if let profileID {
            if let result = try? credentials.deviceCertificateStatus(for: profileID) {
                certificateCache[profileID] = result
            } else {
                certificateCache[profileID] = .missing
            }
            return
        }
        var next: [String: DeviceKeyCertificateStore.LoadResult] = [:]
        for profile in profiles {
            if let result = try? credentials.deviceCertificateStatus(for: profile.id) {
                next[profile.id] = result
            } else {
                next[profile.id] = .missing
            }
        }
        certificateCache = next
    }

    /// Fast in-memory lookup of a profile's current certificate (no Keychain IPC during view layout).
    package func cachedCertificate(for profileID: String) -> DeviceKeyCertificate? {
        if case .valid(let cert) = certificateCache[profileID] {
            return cert
        }
        return nil
    }

    /// Fast in-memory lookup of a profile's load state (`.valid`, `.missing`, or `.corrupt`).
    package func cachedCertificateStatus(for profileID: String) -> DeviceKeyCertificateStore.LoadResult {
        certificateCache[profileID] ?? .missing
    }

    package func profile(id: String) -> SSHCertificateProfile? {
        profiles.first(where: { $0.id == id })
    }

    /// Returns the active Certificate Profile assigned to a Host, or `nil` when unassigned / unknown.
    package func assignedProfile(for host: Host) -> SSHCertificateProfile? {
        guard host.authMethod == .deviceKey, let id = host.certificateProfileID else { return nil }
        return profile(id: id)
    }

    /// Returns the active Certificate Profile assigned to a `HostMachine`.
    package func assignedProfile(for machine: HostMachine) -> SSHCertificateProfile? {
        for member in machine.members {
            if let found = assignedProfile(for: member) {
                return found
            }
        }
        return nil
    }

    /// Returns the actionable certificate issue for `profileID` when its stored certificate
    /// is expired, missing, or corrupt (returns `nil` when valid or not yet valid).
    package func actionableIssue(
        forProfileID profileID: String?,
        at now: Date = Date()
    ) -> ActionableSSHCertificateIssue? {
        let _ = revision
        guard let profileID, let profile = profile(id: profileID) else { return nil }
        switch cachedCertificateStatus(for: profile.id) {
        case .valid(let cert):
            if case .expired(let expiredAt) = cert.validity(at: now) {
                return ActionableSSHCertificateIssue(profile: profile, reason: .expired(expiredAt))
            }
            return nil
        case .missing:
            return ActionableSSHCertificateIssue(profile: profile, reason: .missing)
        case .corrupt:
            return ActionableSSHCertificateIssue(profile: profile, reason: .corrupt)
        }
    }

    /// Returns the actionable certificate issue for a `Host`, or `nil` when standard Device Key / valid.
    package func actionableIssue(
        for host: Host,
        at now: Date = Date()
    ) -> ActionableSSHCertificateIssue? {
        guard host.authMethod == .deviceKey else { return nil }
        return actionableIssue(forProfileID: host.certificateProfileID, at: now)
    }

    /// Returns the first actionable certificate issue across a `HostMachine`'s members.
    package func actionableIssue(
        for machine: HostMachine,
        at now: Date = Date()
    ) -> ActionableSSHCertificateIssue? {
        machine.members.lazy.compactMap { self.actionableIssue(for: $0, at: now) }.first
    }

    /// Bumps `revision` on foreground return so views immediately re-evaluate certificate
    /// expiration against the current clock.
    package func refreshForForeground() {
        if reloadIfAwaitingProtectedData() {
            return
        }
        guard !isAwaitingProtectedData, !profiles.isEmpty else { return }
        revision &+= 1
    }

    package func upsert(_ profile: SSHCertificateProfile) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            guard profiles[idx] != profile else { return }
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        persistProfiles()
        refreshCertificates(profileID: profile.id)
        notifyCertificateChanged(profileID: profile.id)
    }

    package func delete(
        id: String,
        hostStore: HostStore? = nil,
        certificateStore: DeviceKeyCertificateStore = DeviceKeyCertificateStore()
    ) {
        profiles.removeAll { $0.id == id }
        certificateCache.removeValue(forKey: id)
        persistProfiles()
        try? certificateStore.clear(for: id)
        try? hostStore?.clearCertificateProfile(id: id)
        notifyCertificateChanged(profileID: id)
    }

    package func notifyCertificateChanged(profileID: String?) {
        refreshCertificates(profileID: profileID)
        revision &+= 1
        var userInfo: [AnyHashable: Any] = [:]
        if let profileID {
            userInfo["profileID"] = profileID
        }
        NotificationCenter.default.post(
            name: Self.certificateDidChangeNotification,
            object: self,
            userInfo: userInfo)
    }

    package nonisolated static func readAllProfileIDs(defaults: UserDefaults = .standard) -> [String] {
        decodeResilient(from: defaults).profiles.map(\.id)
    }

    package nonisolated static func readProfileDisplayName(
        for profileID: String,
        defaults: UserDefaults = .standard
    ) -> String? {
        decodeResilient(from: defaults).profiles.first(where: { $0.id == profileID })?.displayName
    }

    // MARK: - Private Persistence

    private func persistProfiles() {
        guard !isAwaitingProtectedData else { return }
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        var rawEntries: [JSONValue] = []
        for profile in profiles {
            if let data = try? encoder.encode(profile),
               let value = try? decoder.decode(JSONValue.self, from: data)
            {
                rawEntries.append(value)
            }
        }
        rawEntries.append(contentsOf: preservedUnknownEntries)
        if let data = try? encoder.encode(rawEntries) {
            defaults.set(data, forKey: Self.profilesKey)
        }
    }

    nonisolated private static func decodeResilient(
        from defaults: UserDefaults
    ) -> (profiles: [SSHCertificateProfile], unknownEntries: [JSONValue]) {
        guard let data = defaults.data(forKey: profilesKey) else {
            return ([], [])
        }
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        guard let rawItems = try? decoder.decode([JSONValue].self, from: data) else {
            return ([], [])
        }
        var profiles: [SSHCertificateProfile] = []
        var unknown: [JSONValue] = []
        for item in rawItems {
            if let itemData = try? encoder.encode(item),
               let decoded = try? decoder.decode(SSHCertificateProfile.self, from: itemData)
            {
                profiles.append(decoded)
            } else {
                unknown.append(item)
            }
        }
        return (profiles, unknown)
    }
}
