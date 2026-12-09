import CryptoKit
import Foundation
import Testing

import HeelerCore
import HeelerChatCore
import HeelerTransport
@testable import HeelerDomain
import HeelerCoreTestSupport
import HeelerChatCoreTestSupport
import HeelerTransportTestSupport
import HeelerDomainTestSupport

@Suite("step-ca crypto, OIDC PKCE, and client")
struct StepCACryptoAndOIDCTests {
    private static func makeUnsignedJWT(payload: [String: Any]) throws -> String {
        let header = StepCACryptoUtil.base64URLEncode(Data(#"{"alg":"RS256","typ":"JWT"}"#.utf8))
        let body = StepCACryptoUtil.base64URLEncode(try JSONSerialization.data(withJSONObject: payload))
        return "\(header).\(body).sig"
    }

    // MARK: - Crypto Util

    @Test func strictBase64URLAndFormEncoding() throws {
        #expect(StepCACryptoUtil.base64URLDecode("ab+cd") == nil)
        #expect(StepCACryptoUtil.base64URLDecode("ab/cd") == nil)
        #expect(StepCACryptoUtil.base64URLDecode("abcd=") == nil)
        let encoded = StepCACryptoUtil.base64URLEncode(Data([0xFB, 0xFF, 0xFE]))
        #expect(StepCACryptoUtil.base64URLDecode(encoded) == Data([0xFB, 0xFF, 0xFE]))

        let form = String(decoding: StepCACryptoUtil.formEncodedBody([("s", "a+b&c=d;e/f:g")]), as: UTF8.self)
        #expect(form == "s=a%2Bb%26c%3Dd%3Be%2Ff%3Ag")
    }

    // MARK: - StepCAClient Validation, Pagination & Provisioner Selection

    @Test func validatedCAURLRequiresHTTPSAndNormalizes() throws {
        #expect(try StepCAClient.validatedCAURL("CA.Example.COM/").absoluteString == "https://ca.example.com")
        #expect(try StepCAClient.validatedCAURL("https://ca.example.com:9000/").absoluteString == "https://ca.example.com:9000")
        #expect(throws: DeviceKeyCertificateRenewalError.invalidCAURL) {
            _ = try StepCAClient.validatedCAURL("http://ca.example.com")
        }
        #expect(throws: DeviceKeyCertificateRenewalError.invalidCAURL) {
            _ = try StepCAClient.validatedCAURL("   ")
        }
    }

    @Test func provisionerSelectionNeverSilentlyFallsBackOnMismatch() throws {
        let oidc = StepCAProvisioner(
            type: "OIDC", name: "pocket-id",
            clientID: "cid", clientSecret: nil,
            configurationEndpoint: "https://id.example.com/.well-known/openid-configuration",
            scopes: nil, domains: nil)
        let jwk = StepCAProvisioner(
            type: "JWK", name: "admin",
            clientID: nil, clientSecret: nil,
            configurationEndpoint: nil,
            scopes: nil, domains: nil)

        // Auto selects OIDC
        #expect(try StepCAClient.selectOIDCProvisioner(from: [jwk, oidc], requestedName: "") == oidc)
        // Explicit non-OIDC provisioner throws provisionerUnsupported
        #expect(throws: DeviceKeyCertificateRenewalError.provisionerUnsupported("admin")) {
            _ = try StepCAClient.selectOIDCProvisioner(from: [oidc, jwk], requestedName: "admin")
        }
        // Typo in requestedName throws instead of falling back to OIDC
        #expect(throws: DeviceKeyCertificateRenewalError.provisionerNotFound("Pocket-ID")) {
            _ = try StepCAClient.selectOIDCProvisioner(from: [oidc, jwk], requestedName: "Pocket-ID")
        }
    }

    @Test func fetchProvisionersFollowsPaginationCursor() async throws {
        let mock = MockHTTPTransport { req in
            let url = req.url!.absoluteString
            if url.contains("cursor=page2") {
                let body = #"{"provisioners":[{"type":"JWK","name":"p2","encryptedKey":"e2"}]}"#
                return (Data(body.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            } else {
                let body = #"{"provisioners":[{"type":"JWK","name":"p1","encryptedKey":"e1"}],"nextCursor":"page2"}"#
                return (Data(body.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
        }
        let client = StepCAClient(http: mock)
        let list = try await client.fetchProvisioners(baseURL: URL(string: "https://ca.example.com")!)
        #expect(list.map(\.name) == ["p1", "p2"])
    }

    // MARK: - OIDC + PKCE Validation

    @Test func oidcCallbackChecksStateBeforeErrorAndValidatesHostPath() throws {
        // Forged callback with error= and wrong state MUST fail on state mismatch, not render attacker error
        let forged = URL(string: "heeler://oidc-callback?error=access_denied&error_description=spoofed&state=wrong")!
        do {
            _ = try StepCAOIDCClient.extractAuthorizationCode(from: forged, expectedState: "expected")
            Issue.record("Expected state mismatch")
        } catch let err as DeviceKeyCertificateRenewalError {
            #expect(err.localizedDescription.contains("state"))
        }

        // Wrong host rejected
        let wrongHost = URL(string: "heeler://other-host?code=abc&state=expected")!
        #expect(throws: DeviceKeyCertificateRenewalError.self) {
            _ = try StepCAOIDCClient.extractAuthorizationCode(from: wrongHost, expectedState: "expected")
        }

        // Valid callback extracts code
        let ok = URL(string: "heeler://oidc-callback?code=authcode123&state=expected")!
        #expect(try StepCAOIDCClient.extractAuthorizationCode(from: ok, expectedState: "expected") == "authcode123")
    }

    @Test func oidcIDTokenValidatesIssuerAudienceNonceAndExpiry() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let validToken = try Self.makeUnsignedJWT(payload: [
            "iss": "https://id.example.com",
            "aud": ["my-client"],
            "nonce": "n-123",
            "exp": 1_800_000_600,
            "email": "alice@example.com",
        ])
        let hint = try StepCAOIDCClient.validateIDToken(
            validToken,
            expectedIssuer: "https://id.example.com",
            expectedClientID: "my-client",
            expectedNonce: "n-123",
            now: now)
        #expect(hint == "alice@example.com")

        // Nonce mismatch rejected
        #expect(throws: DeviceKeyCertificateRenewalError.self) {
            _ = try StepCAOIDCClient.validateIDToken(
                validToken,
                expectedIssuer: "https://id.example.com",
                expectedClientID: "my-client",
                expectedNonce: "other-nonce",
                now: now)
        }

        // Expired token rejected
        let expiredToken = try Self.makeUnsignedJWT(payload: [
            "iss": "https://id.example.com",
            "aud": "my-client",
            "nonce": "n-123",
            "exp": 1_799_999_000,
        ])
        #expect(throws: DeviceKeyCertificateRenewalError.self) {
            _ = try StepCAOIDCClient.validateIDToken(
                expiredToken,
                expectedIssuer: "https://id.example.com",
                expectedClientID: "my-client",
                expectedNonce: "n-123",
                now: now)
        }
    }

    @Test @MainActor func oidcEndToEndPKCEFlowVerifiesChallengeAndNonce() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        final class Capture: @unchecked Sendable {
            var capturedChallenge = ""
            var capturedNonce = ""
            var capturedVerifier = ""
        }
        let capture = Capture()

        let webAuth = MockWebAuthProvider { url, scheme, _ in
            #expect(scheme == "heeler")
            let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)!
            let q = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            capture.capturedChallenge = q["code_challenge"] ?? ""
            capture.capturedNonce = q["nonce"] ?? ""
            let state = q["state"] ?? ""
            return URL(string: "heeler://oidc-callback?code=c123&state=\(state)")!
        }

        let mockHTTP = MockHTTPTransport { req in
            let url = req.url!.absoluteString
            if url.hasSuffix("/.well-known/openid-configuration") {
                let doc = #"{"issuer":"https://id.example.com","authorization_endpoint":"https://id.example.com/auth","token_endpoint":"https://id.example.com/token"}"#
                return (Data(doc.utf8), HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            }
            let bodyStr = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
            for pair in bodyStr.split(separator: "&") {
                let kv = pair.split(separator: "=", maxSplits: 1)
                if kv.count == 2 && kv[0] == "code_verifier" {
                    capture.capturedVerifier = String(kv[1]).removingPercentEncoding ?? ""
                }
            }
            let idToken = try Self.makeUnsignedJWT(payload: [
                "iss": "https://id.example.com",
                "aud": "client-1",
                "nonce": capture.capturedNonce,
                "exp": 1_800_001_000,
                "email": "alice@example.com",
            ])
            let resp = try JSONSerialization.data(withJSONObject: ["id_token": idToken])
            return (resp, HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let provisioner = StepCAProvisioner(
            type: "OIDC", name: "pocket-id",
            clientID: "client-1", clientSecret: nil,
            configurationEndpoint: "https://id.example.com/.well-known/openid-configuration",
            scopes: ["openid", "email"], domains: nil)

        let oidc = StepCAOIDCClient(http: mockHTTP)
        let result = try await oidc.authenticate(
            provisioner: provisioner,
            prefersEphemeralSession: false,
            webAuth: webAuth,
            now: now)

        #expect(result.identityHint == "alice@example.com")
        #expect(StepCACryptoUtil.sha256Base64URL(Data(capture.capturedVerifier.utf8)) == capture.capturedChallenge)
    }

    @Test func submitSSHSignEncodesPublicKeyAsWireBase64() async throws {
        let deviceKey = DeviceKey(privateKey: Curve25519.Signing.PrivateKey())
        let expectedBase64 = String(
            deviceKey.authorizedKeysLine(comment: "heeler").split(whereSeparator: \.isWhitespace)[1])

        // Build a minimal valid OpenSSH ed25519 user cert matching deviceKey.
        func sshString(_ data: Data) -> Data {
            var out = Data()
            var len = UInt32(data.count).bigEndian
            out.append(Data(bytes: &len, count: 4))
            out.append(data)
            return out
        }
        func sshUInt32(_ value: UInt32) -> Data {
            var v = value.bigEndian
            return Data(bytes: &v, count: 4)
        }
        func sshUInt64(_ value: UInt64) -> Data {
            var v = value.bigEndian
            return Data(bytes: &v, count: 8)
        }
        var blob = Data()
        blob.append(sshString(Data("ssh-ed25519-cert-v01@openssh.com".utf8)))
        blob.append(sshString(Data(repeating: 0x11, count: 32))) // nonce
        blob.append(sshString(deviceKey.privateKey.publicKey.rawRepresentation))
        blob.append(sshUInt64(1)) // serial
        blob.append(sshUInt32(1)) // user cert
        blob.append(sshString(Data("alice@example.com".utf8))) // key id
        blob.append(sshString(sshString(Data("alice".utf8)))) // valid principals
        blob.append(sshUInt64(1_000)) // valid after
        blob.append(sshUInt64(9_000_000_000)) // valid before
        blob.append(sshString(Data())) // critical options
        blob.append(sshString(Data())) // extensions
        blob.append(sshString(Data())) // reserved
        blob.append(sshString(Data(repeating: 0x22, count: 16))) // signature key
        blob.append(sshString(Data(repeating: 0x33, count: 16))) // signature
        let certLine = "ssh-ed25519-cert-v01@openssh.com \(blob.base64EncodedString()) heeler"

        final class Capture: @unchecked Sendable {
            var publicKeyField: String?
            var certTypeField: String?
            var principalsField: [String]?
        }
        let capture = Capture()

        let mockHTTP = MockHTTPTransport { req in
            let body = try #require(req.httpBody)
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            capture.publicKeyField = json["publicKey"] as? String
            capture.certTypeField = json["certType"] as? String
            capture.principalsField = json["principals"] as? [String]
            let resp = try JSONSerialization.data(withJSONObject: ["crt": certLine])
            return (resp, HTTPURLResponse(url: req.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!)
        }

        let client = StepCAClient(http: mockHTTP)
        let cert = try await client.submitSSHSign(
            baseURL: URL(string: "https://ca.example.com")!,
            deviceKey: deviceKey,
            ott: "fake.ott.token",
            principals: [],
            keyID: "alice@example.com")

        #expect(capture.publicKeyField == expectedBase64)
        #expect(capture.publicKeyField?.contains(" ") == false)
        #expect(Data(base64Encoded: try #require(capture.publicKeyField)) != nil)
        #expect(capture.certTypeField == "user")
        #expect(capture.principalsField == [])
        #expect(cert.validPrincipals == ["alice"])
    }

    @Test func hardensURLValidationJWSHeaderOIDCDiscoveryAndClaims() throws {
        // CA URL rejects userinfo and strips multiple trailing slashes.
        #expect(throws: DeviceKeyCertificateRenewalError.invalidCAURL) {
            _ = try StepCAClient.validatedCAURL("https://user:pass@ca.example.com")
        }
        #expect(try StepCAClient.validatedCAURL("https://ca.example.com///").absoluteString == "https://ca.example.com")
        #expect(try StepCAClient.validatedCAURL("ca.example.com:8443/").absoluteString == "https://ca.example.com:8443")

        // OIDC HTTPS URL rejects userinfo and fragments.
        #expect(StepCAOIDCClient.validatedHTTPSURL("https://user@idp.example.com/auth") == nil)
        #expect(StepCAOIDCClient.validatedHTTPSURL("https://idp.example.com/auth#frag") == nil)
        #expect(StepCAOIDCClient.validatedHTTPSURL("https://idp.example.com/auth") != nil)

        // RFC 8414 §3.3 strict discovery URL <-> issuer matching.
        let parentConfig = URL(string: "https://idp.example.com/.well-known/openid-configuration")!
        #expect(!StepCAOIDCClient.discoveryURLMatchesIssuer(
            configURL: parentConfig, issuer: "https://idp.example.com/tenants/a"))
        #expect(!StepCAOIDCClient.discoveryURLMatchesIssuer(
            configURL: URL(string: "https://idp.example.com/Tenants/a/.well-known/openid-configuration")!,
            issuer: "https://idp.example.com/tenants/a"))
        #expect(StepCAOIDCClient.discoveryURLMatchesIssuer(
            configURL: URL(string: "https://idp.example.com/tenants/a/.well-known/openid-configuration")!,
            issuer: "https://idp.example.com/tenants/a"))
        #expect(StepCAOIDCClient.discoveryURLMatchesIssuer(
            configURL: URL(string: "https://idp.example.com/.well-known/openid-configuration/tenants/a")!,
            issuer: "https://idp.example.com/tenants/a"))

        // JWS header validation rejects alg: "none".
        let noneHeader = StepCACryptoUtil.base64URLEncode(Data(#"{"alg":"none","typ":"JWT"}"#.utf8))
        let payload = StepCACryptoUtil.base64URLEncode(Data(#"{"sub":"alice"}"#.utf8))
        #expect(StepCACryptoUtil.decodeJWTPayload("\(noneHeader).\(payload).sig") == nil)

        // Duplicate callback parameters must be rejected.
        let dupState = URL(string: "heeler://oidc-callback?state=abc&state=xyz&code=123")!
        #expect(throws: DeviceKeyCertificateRenewalError.self) {
            _ = try StepCAOIDCClient.extractAuthorizationCode(from: dupState, expectedState: "abc")
        }

        // Multi-aud token requires azp == clientID, and nbf/boolean exp must be enforced.
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func makeJWT(_ claims: [String: Any]) throws -> String {
            let h = StepCACryptoUtil.base64URLEncode(Data(#"{"alg":"RS256","typ":"JWT"}"#.utf8))
            let p = StepCACryptoUtil.base64URLEncode(try JSONSerialization.data(withJSONObject: claims))
            return "\(h).\(p).sig"
        }

        let multiAudNoAzp = try makeJWT([
            "iss": "https://idp.example.com",
            "aud": ["client-1", "other-aud"],
            "nonce": "n1",
            "exp": 1_800_003_600,
        ])
        #expect(throws: DeviceKeyCertificateRenewalError.self) {
            _ = try StepCAOIDCClient.validateIDToken(
                multiAudNoAzp, expectedIssuer: "https://idp.example.com",
                expectedClientID: "client-1", expectedNonce: "n1", now: now)
        }

        let multiAudGoodAzp = try makeJWT([
            "iss": "https://idp.example.com",
            "aud": ["client-1", "other-aud"],
            "azp": "client-1",
            "nonce": "n1",
            "exp": 1_800_003_600,
            "email": "alice@example.com",
        ])
        let hint = try StepCAOIDCClient.validateIDToken(
            multiAudGoodAzp, expectedIssuer: "https://idp.example.com",
            expectedClientID: "client-1", expectedNonce: "n1", now: now)
        #expect(hint == "alice@example.com")

        let futureNbf = try makeJWT([
            "iss": "https://idp.example.com",
            "aud": "client-1",
            "nonce": "n1",
            "nbf": 1_800_001_000,
            "exp": 1_800_003_600,
        ])
        #expect(throws: DeviceKeyCertificateRenewalError.self) {
            _ = try StepCAOIDCClient.validateIDToken(
                futureNbf, expectedIssuer: "https://idp.example.com",
                expectedClientID: "client-1", expectedNonce: "n1", now: now)
        }

        let boolExp = try makeJWT([
            "iss": "https://idp.example.com",
            "aud": "client-1",
            "nonce": "n1",
            "exp": true,
        ])
        #expect(throws: DeviceKeyCertificateRenewalError.self) {
            _ = try StepCAOIDCClient.validateIDToken(
                boolExp, expectedIssuer: "https://idp.example.com",
                expectedClientID: "client-1", expectedNonce: "n1", now: now)
        }
    }

    @Test func ephemeralStepCAHTTPTransportDeallocatesWithoutRetainCycle() {
        weak var weakTransport: EphemeralStepCAHTTPTransport?
        do {
            let transport = EphemeralStepCAHTTPTransport(trustMode: .system)
            weakTransport = transport
            #expect(weakTransport != nil)
        }
        #expect(weakTransport == nil)
    }
}

private final class MockHTTPTransport: StepCAHTTPTransport, @unchecked Sendable {
    let handler: @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)
    init(handler: @escaping @Sendable (URLRequest) throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try handler(request)
    }
}

@MainActor
private final class MockWebAuthProvider: StepCAWebAuthSessionProvider {
    let handler: (URL, String, Bool) throws -> URL
    init(handler: @escaping (URL, String, Bool) throws -> URL) {
        self.handler = handler
    }
    func authenticate(url: URL, callbackScheme: String, prefersEphemeralSession: Bool) async throws -> URL {
        try handler(url, callbackScheme, prefersEphemeralSession)
    }
}
