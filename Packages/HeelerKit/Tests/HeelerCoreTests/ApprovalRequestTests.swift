import CryptoKit
import Foundation
import Testing

@testable import HeelerCore

struct ApprovalRequestTests {
    let phone = SoftwareApprovalKey()
    let signer = Curve25519.Signing.PrivateKey()
    let reply = P256.KeyAgreement.PrivateKey()
    let id = String(repeating: "a1", count: 32)
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func body(id: String? = nil, text: String = "Use test/key for: publish --now", until: Int64 = 1_800_000_600) throws -> String {
        let object: [String: Any] = [
            "id": id ?? self.id, "text": text, "until": until,
            "reply": reply.publicKey.x963Representation.approvalBase64,
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
    }

    func box(tool: Curve25519.Signing.PublicKey? = nil, secret: String = "made-up", to: SoftwareApprovalKey? = nil) throws -> Data {
        let plain = try JSONEncoder().encode([
            "secret": secret, "tool": (tool ?? signer.publicKey).rawRepresentation.approvalBase64,
        ])
        return try ApprovalSeal.seal(plain, to: (to ?? phone).publicKey, purpose: .box)
    }

    func file(body: String, box: Data, by key: Curve25519.Signing.PrivateKey? = nil, signed: String? = nil) throws -> Data {
        let signature = try (key ?? signer).signature(for: Data(("heeler approval request 1\n" + (signed ?? body)).utf8))
        return try JSONSerialization.data(withJSONObject: [
            "v": 1, "body": body, "sig": signature.approvalBase64, "box": box.approvalBase64,
        ])
    }

    func read(_ file: Data, name: String? = nil, at time: Date? = nil) throws -> ApprovalRequest {
        try ApprovalRequest(file: file, name: name ?? id, tool: signer.publicKey, now: time ?? now)
    }

    @Test func approvalReturnsTheSecretForExactlyThisRequest() async throws {
        let body = try body()
        let request = try read(file(body: body, box: box()))
        #expect(request.text == "Use test/key for: publish --now")
        let now = now
        let answer = try await request.approve(with: phone, tool: signer.publicKey, now: { now })
        let outer = try JSONDecoder().decode([String: String].self, from: answer)
        let sealed = try #require(Data(approvalBase64: outer["answer"] ?? ""))
        let opened = try await ApprovalSeal.open(sealed, with: SoftwareApprovalKey(key: reply), purpose: .answer)
        let object = try #require(try JSONSerialization.jsonObject(with: opened) as? [String: Any])
        #expect(object["yes"] as? Bool == true)
        #expect(object["secret"] as? String == "made-up")
        #expect(object["for"] as? String == Data(SHA256.hash(data: Data(body.utf8))).approvalBase64)
        #expect(!String(decoding: answer, as: UTF8.self).contains("made-up"))
    }

    @Test func anotherProgramsRequestIsRefused() throws {
        let forged = try file(body: body(), box: box(), by: Curve25519.Signing.PrivateKey())
        #expect(throws: ApprovalError.badSignature) { try read(forged) }
    }

    @Test func changedTextIsRefused() throws {
        let changed = try file(body: body(text: "Something harmless"), box: box(), signed: body())
        #expect(throws: ApprovalError.badSignature) { try read(changed) }
    }

    @Test func aBoxMadeForAnotherToolIsRefused() async throws {
        let request = try read(file(body: body(), box: box(tool: Curve25519.Signing.PrivateKey().publicKey)))
        let now = now
        await #expect(throws: ApprovalError.unknownTool) {
            try await request.approve(with: phone, tool: signer.publicKey, now: { now })
        }
    }

    @Test func aBoxForAnotherPhoneIsRefused() async throws {
        let request = try read(file(body: body(), box: box(to: SoftwareApprovalKey())))
        let now = now
        await #expect(throws: ApprovalError.notForThisDevice) {
            try await request.approve(with: phone, tool: signer.publicKey, now: { now })
        }
    }

    @Test func expiryCountsWhenReadAndWhenApproved() async throws {
        let request = try file(body: body(), box: box())
        let late = now.addingTimeInterval(600)
        #expect(throws: ApprovalError.expired) { try read(request, at: late) }
        let readInTime = try read(request)
        await #expect(throws: ApprovalError.expired) {
            try await readInTime.approve(with: phone, tool: signer.publicKey, now: { late })
        }
    }

    @Test func theFileNameHasToBeTheRequestsOwn() throws {
        let request = try file(body: body(), box: box())
        #expect(throws: ApprovalError.malformed) { try read(request, name: String(repeating: "b2", count: 32)) }
        let odd = try file(body: body(id: "../x"), box: box())
        #expect(throws: ApprovalError.malformed) { try read(odd, name: "../x") }
    }

    @Test(arguments: ["", " \n ", "a\u{202E}b", "a\u{200B}b", "a\u{1B}[2Jb", "a\rb", "a\u{2028}b", "a\u{3164}b", String(repeating: "x", count: 4_001)])
    func textThatCanMisleadIsRefused(text: String) throws {
        let request = try file(body: body(text: text), box: box())
        #expect(throws: ApprovalError.unreadableText) { try read(request) }
    }

    @Test(arguments: ["Čuvaj ključ\nza stranicu", "使用密钥", "café"])
    func ordinaryTextIsShown(text: String) throws {
        #expect(try read(file(body: body(text: text), box: box())).text == text)
    }

    @Test func oversizedAndBrokenFilesAreRefused() throws {
        #expect(throws: ApprovalError.malformed) { try read(Data(count: ApprovalRequest.longestFile + 1)) }
        #expect(throws: ApprovalError.malformed) { try read(Data("{}".utf8)) }
        #expect(throws: ApprovalError.malformed) { try read(Data()) }
    }

    @Test func aBoxCannotStandInForAnAnswer() async throws {
        let sealed = try box()
        await #expect(throws: ApprovalError.notForThisDevice) {
            try await ApprovalSeal.open(sealed, with: phone, purpose: .answer)
        }
        await #expect(throws: ApprovalError.malformed) {
            try await ApprovalSeal.open(sealed.prefix(90), with: phone, purpose: .box)
        }
    }
}
