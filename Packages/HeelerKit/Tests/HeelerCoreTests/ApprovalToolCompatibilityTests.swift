import CryptoKit
import Foundation
import HeelerExtensionCore
import Testing

@testable import HeelerCore

struct ApprovalToolCompatibilityTests {
    private static let requestID = "5473e32ff9066e1740d5fba100e40d6d7d1c2afd728149c887c1ebc55de3517c"
    private static let request =
        "eyJ2IjoxLCJib2R5Ijoie1widGV4dFwiOlwiV0FSTklORzogbG9vayB0d2ljZVxcblxcbk9uIGV4YW1wbGUsIGFuIGFzc2lzdGFu" +
        "dCBhc2tzIHRvIHVzZSAndGVzdC9rZXknIGZvciB0aGlzOiBhL2IgXFxcImNcXFwiIMOpXCIsXCJpZFwiOlwiNTQ3M2UzMmZmOTA2" +
        "NmUxNzQwZDVmYmExMDBlNDBkNmQ3ZDFjMmFmZDcyODE0OWM4ODdjMWViYzU1ZGUzNTE3Y1wiLFwidW50aWxcIjo0MDAwMDAwMDAw" +
        "LFwicmVwbHlcIjpcIkJDbklDeTNfMTZ6RGNfcjNseERDTzBaMVJyTGhtUUs0RFVaUzAxQVp2c2JXekQ1TUVQZ21wakNKbkFfeTVl" +
        "UXRMbGdfWjdMenhoMFRzUl9LU1R0T0s1NFwifSIsInNpZyI6IklRaEJ2RG9VdDF0ejh4OVV1d3dXd24tQkFQcVhfLUtIb00zZks4" +
        "SWVMYXR3QjNMaFh1ZkJDd3JGaVBYbE9TOGFRQ0JjYmJOY3FKejBvb3M0cUtIYUN3IiwiYm94IjoiQkVrWnFJclRjbkJSQXpfOGVl" +
        "aTRqQ1pJeXdGODBPWm12V2Via3Jkb0RLWDNjazNpMTFld2tIUHVsTFNhVXlwNjYtUjRKc3p4bnpucnMwaG14VlpjV2pQUzJUZjdk" +
        "M2dKX3NuMWtOUU1xWURkVnMtQXp2cVVWTkdFaXpBTS1SVjloZHNFdlVOSGhZTkpTSDZHSVBBQUpneVNGd3RsR1k3UE1SajRhYzk4" +
        "TzdOTGZhZkF4cUtFMWRlNlhhMHBXQkpUSGFFLTdEYXIxSkR3QXZsc3FvekFvbnlBa1M3Y1F3In0"
    private static let offer =
        "eyJjb21taXQiOiJJYnVmZURmT1NPUFFIb1ZSRlRTM3Y0alhzTlhlSUR2Q05JVF8tc3NkRzlBIiwiaWQiOiIwZjBmMGYwZjBmMGYw" +
        "ZjBmMGYwZjBmMGYwZjBmMGYwZjBmMGYwZjBmMGYwZjBmMGYwZjBmMGYwZjBmMGYwZjBmIiwibmFtZSI6ImFnZW50LWtleXMiLCJv" +
        "cGVuIjoiQWdJQ0FnSUNBZ0lDQWdJQ0FnSUNBZ0lDQWdJQ0FnSUNBZ0lDQWdJQ0FnSSIsInRvb2wiOiJpb2pqM1hRSjhaWDlVdHN0" +
        "UExwZGNzcG5DYjhkbEJJYjgzU0lBYlFQYjF3IiwidW50aWwiOjQwMDAwMDAwMDAsInYiOjF9"
    private static let tool = "iojj3XQJ8ZX9UtstPLpdcspnCb8dlBIb83SIAbQPb1w"

    private let phone = SoftwareApprovalKey(key: try! .init(rawRepresentation: Data(repeating: 7, count: 32)))
    private let now = Date(timeIntervalSince1970: 3_999_999_700)

    @Test func aRequestMadeByAgentKeysIsReadAndApproved() async throws {
        let tool = try Curve25519.Signing.PublicKey(
            rawRepresentation: #require(Data(approvalBase64: Self.tool)))
        let file = try #require(Data(approvalBase64: Self.request))
        let request = try ApprovalRequest(file: file, name: Self.requestID, tool: tool, now: now)
        #expect(request.text.hasPrefix("WARNING: look twice\n\n"))
        #expect(request.text.hasSuffix("asks to use 'test/key' for this: a/b \"c\" é"))
        let now = now
        let answer = try await request.approve(with: phone, tool: tool, now: { now })
        #expect(!String(decoding: answer, as: UTF8.self).contains("made-up"))
    }

    @Test func theNumberIsTheOneAgentKeysShows() throws {
        let file = try #require(Data(approvalBase64: Self.offer))
        let offer = try ApprovalPairOffer(file: file, id: String(repeating: "0f", count: 32), now: now)
        #expect(try offer.number(for: phone.publicKey, openedBy: offer) == "4380 8453 6491 7330")
    }
}
