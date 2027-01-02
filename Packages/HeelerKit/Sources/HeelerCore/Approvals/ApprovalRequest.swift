import CryptoKit
import Foundation

package enum ApprovalError: Error, Equatable {
    case malformed
    case unreadableText
    case expired
    case unknownTool
    case badSignature
    case notForThisDevice
}

package struct ApprovalRequest: Equatable, Sendable {
    package static let version = 1
    package static let longestFile = 32_768
    package static let longestText = 4_000
    private static let signaturePrefix = "heeler approval request 1\n"

    private struct Envelope: Decodable {
        let v: Int
        let body: String
        let sig: String
        let box: String
    }

    private struct Body: Decodable {
        let id: String
        let text: String
        let until: Int64
        let reply: String
    }

    private struct Box: Decodable {
        let secret: String
        let tool: String
    }

    private struct Answer: Encodable {
        let yes: Bool
        let `for`: String
        let secret: String
    }

    package let id: String
    package let text: String
    package let expiresAt: Date
    private let body: Data
    private let reply: Data
    private let box: Data

    package init(file: Data, name: String, tool: Curve25519.Signing.PublicKey, now: Date) throws {
        guard file.count <= Self.longestFile,
            let envelope = try? JSONDecoder().decode(Envelope.self, from: file), envelope.v == Self.version,
            let signature = Data(approvalBase64: envelope.sig), let box = Data(approvalBase64: envelope.box)
        else { throw ApprovalError.malformed }
        let body = Data(envelope.body.utf8)
        guard tool.isValidSignature(signature, for: Data(Self.signaturePrefix.utf8) + body) else {
            throw ApprovalError.badSignature
        }
        guard let decoded = try? JSONDecoder().decode(Body.self, from: body), Self.isID(decoded.id),
            decoded.id == name, let reply = Data(approvalBase64: decoded.reply),
            (try? P256.KeyAgreement.PublicKey(x963Representation: reply)) != nil
        else { throw ApprovalError.malformed }
        guard Self.isReadable(decoded.text) else { throw ApprovalError.unreadableText }
        let expiresAt = Date(timeIntervalSince1970: TimeInterval(decoded.until))
        guard now < expiresAt else { throw ApprovalError.expired }
        id = decoded.id
        text = decoded.text
        self.expiresAt = expiresAt
        self.body = body
        self.reply = reply
        self.box = box
    }

    package func approve(
        with key: some ApprovalKeyAgreement, tool: Curve25519.Signing.PublicKey,
        now: @Sendable () -> Date = { Date() }
    ) async throws -> Data {
        guard now() < expiresAt else { throw ApprovalError.expired }
        let opened = try await ApprovalSeal.open(box, with: key, purpose: .box)
        guard let box = try? JSONDecoder().decode(Box.self, from: opened), !box.secret.isEmpty else {
            throw ApprovalError.malformed
        }
        guard Data(approvalBase64: box.tool) == tool.rawRepresentation else { throw ApprovalError.unknownTool }
        guard now() < expiresAt else { throw ApprovalError.expired }
        let answer = Answer(
            yes: true, for: Data(SHA256.hash(data: body)).approvalBase64, secret: box.secret)
        let sealed = try ApprovalSeal.seal(
            JSONEncoder().encode(answer), to: P256.KeyAgreement.PublicKey(x963Representation: reply),
            purpose: .answer)
        return try JSONEncoder().encode(["answer": sealed.approvalBase64])
    }

    package static func isID(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    package static func isReadable(_ text: String) -> Bool {
        guard text.utf8.count <= longestText, text.contains(where: { !$0.isWhitespace }) else { return false }
        return text.unicodeScalars.allSatisfy { scalar in
            if scalar == "\n" { return true }
            switch scalar.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator:
                return false
            default:
                return !scalar.properties.isDefaultIgnorableCodePoint
            }
        }
    }
}

extension Data {
    package init?(approvalBase64 text: String) {
        guard text.utf8.allSatisfy({ $0 != 43 && $0 != 47 && $0 != 61 }) else { return nil }
        let standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: standard + String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4))
    }

    package var approvalBase64: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
