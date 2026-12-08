import Foundation
import Security
import HeelerCore

/// Injectable HTTP transport so `StepCAClient` and `StepCAOIDCClient` are 100% unit-testable.
package protocol StepCAHTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Ephemeral, no-cache, no-cookie, no-redirect `URLSession` transport with explicit
/// TLS trust modes and strict per-request session invalidation (zero retain cycles).
package final class EphemeralStepCAHTTPTransport: StepCAHTTPTransport {
    package enum TrustMode: Sendable {
        case system
        case pinnedRoot(der: Data, allowSystemTrust: Bool)
        case bootstrapRootForHashVerification
    }

    package static let maxResponseBytes = 1_048_576  // 1 MiB cap for CA/IdP JSON & PEM payloads

    private let trustMode: TrustMode

    package init(trustMode: TrustMode = .system) {
        self.trustMode = trustMode
    }

    package convenience init(
        pinnedRootDER: Data? = nil,
        allowSystemTrustWithPinnedRoot: Bool = false,
        expectedBootstrapFingerprintSHA256: String? = nil
    ) {
        if let pinnedRootDER {
            self.init(trustMode: .pinnedRoot(der: pinnedRootDER, allowSystemTrust: allowSystemTrustWithPinnedRoot))
        } else if expectedBootstrapFingerprintSHA256 != nil {
            self.init(trustMode: .bootstrapRootForHashVerification)
        } else {
            self.init(trustMode: .system)
        }
    }

    package func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30

        let delegate = SessionDelegate(trustMode: trustMode)
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer {
            session.finishTasksAndInvalidate()
        }

        let (data, response) = try await withTaskCancellationHandler {
            try await session.data(for: request)
        } onCancel: {
            session.invalidateAndCancel()
        }

        guard let http = response as? HTTPURLResponse else {
            throw DeviceKeyCertificateRenewalError.invalidResponse(statusCode: nil)
        }
        guard data.count <= Self.maxResponseBytes else {
            throw DeviceKeyCertificateRenewalError.invalidResponse(statusCode: http.statusCode)
        }
        return (data, http)
    }

    private final class SessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
        let trustMode: TrustMode

        init(trustMode: TrustMode) {
            self.trustMode = trustMode
            super.init()
        }

        // Never follow HTTP redirects automatically (prevents leaking OTT / OIDC tokens across origins).
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }

        func urlSession(
            _ session: URLSession,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let serverTrust = challenge.protectionSpace.serverTrust
            else {
                completionHandler(.performDefaultHandling, nil)
                return
            }

            switch trustMode {
            case .pinnedRoot(let pinnedRootDER, let allowSystemTrust):
                // Fail closed on corrupt anchor DER or any SecTrust configuration error.
                guard let anchor = SecCertificateCreateWithData(nil, pinnedRootDER as CFData) else {
                    completionHandler(.cancelAuthenticationChallenge, nil)
                    return
                }
                let host = challenge.protectionSpace.host as CFString
                let policy = SecPolicyCreateSSL(true, host)
                guard SecTrustSetPolicies(serverTrust, policy) == errSecSuccess,
                      SecTrustSetAnchorCertificates(serverTrust, [anchor] as CFArray) == errSecSuccess,
                      SecTrustSetAnchorCertificatesOnly(serverTrust, !allowSystemTrust) == errSecSuccess
                else {
                    completionHandler(.cancelAuthenticationChallenge, nil)
                    return
                }
                var error: CFError?
                if SecTrustEvaluateWithError(serverTrust, &error) {
                    completionHandler(.useCredential, URLCredential(trust: serverTrust))
                } else {
                    completionHandler(.cancelAuthenticationChallenge, nil)
                }

            case .bootstrapRootForHashVerification:
                // Authenticated strictly by SHA-256 verification of the returned root cert.
                completionHandler(.useCredential, URLCredential(trust: serverTrust))

            case .system:
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }
}

/// Async client for the `step-ca` HTTPS API (`/provisioners`, `/roots.pem`, `/root/<fp>`, `/1.0/ssh/sign`).
/// `step-ca` provisioner entry returned by `GET /provisioners`.
package struct StepCAProvisioner: Decodable, Sendable, Equatable {
    package let type: String
    package let name: String
    package let clientID: String?
    package let clientSecret: String?
    package let configurationEndpoint: String?
    package let scopes: [String]?
    package let domains: [String]?
}

package struct StepCAProvisionersResponse: Decodable, Sendable {
    package let provisioners: [StepCAProvisioner]
    package let nextCursor: String?
}

package struct StepCAClient: Sendable {
    package static let maxProvisionerPages = 20

    private let http: any StepCAHTTPTransport

    package init(http: any StepCAHTTPTransport = EphemeralStepCAHTTPTransport()) {
        self.http = http
    }

    /// Validates and normalizes a `step-ca` base URL. Strictly requires `https://` and a non-empty host.
    package static func validatedCAURL(_ raw: String) throws -> URL {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DeviceKeyCertificateRenewalError.invalidCAURL
        }
        let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard var comps = URLComponents(string: candidate),
              let scheme = comps.scheme?.lowercased(),
              scheme == "https",
              comps.user == nil,
              comps.password == nil,
              let host = comps.host?.lowercased(),
              !host.isEmpty
        else {
            throw DeviceKeyCertificateRenewalError.invalidCAURL
        }
        comps.scheme = "https"
        comps.host = host
        comps.query = nil
        comps.fragment = nil
        while comps.path.hasSuffix("/") {
            comps.path.removeLast()
        }
        guard let url = comps.url else {
            throw DeviceKeyCertificateRenewalError.invalidCAURL
        }
        return url
    }

    /// Bootstraps a private `step-ca` root certificate using its out-of-band SHA-256 fingerprint
    /// (`GET /root/<fingerprint>`), verifying the returned PEM cert hashes to the exact fingerprint.
    package static func bootstrapRootCertificate(
        caURL: URL,
        expectedFingerprintSHA256 rawFingerprint: String,
        transportFactory: ((String) -> any StepCAHTTPTransport)? = nil
    ) async throws -> (der: Data, fingerprintSHA256: String) {
        guard let normalizedFP = StepCACryptoUtil.normalizedSHA256Fingerprint(rawFingerprint) else {
            throw DeviceKeyCertificateRenewalError.invalidRootFingerprint
        }
        let url = caURL.appendingPathComponent("root").appendingPathComponent(normalizedFP)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"

        let transport = transportFactory?(normalizedFP)
            ?? EphemeralStepCAHTTPTransport(expectedBootstrapFingerprintSHA256: normalizedFP)
        let (data, http) = try await performHTTP(transport, request: req)
        guard http.statusCode == 200 else {
            throw DeviceKeyCertificateRenewalError.caRejected(
                statusCode: http.statusCode,
                detail: extractCAErrorMessage(from: data))
        }

        struct RootResponse: Decodable { let ca: String }
        let pem: String
        if let decoded = try? JSONDecoder().decode(RootResponse.self, from: data) {
            pem = decoded.ca
        } else if let rawPEM = String(data: data, encoding: .utf8) {
            pem = rawPEM
        } else {
            throw DeviceKeyCertificateRenewalError.invalidResponse(statusCode: http.statusCode)
        }

        let certs = StepCACryptoUtil.decodePEMCertificates(pem)
        for der in certs {
            if StepCACryptoUtil.sha256Hex(der) == normalizedFP {
                return (der, normalizedFP)
            }
        }
        throw DeviceKeyCertificateRenewalError.rootFingerprintMismatch
    }

    /// Fetches all provisioners from `GET /provisioners`, following `nextCursor` pagination.
    package func fetchProvisioners(baseURL: URL) async throws -> [StepCAProvisioner] {
        var all: [StepCAProvisioner] = []
        var cursor: String? = nil

        for _ in 0..<Self.maxProvisionerPages {
            var comps = URLComponents(
                url: baseURL.appendingPathComponent("provisioners"),
                resolvingAgainstBaseURL: false)
            if let cursor, !cursor.isEmpty {
                comps?.queryItems = [URLQueryItem(name: "cursor", value: cursor)]
            }
            guard let url = comps?.url else {
                throw DeviceKeyCertificateRenewalError.invalidCAURL
            }
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            let (data, response) = try await Self.performHTTP(http, request: req)
            guard response.statusCode == 200 else {
                throw DeviceKeyCertificateRenewalError.caRejected(
                    statusCode: response.statusCode,
                    detail: Self.extractCAErrorMessage(from: data))
            }
            let page: StepCAProvisionersResponse
            do {
                page = try JSONDecoder().decode(StepCAProvisionersResponse.self, from: data)
            } catch {
                throw DeviceKeyCertificateRenewalError.invalidResponse(statusCode: response.statusCode)
            }
            all.append(contentsOf: page.provisioners)
            if let next = page.nextCursor, !next.isEmpty {
                cursor = next
            } else {
                break
            }
        }
        return all
    }

    /// Selects an OIDC provisioner cleanly without silently falling back when `requestedName`
    /// was explicitly configured.
    package static func selectOIDCProvisioner(
        from provisioners: [StepCAProvisioner],
        requestedName: String
    ) throws -> StepCAProvisioner {
        let requested = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !requested.isEmpty {
            guard let match = provisioners.first(where: { $0.name == requested }) else {
                throw DeviceKeyCertificateRenewalError.provisionerNotFound(requested)
            }
            guard match.type.uppercased() == "OIDC",
                  let cid = match.clientID, !cid.isEmpty,
                  let cfg = match.configurationEndpoint, !cfg.isEmpty
            else {
                throw DeviceKeyCertificateRenewalError.provisionerUnsupported(match.name)
            }
            return match
        }

        if let oidc = provisioners.first(where: {
            $0.type.uppercased() == "OIDC"
                && !($0.clientID ?? "").isEmpty
                && !($0.configurationEndpoint ?? "").isEmpty
        }) {
            return oidc
        }
        throw DeviceKeyCertificateRenewalError.noSupportedProvisioner
    }

    /// Submits `POST /1.0/ssh/sign` and validates the returned OpenSSH user certificate.
    package func submitSSHSign(
        baseURL: URL,
        deviceKey: DeviceKey,
        ott: String,
        principals: [String],
        keyID: String
    ) async throws -> DeviceKeyCertificate {
        struct SignRequest: Encodable {
            let publicKey: String
            let ott: String
            let certType: String
            let keyID: String
            let principals: [String]
        }
        struct SignResponse: Decodable {
            let crt: String?
            let message: String?
        }

        // step-ca's Go api.SSHSignRequest expects PublicKey ([]byte) as standard Base64 of the SSH wire blob.
        let keyFields = deviceKey.authorizedKeysLine(comment: "heeler").split(whereSeparator: \.isWhitespace)
        guard keyFields.count >= 2 else {
            throw DeviceKeyCertificateRenewalError.invalidResponse(statusCode: nil)
        }
        let publicKeyWireBase64 = String(keyFields[1])

        let payload = SignRequest(
            publicKey: publicKeyWireBase64,
            ott: ott,
            certType: "user",
            keyID: keyID,
            principals: principals)

        var req = URLRequest(url: baseURL.appendingPathComponent("1.0/ssh/sign"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await Self.performHTTP(http, request: req)
        let decoded = try? JSONDecoder().decode(SignResponse.self, from: data)
        guard response.statusCode == 200 || response.statusCode == 201 else {
            throw DeviceKeyCertificateRenewalError.caRejected(
                statusCode: response.statusCode,
                detail: StepCACryptoUtil.sanitizeRemoteError(decoded?.message)
                    ?? Self.extractCAErrorMessage(from: data))
        }
        guard let rawCrt = decoded?.crt, !rawCrt.isEmpty else {
            throw DeviceKeyCertificateRenewalError.invalidResponse(statusCode: response.statusCode)
        }

        let trimmedCrt = rawCrt.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if trimmedCrt.hasPrefix(DeviceKeyCertificate.algorithm) {
                return try DeviceKeyCertificate(openSSHLine: trimmedCrt, matching: deviceKey)
            } else if let blob = Data(base64Encoded: trimmedCrt) {
                return try DeviceKeyCertificate(wireBlob: blob, matching: deviceKey)
            } else {
                throw DeviceKeyCertificateRenewalError.invalidResponse(statusCode: response.statusCode)
            }
        } catch let renewalError as DeviceKeyCertificateRenewalError {
            throw renewalError
        } catch {
            throw DeviceKeyCertificateRenewalError.certificateValidationFailed
        }
    }

    package static func performHTTP(
        _ transport: any StepCAHTTPTransport,
        request: URLRequest
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.data(for: request)
        } catch let err as DeviceKeyCertificateRenewalError {
            throw err
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError {
            switch urlError.code {
            case .cancelled:
                throw CancellationError()
            case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
                 .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                 .secureConnectionFailed:
                throw DeviceKeyCertificateRenewalError.untrustedCATLS
            default:
                throw DeviceKeyCertificateRenewalError.caUnreachable(urlError.localizedDescription)
            }
        } catch {
            throw DeviceKeyCertificateRenewalError.caUnreachable(error.localizedDescription)
        }
    }

    package static func extractCAErrorMessage(from data: Data) -> String? {
        struct Msg: Decodable { let message: String?; let error: String? }
        if let parsed = try? JSONDecoder().decode(Msg.self, from: data) {
            return StepCACryptoUtil.sanitizeRemoteError(parsed.message ?? parsed.error)
        }
        return nil
    }
}
