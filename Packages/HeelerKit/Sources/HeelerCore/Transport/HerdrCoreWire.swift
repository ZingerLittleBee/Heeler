import Foundation
import HeelerExtensionCore

/// The generation-1 herdr-core API is JSON-RPC, not the Herdr TUI wire
/// protocol. These are its envelope, for the link and the typed records.
package enum HerdrCoreWire {
    package static let generation = 1

    package static func requestPayload(
        id: String, method: String, params: JSONValue = .object([:])
    ) throws -> Data {
        let request: JSONValue = .object([
            "jsonrpc": .string("2.0"), "id": .string(id),
            "method": .string(method), "params": params,
        ])
        return try JSONEncoder().encode(request)
    }

    package static func requestLine(
        id: String, method: String, params: JSONValue = .object([:])
    ) throws -> String {
        String(decoding: try requestPayload(id: id, method: method, params: params), as: UTF8.self) + "\n"
    }

    package static func result(from data: Data, id: String) throws -> JSONValue {
        try result(from: try decodeLine(data), id: id)
    }

    package static func result(from envelope: JSONValue, id: String) throws -> JSONValue {
        guard envelope["jsonrpc"] == .string("2.0"), envelope["id"] == .string(id) else {
            throw malformed(String(localized: "The response is not JSON-RPC 2.0 for the requested id."))
        }
        if let error = envelope["error"], error != .null {
            guard let message = error["message"]?.stringValue else {
                throw malformed(String(localized: "The error response has no message."))
            }
            let kind = error["data"]?["kind"]?.stringValue
                ?? integer(error["code"]).map(String.init) ?? "herdr_core_error"
            let hint = nonEmpty(error["data"]?["hint"]?.stringValue)
            throw HerdrAPIError(code: kind, message: hint.map { "\(message) \($0)" } ?? message)
        }
        guard let result = envelope["result"] else {
            throw malformed(String(localized: "The response has neither a result nor an error."))
        }
        return result
    }

    private struct ResponseHeader: Decodable {
        let id: String?
        let hasMethod: Bool

        private enum CodingKeys: String, CodingKey {
            case id, method
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            hasMethod = container.contains(.method)
            id = try container.decodeIfPresent(String.self, forKey: .id)
        }
    }

    package static func responseID(from data: Data) -> String? {
        guard let header = try? JSONDecoder().decode(ResponseHeader.self, from: data),
            !header.hasMethod
        else { return nil }
        return header.id
    }

    package static func responseEnvelope(from data: Data) -> (id: String, envelope: JSONValue)? {
        guard let envelope = try? decodeLine(data),
            envelope["method"] == nil,
            let id = envelope["id"]?.stringValue
        else { return nil }
        return (id, envelope)
    }

    /// A typed view of a decoded JSON value. Unknown fields are ignored.
    package static func typed<Value: Decodable>(_ value: JSONValue) throws -> Value {
        do {
            return try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(value))
        } catch {
            throw malformed(String(localized: "Invalid \(String(describing: Value.self))."))
        }
    }

    /// A Terminal's address at the codec boundary. Addresses are opaque and
    /// travel inside JSON, so only the two that name no local Terminal are
    /// refused: an empty one, and a federated one, which contains "/".
    package static func address(_ value: String) throws -> String {
        guard !value.isEmpty, !value.contains("/") else {
            throw TransportError.hostFeatureUnavailable(
                feature: String(localized: "Connect directly to the Host that owns this Herdr Core Terminal"))
        }
        return value
    }

    private static func decodeLine(_ data: Data) throws -> JSONValue {
        do { return try JSONDecoder().decode(JSONValue.self, from: data) }
        catch { throw malformed(String(localized: "Invalid JSON response.")) }
    }

    package static func integer(_ value: JSONValue?) -> Int? {
        guard case .number(let number) = value, number.isFinite,
            number.rounded(.towardZero) == number,
            number >= Double(Int.min), number < Double(Int.max)
        else { return nil }
        return Int(number)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func malformed(_ detail: String) -> TransportError {
        .malformedResponse("Herdr Core: \(detail)")
    }
}
