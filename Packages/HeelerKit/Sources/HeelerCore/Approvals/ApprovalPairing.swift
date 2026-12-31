import CryptoKit
import Foundation
import HeelerExtensionCore

package struct ApprovalPairOffer: Equatable, Sendable {
    private struct File: Decodable {
        let v: Int
        let id: String
        let name: String
        let tool: String
        let commit: String
        let until: Int64
        let open: String?
    }

    package let id: String
    package let name: String
    package let tool: Data
    package let expiresAt: Date
    private let commitment: Data
    private let opening: Data?

    package init(file: Data, id: String, now: Date) throws {
        guard file.count <= ApprovalRequest.longestFile, ApprovalRequest.isID(id),
            let decoded = try? JSONDecoder().decode(File.self, from: file), decoded.v == ApprovalRequest.version,
            decoded.id == id, let tool = Data(approvalBase64: decoded.tool),
            (try? Curve25519.Signing.PublicKey(rawRepresentation: tool)) != nil,
            let commitment = Data(approvalBase64: decoded.commit), commitment.count == SHA256.byteCount
        else { throw ApprovalError.malformed }
        guard decoded.name.count <= 40, !decoded.name.contains("\n"), ApprovalRequest.isReadable(decoded.name) else {
            throw ApprovalError.unreadableText
        }
        let expiresAt = Date(timeIntervalSince1970: TimeInterval(decoded.until))
        guard now < expiresAt else { throw ApprovalError.expired }
        self.id = id
        name = decoded.name
        self.tool = tool
        self.expiresAt = expiresAt
        self.commitment = commitment
        opening = decoded.open.flatMap { Data(approvalBase64: $0) }
    }

    package var isOpen: Bool { opening != nil }

    package func number(for phone: P256.KeyAgreement.PublicKey, openedBy later: ApprovalPairOffer) throws -> String {
        guard let opening = later.opening, opening.count == 32, later.id == id, later.tool == tool,
            Data(SHA256.hash(data: Data("heeler approval pair commit 1\n".utf8) + opening)) == commitment
        else { throw ApprovalError.malformed }
        let hash = SHA256.hash(
            data: Data("heeler approval pair 1\n\(id)".utf8) + phone.x963Representation + tool + opening)
        let value = hash.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 10_000_000_000_000_000
        let digits = String(value)
        let padded = Array(String(repeating: "0", count: 16 - digits.count) + digits)
        return stride(from: 0, to: 16, by: 4).map { String(padded[$0..<$0 + 4]) }.joined(separator: " ")
    }

    package static func reply(phone: P256.KeyAgreement.PublicKey) throws -> Data {
        try JSONEncoder().encode(["phone": phone.x963Representation.approvalBase64])
    }
}

package struct ApprovalPairing: Codable, Equatable, Sendable, Identifiable {
    package let id: UUID
    package let hostID: UUID
    package let name: String
    package let tool: Data
    package let key: Data
    package let pairedAt: Date

    package init(id: UUID = UUID(), hostID: UUID, name: String, tool: Data, key: Data, pairedAt: Date) {
        self.id = id
        self.hostID = hostID
        self.name = name
        self.tool = tool
        self.key = key
        self.pairedAt = pairedAt
    }
}

package struct ApprovalPairingStore: Sendable {
    private let secrets: any SecretStore

    package init(secrets: any SecretStore = KeychainSecretStore(service: "dev.bybee.heeler.approvals")) {
        self.secrets = secrets
    }

    package func pairings(on hostID: UUID) throws -> [ApprovalPairing] {
        try secrets.readAll().values.compactMap { try? JSONDecoder().decode(ApprovalPairing.self, from: $0) }
            .filter { $0.hostID == hostID }.sorted { $0.pairedAt < $1.pairedAt }
    }

    package func pairings(on hostIDs: Set<UUID>) throws -> [ApprovalPairing] {
        try hostIDs.flatMap { try pairings(on: $0) }.sorted { $0.pairedAt < $1.pairedAt }
    }

    package func save(_ pairing: ApprovalPairing, on hostIDs: Set<UUID> = []) throws {
        let replaced = try pairings(on: hostIDs.union([pairing.hostID])).filter {
            $0.name == pairing.name && $0.id != pairing.id
        }
        try secrets.write(JSONEncoder().encode(pairing), account: pairing.id.uuidString)
        for old in replaced { try secrets.removeSecret(account: old.id.uuidString) }
    }

    package func remove(_ pairing: ApprovalPairing) throws {
        try secrets.removeSecret(account: pairing.id.uuidString)
    }

    package func retainHosts(_ retained: Set<UUID>, movingTo successor: (UUID) -> UUID?) throws {
        let all = try secrets.readAll().values.compactMap { try? JSONDecoder().decode(ApprovalPairing.self, from: $0) }
        for pairing in all where !retained.contains(pairing.hostID) {
            guard let other = successor(pairing.hostID) else {
                try remove(pairing)
                continue
            }
            let moved = ApprovalPairing(
                id: pairing.id, hostID: other, name: pairing.name, tool: pairing.tool, key: pairing.key,
                pairedAt: pairing.pairedAt)
            try secrets.write(JSONEncoder().encode(moved), account: pairing.id.uuidString)
        }
    }
}
