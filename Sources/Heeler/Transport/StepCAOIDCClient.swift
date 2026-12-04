import AuthenticationServices
import Foundation
import UIKit

/// Injectable interactive browser auth session so OIDC flows can be unit-tested without UIKit.
@MainActor
protocol StepCAWebAuthSessionProvider: AnyObject, Sendable {
    func authenticate(
        url: URL,
        callbackScheme: String,
        prefersEphemeralSession: Bool
    ) async throws -> URL
}

/// Production `ASWebAuthenticationSession` wrapper with strong retention, task cancellation
/// support, single-resume guard, and friendly error mapping.
@MainActor
final class ASWebAuthSessionProvider: NSObject, StepCAWebAuthSessionProvider, ASWebAuthenticationPresentationContextProviding {
    private var activeSession: ASWebAuthenticationSession?

    func authenticate(
        url: URL,
        callbackScheme: String,
        prefersEphemeralSession: Bool
    ) async throws -> URL {
        try Task.checkCancellation()

        final class ResumeBox: @unchecked Sendable {
            var resumed = false
            var session: ASWebAuthenticationSession?
            var continuation: CheckedContinuation<URL, Error>?
        }
        let box = ResumeBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                box.continuation = continuation
                let session = ASWebAuthenticationSession(
                    url: url,
                    callback: .customScheme(callbackScheme)
                ) { [weak self] callbackURL, error in
                    Task { @MainActor in
                        guard !box.resumed else { return }
                        box.resumed = true
                        if let current = self?.activeSession, current === box.session {
                            self?.activeSession = nil
                        }
                        box.session = nil
                        let cont = box.continuation
                        box.continuation = nil

                        if let authErr = error as? ASWebAuthenticationSessionError {
                            switch authErr.code {
                            case .canceledLogin:
                                cont?.resume(throwing: DeviceKeyCertificateRenewalError.cancelled)
                            case .presentationContextNotProvided, .presentationContextInvalid:
                                cont?.resume(throwing: DeviceKeyCertificateRenewalError.webAuthLaunchFailed)
                            @unknown default:
                                cont?.resume(throwing: DeviceKeyCertificateRenewalError.oidcFailed(authErr.localizedDescription))
                            }
                            return
                        }
                        if let error {
                            cont?.resume(throwing: DeviceKeyCertificateRenewalError.oidcFailed(error.localizedDescription))
                            return
                        }
                        guard let callbackURL else {
                            cont?.resume(throwing: DeviceKeyCertificateRenewalError.oidcFailed(String(localized: "No sign-in callback received.")))
                            return
                        }
                        cont?.resume(returning: callbackURL)
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = prefersEphemeralSession
                self.activeSession = session
                box.session = session

                if !session.start() {
                    guard !box.resumed else { return }
                    box.resumed = true
                    if let current = self.activeSession, current === session {
                        self.activeSession = nil
                    }
                    box.session = nil
                    let cont = box.continuation
                    box.continuation = nil
                    cont?.resume(throwing: DeviceKeyCertificateRenewalError.webAuthLaunchFailed)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                let session = box.session
                session?.cancel()
                if let current = self?.activeSession, current === session {
                    self?.activeSession = nil
                }
                box.session = nil
                guard !box.resumed else { return }
                box.resumed = true
                let cont = box.continuation
                box.continuation = nil
                cont?.resume(throwing: CancellationError())
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }),
           let keyWindow = active.windows.first(where: \.isKeyWindow)
        {
            return keyWindow
        }
        if let window = scenes.flatMap(\.windows).first {
            return window
        }
        return ASPresentationAnchor()
    }
}

/// Handles OIDC discovery, PKCE S256, callback validation, token exchange, and strict `id_token` claim checks.
struct StepCAOIDCClient: Sendable {
    static let callbackScheme = "heeler"
    static let callbackHost = "oidc-callback"
    static let redirectURI = "\(callbackScheme)://\(callbackHost)"

    struct DiscoveryDocument: Decodable, Sendable, Equatable {
        let issuer: String
        let authorization_endpoint: String
        let token_endpoint: String
    }

    struct TokenResult: Sendable, Equatable {
        let idToken: String
        let identityHint: String?
    }

    private let http: any StepCAHTTPTransport

    init(http: any StepCAHTTPTransport = EphemeralStepCAHTTPTransport()) {
        self.http = http
    }

    static func validatedHTTPSURL(_ raw: String) -> URL? {
        guard let comps = URLComponents(string: raw),
              comps.scheme?.lowercased() == "https",
              comps.user == nil,
              comps.password == nil,
              comps.fragment == nil,
              let host = comps.host,
              !host.isEmpty,
              let url = comps.url
        else {
            return nil
        }
        return url
    }

    /// Strict RFC 8414 §3.3 / OIDC Discovery §4 issuer consistency check:
    /// scheme and host match case-insensitively, port matches strictly, and
    /// discovery path equals `<issuerPath>/.well-known/openid-configuration` or
    /// `/.well-known/openid-configuration<issuerPath>` (case-sensitive path).
    static func discoveryURLMatchesIssuer(configURL: URL, issuer: String) -> Bool {
        guard let configComps = URLComponents(url: configURL, resolvingAgainstBaseURL: false),
              let issuerComps = URLComponents(string: issuer),
              configComps.scheme?.lowercased() == "https",
              issuerComps.scheme?.lowercased() == "https",
              let configHost = configComps.host?.lowercased(),
              let issuerHost = issuerComps.host?.lowercased(),
              configHost == issuerHost,
              configComps.port == issuerComps.port
        else {
            return false
        }
        var issuerPath = issuerComps.path
        while issuerPath.hasSuffix("/") {
            issuerPath.removeLast()
        }
        let wellKnown = "/.well-known/openid-configuration"
        let configPath = configComps.path
        return configPath == issuerPath + wellKnown || configPath == wellKnown + issuerPath
    }

    private static func normalizedIssuerComparisonKey(_ raw: String) -> String? {
        guard var comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(),
              scheme == "https",
              let host = comps.host?.lowercased(),
              !host.isEmpty
        else {
            return nil
        }
        comps.scheme = "https"
        comps.host = host
        while comps.path.hasSuffix("/") {
            comps.path.removeLast()
        }
        return comps.url?.absoluteString
    }

    private static func numericClaim(_ value: Any?) -> Double? {
        guard let num = value as? NSNumber else { return nil }
        guard CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        let d = Double(truncating: num)
        return d.isFinite ? d : nil
    }

    /// Fetches and validates the OIDC discovery document (HTTPS-only + issuer consistency per RFC 8414 §3.3).
    func fetchDiscovery(configurationEndpoint: String) async throws -> DiscoveryDocument {
        guard let configURL = Self.validatedHTTPSURL(configurationEndpoint) else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(String(localized: "Identity provider URL must use HTTPS."))
        }
        var req = URLRequest(url: configURL)
        req.httpMethod = "GET"
        let (data, response) = try await StepCAClient.performHTTP(http, request: req)
        guard response.statusCode == 200 else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "Identity provider discovery returned HTTP \(response.statusCode)."))
        }
        let discovery: DiscoveryDocument
        do {
            discovery = try JSONDecoder().decode(DiscoveryDocument.self, from: data)
        } catch {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "Identity provider returned an unreadable configuration."))
        }
        guard Self.validatedHTTPSURL(discovery.issuer) != nil,
              Self.validatedHTTPSURL(discovery.authorization_endpoint) != nil,
              Self.validatedHTTPSURL(discovery.token_endpoint) != nil
        else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "Identity provider endpoints must use HTTPS."))
        }
        // RFC 8414 §3.3: strict scheme/host/port + exact well-known path check (no parent-path bypass).
        guard Self.discoveryURLMatchesIssuer(configURL: configURL, issuer: discovery.issuer) else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "Identity provider issuer does not match discovery URL."))
        }
        return discovery
    }

    /// Validates an OIDC callback URL (`heeler://oidc-callback`), verifying `state` FIRST in constant time.
    static func extractAuthorizationCode(
        from callbackURL: URL,
        expectedState: String
    ) throws -> String {
        guard let comps = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              comps.scheme?.lowercased() == callbackScheme,
              comps.host?.lowercased() == callbackHost,
              comps.path.isEmpty
        else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "Unexpected sign-in callback URL."))
        }
        let items = comps.queryItems ?? []
        let stateValues = items.filter { $0.name == "state" }.compactMap(\.value)
        guard stateValues.count == 1,
              let returnedState = stateValues.first,
              !returnedState.isEmpty,
              StepCACryptoUtil.constantTimeEqual(returnedState, expectedState)
        else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "Sign-in state mismatch. Try again."))
        }
        let errorValues = items.filter { $0.name == "error" }.compactMap(\.value).filter { !$0.isEmpty }
        if !errorValues.isEmpty {
            let desc = items.first(where: { $0.name == "error_description" })?.value
            let message = StepCACryptoUtil.sanitizeRemoteError(desc ?? errorValues.first)
                ?? String(localized: "Identity provider returned an error.")
            throw DeviceKeyCertificateRenewalError.oidcFailed(message)
        }
        let codeValues = items.filter { $0.name == "code" }.compactMap(\.value).filter { !$0.isEmpty }
        guard codeValues.count == 1, let code = codeValues.first else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "Identity provider did not return an authorization code."))
        }
        return code
    }

    /// Validates essential OIDC `id_token` claims (`iss`, `aud`, `nonce`, `exp`) before submitting to `step-ca`.
    static func validateIDToken(
        _ idToken: String,
        expectedIssuer: String,
        expectedClientID: String,
        expectedNonce: String,
        now: Date = Date()
    ) throws -> String? {
        guard let claims = StepCACryptoUtil.decodeJWTPayload(idToken) else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "Identity provider returned a malformed ID token."))
        }
        guard let iss = claims["iss"] as? String,
              let normalizedIss = Self.normalizedIssuerComparisonKey(iss),
              let normalizedExpected = Self.normalizedIssuerComparisonKey(expectedIssuer),
              normalizedIss == normalizedExpected
        else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "ID token issuer mismatch."))
        }
        let audMatches: Bool
        if let audStr = claims["aud"] as? String {
            audMatches = (audStr == expectedClientID)
        } else if let audArr = claims["aud"] as? [String] {
            if audArr.count > 1 {
                let azp = claims["azp"] as? String
                audMatches = audArr.contains(expectedClientID) && azp == expectedClientID
            } else {
                audMatches = audArr.contains(expectedClientID)
            }
        } else {
            audMatches = false
        }
        guard audMatches else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "ID token audience mismatch."))
        }
        guard let nonce = claims["nonce"] as? String,
              StepCACryptoUtil.constantTimeEqual(nonce, expectedNonce)
        else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "ID token nonce mismatch."))
        }
        guard let exp = Self.numericClaim(claims["exp"]) else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "ID token is missing expiration."))
        }
        guard exp + 60 > now.timeIntervalSince1970 else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "ID token is already expired."))
        }
        if let nbf = Self.numericClaim(claims["nbf"]) {
            guard nbf - 300 <= now.timeIntervalSince1970 else {
                throw DeviceKeyCertificateRenewalError.oidcFailed(
                    String(localized: "ID token is not valid yet."))
            }
        }
        return StepCACryptoUtil.extractJWTIdentityHint(idToken)
    }

    /// Runs the full OIDC Authorization Code + PKCE S256 flow and returns the validated `id_token`.
    func authenticate(
        provisioner: StepCAProvisioner,
        prefersEphemeralSession: Bool,
        webAuth: any StepCAWebAuthSessionProvider,
        now: Date = Date()
    ) async throws -> TokenResult {
        guard let clientID = provisioner.clientID, !clientID.isEmpty,
              let configEndpoint = provisioner.configurationEndpoint, !configEndpoint.isEmpty
        else {
            throw DeviceKeyCertificateRenewalError.provisionerUnsupported(provisioner.name)
        }

        let discovery = try await fetchDiscovery(configurationEndpoint: configEndpoint)

        let codeVerifier = StepCACryptoUtil.base64URLEncode(try StepCACryptoUtil.randomBytes(count: 32))
        let codeChallenge = StepCACryptoUtil.sha256Base64URL(Data(codeVerifier.utf8))
        let state = StepCACryptoUtil.base64URLEncode(try StepCACryptoUtil.randomBytes(count: 16))
        let nonce = StepCACryptoUtil.base64URLEncode(try StepCACryptoUtil.randomBytes(count: 16))

        var scopeList = provisioner.scopes ?? []
        for reqScope in ["openid", "email", "profile"] where !scopeList.contains(reqScope) {
            scopeList.append(reqScope)
        }

        guard var authComps = URLComponents(string: discovery.authorization_endpoint) else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "Invalid identity provider authorization URL."))
        }
        authComps.queryItems = (authComps.queryItems ?? []) + [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "scope", value: scopeList.joined(separator: " ")),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: nonce),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
        ]
        guard let authURL = authComps.url else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "Could not build sign-in URL."))
        }

        let callbackURL = try await webAuth.authenticate(
            url: authURL,
            callbackScheme: Self.callbackScheme,
            prefersEphemeralSession: prefersEphemeralSession)

        let code = try Self.extractAuthorizationCode(from: callbackURL, expectedState: state)

        guard let tokenURL = Self.validatedHTTPSURL(discovery.token_endpoint) else {
            throw DeviceKeyCertificateRenewalError.oidcFailed(
                String(localized: "Identity provider token URL must use HTTPS."))
        }
        var formPairs: [(String, String)] = [
            ("grant_type", "authorization_code"),
            ("code", code),
            ("redirect_uri", Self.redirectURI),
            ("client_id", clientID),
            ("code_verifier", codeVerifier),
        ]
        if let secret = provisioner.clientSecret, !secret.isEmpty {
            formPairs.append(("client_secret", secret))
        }

        var tokenReq = URLRequest(url: tokenURL)
        tokenReq.httpMethod = "POST"
        tokenReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        tokenReq.setValue("application/json", forHTTPHeaderField: "Accept")
        tokenReq.httpBody = StepCACryptoUtil.formEncodedBody(formPairs)

        let (tokenData, tokenHTTP) = try await StepCAClient.performHTTP(http, request: tokenReq)
        struct TokenResponse: Decodable {
            let id_token: String?
            let error: String?
            let error_description: String?
        }
        let parsed = try? JSONDecoder().decode(TokenResponse.self, from: tokenData)
        guard tokenHTTP.statusCode == 200, let idToken = parsed?.id_token, !idToken.isEmpty else {
            let msg = StepCACryptoUtil.sanitizeRemoteError(parsed?.error_description ?? parsed?.error)
                ?? String(localized: "Token exchange failed (HTTP \(tokenHTTP.statusCode)).")
            throw DeviceKeyCertificateRenewalError.oidcFailed(msg)
        }

        let hint = try Self.validateIDToken(
            idToken,
            expectedIssuer: discovery.issuer,
            expectedClientID: clientID,
            expectedNonce: nonce,
            now: now)

        return TokenResult(idToken: idToken, identityHint: hint)
    }
}
