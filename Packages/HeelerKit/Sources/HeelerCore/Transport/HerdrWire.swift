import Foundation
import HeelerExtensionCore

/// herdr's NDJSON wire format: request `{"id","method","params"}` + "\n",
/// success `{"id","result"}`, failure `{"id","error":{"code","message"}}`.
/// One request per connection; decoding is lenient (unknown fields ignored)
/// because herdr's API has no stability guarantee.
package enum HerdrWire {
    /// Encodes a single request line, trailing newline included.
    package static func requestLine(id: String, method: String) throws -> String {
        try requestLine(id: id, method: method, params: EmptyParams())
    }

    /// Encodes a single request line with a params payload.
    package static func requestLine<P: Encodable>(id: String, method: String, params: P) throws -> String {
        try encodeRequestLine(id: id, method: method, params: params)
    }

    @inline(never)
    private static func encodeRequestLine(id: String, method: String, params: any Encodable) throws -> String {
        let request = EncodedRequest(id: id, method: method, params: params)
        let data: Data
        do {
            data = try JSONEncoder().encode(request)
        } catch {
            throw TransportError.malformedResponse(
                String(localized: "failed to encode request for \(method): \(String(describing: error))"))
        }
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    /// Encodes an `events.subscribe` request line. Subscription kinds go out
    /// in their canonical dotted spelling; pane-scoped entries carry the
    /// pane id the server requires.
    package static func subscribeRequestLine(id: String, subscriptions: [EventSubscription]) throws
        -> String
    {
        try requestLine(
            id: id, method: "events.subscribe",
            params: SubscribeParams(subscriptions: subscriptions.map(WireSubscription.init)))
    }

    /// Decodes one events-channel line. Returns nil for anything that is not
    /// an event line — lenient by design: junk on the stream is dropped,
    /// never fatal.
    package static func decodeEvent(fromLine data: Data) -> HerdrEvent? {
        guard let line = try? JSONDecoder().decode(EventLine.self, from: data) else { return nil }
        return HerdrEvent(kind: HerdrEventKind(wireName: line.event), data: line.data ?? .null)
    }

    /// Decodes one response line: unwraps the envelope, checks id correlation,
    /// and either returns the result or throws the server's error.
    ///
    /// Each herdr API connection serves one request, so the response on a
    /// connection is always for that connection's sole in-flight request.
    /// Success results still require an exact id match. Errors do not: herdr
    /// 0.8.0 answers unparseable requests with `id: ""` (0.9.2 and later
    /// still do for invalid JSON and non-string ids), and herdr 0.8.0 to
    /// 0.9.1 answer `events.subscribe` probe failures with a derived id that
    /// does not echo the request id. Without this fallback those requests
    /// would pend until the deadline instead of failing with the server's
    /// error (#177).
    package static func decodeResult<R: Decodable>(
        _ type: R.Type, fromResponseLine data: Data, requestID: String
    ) throws -> R {
        let lineData = firstLineData(from: data)
        let envelope: ResponseEnvelope<R>
        do {
            envelope = try JSONDecoder().decode(ResponseEnvelope<R>.self, from: lineData)
        } catch {
            throw undecodableResponseError(lineData: lineData)
        }
        try validateResponseHeader(id: envelope.id, error: envelope.error, requestID: requestID)
        guard let result = envelope.result else {
            throw missingResultError()
        }
        return result
    }

    @inline(never)
    private static func firstLineData(from data: Data) -> Data {
        Data(data.prefix(while: { $0 != 0x0A }))
    }

    @inline(never)
    private static func undecodableResponseError(lineData: Data) -> TransportError {
        let preview = String(decoding: lineData.prefix(200), as: UTF8.self)
        return TransportError.malformedResponse(String(localized: "undecodable response line: \(preview)"))
    }

    @inline(never)
    private static func validateResponseHeader(
        id: String?, error: HerdrAPIError?, requestID: String
    ) throws {
        if let error {
            throw error
        }
        guard id == requestID else {
            throw TransportError.malformedResponse(
                String(localized: "response id \(id ?? "<none>") does not match request id \(requestID)"))
        }
    }

    @inline(never)
    private static func missingResultError() -> TransportError {
        TransportError.malformedResponse(String(localized: "response has neither result nor error"))
    }

    private struct EncodedRequest: Encodable {
        let id: String
        let method: String
        let params: any Encodable

        private enum CodingKeys: String, CodingKey {
            case id, method, params
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(method, forKey: .method)
            try container.encode(params, forKey: .params)
        }
    }

    /// The empty `params` object herdr expects on parameterless methods.
    package struct EmptyParams: Encodable, Sendable {
        package init() {}
    }

    private struct SubscribeParams: Encodable {
        let subscriptions: [WireSubscription]
    }

    private struct WireSubscription: Encodable {
        let type: String
        let paneID: String?

        init(_ subscription: EventSubscription) {
            switch subscription {
            case .global(let kind):
                type = kind.rawValue
                paneID = nil
            case .pane(let kind, let paneID):
                type = kind.rawValue
                self.paneID = paneID
            }
        }

        private enum CodingKeys: String, CodingKey {
            case type
            case paneID = "pane_id"
        }
    }

    private struct EventLine: Decodable {
        let event: String
        let data: JSONValue?
    }

    private struct ResponseEnvelope<R: Decodable>: Decodable {
        let id: String?
        let result: R?
        let error: HerdrAPIError?
    }
}

extension HerdrAPIError: Decodable {
    private enum CodingKeys: String, CodingKey {
        case code, message
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let number = try? container.decode(Int.self, forKey: .code) {
            self.init(code: String(number), message: try container.decode(String.self, forKey: .message))
        } else {
            self.init(
                code: try container.decode(String.self, forKey: .code),
                message: try container.decode(String.self, forKey: .message))
        }
    }
}
