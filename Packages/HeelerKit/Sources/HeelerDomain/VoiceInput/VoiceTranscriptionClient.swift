import Foundation
import Synchronization

/// One recording on its way to a speech service.
package struct VoiceTranscriptionRequest: Sendable {
    package let endpoint: VoiceInputEndpoint
    package let apiKey: String
    /// 16 kHz mono 16-bit WAV.
    package let audio: Data
    package let options: VoiceInputRequestOptions
    /// Names and terms to spell, already split and cleaned.
    package let keywords: [String]
    /// The Prompt as the user saved it, sent as written; empty when unset.
    package let prompt: String

    package init(
        endpoint: VoiceInputEndpoint,
        apiKey: String,
        audio: Data,
        options: VoiceInputRequestOptions,
        keywords: [String],
        prompt: String
    ) {
        self.endpoint = endpoint
        self.apiKey = apiKey
        self.audio = audio
        self.options = options
        self.keywords = keywords
        self.prompt = prompt
    }
}

/// Why a transcription produced no text, in words the Composer can show.
package enum VoiceTranscriptionError: Error, Equatable, Sendable {
    case invalidSettings(String)
    case unauthorized(String?)
    case rejected(status: Int, message: String?)
    case unavailable(status: Int, message: String?)
    /// A redirect is refused rather than followed: it would resend the
    /// recording to a host the user never confirmed.
    case redirected(to: String?)
    /// An error the service names by its own code rather than an HTTP
    /// status, such as one in a Volcengine error frame.
    case failed(code: Int, message: String?)
    case emptyTranscript
    case unreadableResponse
    case timedOut
    case network(String)

    package var message: String {
        switch self {
        case .invalidSettings(let detail):
            detail
        case .unauthorized(let detail):
            Self.joined(String(localized: "The speech service rejected the API key."), detail)
        case .rejected(let status, let detail):
            Self.joined(String(localized: "The speech service refused the recording (HTTP \(status))."), detail)
        case .unavailable(let status, let detail):
            Self.joined(String(localized: "The speech service is unavailable (HTTP \(status))."), detail)
        case .redirected(let host):
            if let host {
                String(localized: "The speech service redirected to \(host). Voice Input does not follow redirects; check the URL.")
            } else {
                String(localized: "The speech service redirected the request. Voice Input does not follow redirects; check the URL.")
            }
        case .failed(let code, let detail):
            Self.joined(String(localized: "The speech service returned error \(code)."), detail)
        case .emptyTranscript:
            String(localized: "No speech was recognized.")
        case .unreadableResponse:
            String(localized: "The speech service sent a response Voice Input could not read.")
        case .timedOut:
            String(localized: "The speech service took too long to answer.")
        case .network(let detail):
            Self.joined(String(localized: "Couldn't reach the speech service."), detail)
        }
    }

    /// Whether the fix is in Voice Input's settings.
    package var suggestsSettings: Bool {
        switch self {
        case .invalidSettings, .unauthorized, .redirected:
            true
        case .rejected(let status, _):
            status == 404
        default:
            false
        }
    }

    private static func joined(_ summary: String, _ detail: String?) -> String {
        guard let detail, !detail.isEmpty else { return summary }
        return "\(summary) \(detail)"
    }
}

/// The network boundary, so the request and its handling are tested without
/// a server.
package protocol VoiceTranscriptionHTTP: Sendable {
    func upload(_ request: URLRequest, body: Data) async throws -> (Data, HTTPURLResponse)
}

package final class URLSessionVoiceTranscriptionHTTP: VoiceTranscriptionHTTP {
    private let sessionBox: Mutex<URLSession?>

    package init(protocolClasses: [AnyClass]? = nil) {
        if let protocolClasses {
            sessionBox = Mutex(Self.makeSession(protocolClasses: protocolClasses))
        } else {
            sessionBox = Mutex(nil)
        }
    }

    deinit {
        sessionBox.withLock { $0 }?.finishTasksAndInvalidate()
    }

    package func upload(_ request: URLRequest, body: Data) async throws -> (Data, HTTPURLResponse) {
        let session = sessionBox.withLock { existing in
            if let existing { return existing }
            let created = Self.makeSession(protocolClasses: nil)
            existing = created
            return created
        }
        let (data, response) = try await session.upload(for: request, from: body)
        guard let http = response as? HTTPURLResponse else {
            throw VoiceTranscriptionError.unreadableResponse
        }
        return (data, http)
    }

    private static func makeSession(protocolClasses: [AnyClass]?) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        return URLSession(
            configuration: configuration, delegate: VoiceTranscriptionRedirectRefusal(), delegateQueue: nil)
    }
}

/// Declining a redirect hands back the 3xx response itself. URLSession would
/// otherwise resend the multipart body on 307 and 308.
package final class VoiceTranscriptionRedirectRefusal: NSObject, URLSessionTaskDelegate, Sendable {
    package func urlSession(
        _: URLSession,
        task _: URLSessionTask,
        willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

package struct VoiceTranscriptionClient: Sendable {
    package let http: any VoiceTranscriptionHTTP

    package init(http: any VoiceTranscriptionHTTP = URLSessionVoiceTranscriptionHTTP()) {
        self.http = http
    }

    package func transcribe(_ request: VoiceTranscriptionRequest) async throws -> String {
        let (urlRequest, body) = try Self.makeRequest(request)
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await http.upload(urlRequest, body: body)
        } catch let error as VoiceTranscriptionError {
            throw error
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            if error.code == .timedOut { throw VoiceTranscriptionError.timedOut }
            throw VoiceTranscriptionError.network(error.localizedDescription)
        }
        return try Self.transcript(from: data, response: response)
    }

    package static func makeRequest(
        _ request: VoiceTranscriptionRequest,
        boundary: String = "heeler-\(UUID().uuidString)"
    ) throws -> (URLRequest, Data) {
        let (format, url) = try upload(of: request.endpoint)
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = 90
        urlRequest.setValue(format.keyPrefix + request.apiKey, forHTTPHeaderField: format.keyHeader)
        urlRequest.setValue(
            "multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        let body = multipartBody(
            boundary: boundary, fields: try fields(for: request), audio: request.audio)
        return (urlRequest, body)
    }

    /// Form fields besides the file, in order.
    package static func fields(for request: VoiceTranscriptionRequest) throws -> [(name: String, value: String)] {
        do { try request.options.validate(for: request.endpoint) } catch {
            throw VoiceTranscriptionError.invalidSettings(error.message)
        }
        let format = try upload(of: request.endpoint).format
        var fields: [(name: String, value: String)] = [(format.modelField, request.endpoint.model)] + format.fixedFields
        switch request.endpoint.languageField {
        case .none:
            break
        case .primary:
            if let language = request.options.languages.first { fields.append(("language", language)) }
        case .candidates(let first, let additional):
            for (index, language) in request.options.languages.enumerated() {
                fields.append((index == 0 ? first : additional, language))
            }
        }
        if request.endpoint.takesKeywords {
            fields += request.keywords.map { ("keywords[]", $0) }
        } else if let optional = format.optionalKeywords, request.options.sendsKeywords {
            fields += optional.terms(from: request.keywords).map { (optional.field, $0) }
        }
        if format.acceptsPrompt, !request.prompt.isEmpty {
            fields.append(("prompt", request.prompt))
        }
        if request.endpoint.sendsResponseFormat {
            fields.append(("response_format", "json"))
        }
        // A Custom override replaces the generated field, never appends a
        // second prompt or response_format. Validation fences file/model.
        for field in request.options.fields {
            fields.removeAll { $0.name == field.name }
            fields += field.values.map { (field.name, $0) }
        }
        return fields
    }

    /// Only an upload service has a multipart shape.
    private static func upload(of endpoint: VoiceInputEndpoint) throws -> (format: VoiceInputUploadFormat, url: URL) {
        guard let upload = endpoint.upload else {
            throw VoiceTranscriptionError.invalidSettings(
                String(localized: "This service doesn't take uploaded recordings."))
        }
        return upload
    }

    package static func multipartBody(
        boundary: String,
        fields: [(name: String, value: String)],
        audio: Data
    ) -> Data {
        var body = Data()
        func append(_ text: String) { body.append(Data(text.utf8)) }
        for field in fields {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(field.name)\"\r\n\r\n")
            append("\(field.value)\r\n")
        }
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\n")
        append("Content-Type: audio/wav\r\n\r\n")
        body.append(audio)
        append("\r\n--\(boundary)--\r\n")
        return body
    }

    package static func transcript(from data: Data, response: HTTPURLResponse) throws -> String {
        let status = response.statusCode
        switch status {
        case 200..<300:
            let text: String
            if let decoded = try? JSONDecoder().decode(TranscriptBody.self, from: data) {
                text = decoded.text
            } else if isPlainText(response), let plain = String(data: data, encoding: .utf8) {
                text = plain
            } else {
                throw VoiceTranscriptionError.unreadableResponse
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw VoiceTranscriptionError.emptyTranscript }
            return trimmed
        default:
            throw failure(of: response, body: data)
        }
    }

    /// Why a response that is not a success failed. A WebSocket handshake
    /// that is refused answers the same way.
    package static func failure(of response: HTTPURLResponse, body data: Data) -> VoiceTranscriptionError {
        let status = response.statusCode
        switch status {
        case 300..<400:
            let location = response.value(forHTTPHeaderField: "Location")
                .flatMap { URL(string: $0, relativeTo: response.url)?.host() }
            return .redirected(to: location)
        case 401, 403:
            return .unauthorized(errorMessage(in: data))
        case 408, 429, 500..<600:
            return .unavailable(status: status, message: errorMessage(in: data))
        default:
            return .rejected(status: status, message: errorMessage(in: data))
        }
    }

    /// OpenAI-style `{"error":{"message":…}}`, plus the shapes other hosts
    /// use: `{"error":"…"}`, `{"message":…}`, `{"detail":…}`.
    package static func errorMessage(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let candidates: [Any?] = [
            (object["error"] as? [String: Any])?["message"],
            object["error"],
            object["message"],
            (object["detail"] as? [String: Any])?["message"],
            object["detail"],
        ]
        for candidate in candidates {
            if let text = candidate as? String {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                return String(trimmed.prefix(240))
            }
        }
        return nil
    }

    private static func isPlainText(_ response: HTTPURLResponse) -> Bool {
        response.value(forHTTPHeaderField: "Content-Type")?.lowercased().hasPrefix("text/plain")
            ?? false
    }

    private struct TranscriptBody: Decodable {
        let text: String
    }
}
