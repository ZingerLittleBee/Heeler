import Foundation
import HeelerExtensionCore
import HeelerCore

/// The messages of a Rex server's control connection (ADR 0049), written by
/// hand from what Rex 0.1.0-preview.14 (API revision 12) was seen to send,
/// and checked unchanged at revision 19 against 0.1.0-preview.23.
///
/// Reading is tolerant: unknown fields are ignored, and a message of an
/// unknown type, an event this build does not know, or a field of the wrong
/// shape costs that one message, never the connection.
package enum RexControlProtocol {
    package static let path = "/api/control"
    package static let subprotocol = "rex.control.v1"
    /// The newest API revision this build speaks, offered in each hello.
    package static let apiRevision = TransportConstants.rexAPIRevision
    /// The oldest API revision this build speaks. A server picks the newest
    /// revision both sides speak, so a server whose newest is older than this
    /// one, or whose oldest is newer than `apiRevision`, is refused.
    package static let minimumAPIRevision = TransportConstants.rexMinimumAPIRevision
    package static let apiRevisions = minimumAPIRevision...apiRevision
    package static let undoableCloseMinimumRevision = 20
    package static let transferWindowMinimumRevision = 22
    /// Rex drops a client whose hello is 512 bytes or more.
    package static let helloByteLimit = 511
    /// Every Rex server accepts messages at least this large; used when a
    /// welcome names no limit.
    package static let minimumMessageLimit = 65536
    package static let setWindowLabelMethod = "session.set_window_label"
    package static let closeBlockMethod = "block.close"
    package static let closeWindowMethod = "session.close_window"
    package static let transferWindowMethod = "session.transfer_window"
    package static let createSessionMethod = "session.create"
    package static let destroySessionMethod = "session.destroy"

    package static func setWindowLabelPayload(sessionID: String, windowID: String, label: String) -> JSONValue {
        .object([
            "session_id": .string(sessionID),
            "window_id": .string(windowID),
            "label": .string(label),
        ])
    }

    package static func closeBlockPayload(sessionID: String, blockID: String, undoable: Bool) -> JSONValue {
        .object([
            "session_id": .string(sessionID),
            "block_id": .string(blockID),
            "undoable": .bool(undoable),
        ])
    }

    package static func closeWindowPayload(sessionID: String, windowID: String, undoable: Bool) -> JSONValue {
        .object([
            "session_id": .string(sessionID),
            "window_id": .string(windowID),
            "undoable": .bool(undoable),
        ])
    }

    package static func transferWindowPayload(
        sessionID: String, windowID: String, toSessionID: String, focus: Bool = false
    ) -> JSONValue {
        .object([
            "session_id": .string(sessionID),
            "window_id": .string(windowID),
            "to_session_id": .string(toSessionID),
            "focus": .bool(focus),
        ])
    }

    package static func createEmptySessionPayload(label: String? = nil) -> JSONValue {
        var payload: [String: JSONValue] = [:]
        if let label, !label.isEmpty {
            payload["label"] = .string(String(label.prefix(128)))
        }
        return .object(payload)
    }

    package static func destroySessionPayload(sessionID: String) -> JSONValue {
        .object(["session_id": .string(sessionID)])
    }
}

/// Who this client says it is in its hello. It never claims to be a Rex app
/// or the Rex command-line tool, and carries nothing personal: no account,
/// device, or host name.
package struct RexClientIdentity: Sendable, Equatable {
    package static let kind = "other"
    package static let platform = "ios"
    /// Rex shows these to other clients, so each stays short.
    package static let fieldByteLimit = 64

    package var name: String
    package var version: String
    package var label: String

    package static var heeler: RexClientIdentity {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return RexClientIdentity(name: "Heeler", version: version ?? "0", label: "Heeler")
    }

    package init(
        name: String,
        version: String,
        label: String
    ) {
        self.name = name
        self.version = version
        self.label = label
    }
}

/// The token a welcome hands out for resuming this client after a dropped
/// connection. It is a credential: it never appears in a description, a
/// log, or an error, and only a hello carries it.
package struct RexReconnectToken: Sendable, Equatable {
    fileprivate let value: String

    package init?(_ value: String) {
        guard !value.isEmpty else { return nil }
        self.value = value
    }
}

extension RexReconnectToken: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    package var description: String { "RexReconnectToken(redacted)" }
    package var debugDescription: String { description }
    package var customMirror: Mirror { Mirror(self, children: [], displayStyle: .struct) }
}

/// The first message: who this client is, and the token of the client it
/// resumes, if any.
package struct RexHello {
    package let identity: RexClientIdentity
    package let reconnectToken: RexReconnectToken?

    /// The hello as one JSON text under `RexControlProtocol.helloByteLimit`,
    /// and whether the token is in it. Identity fields are cut to
    /// `RexClientIdentity.fieldByteLimit`; a token too long to fit is left
    /// out, so the server makes a new client instead of resuming one.
    package func encoded() -> (text: String, carriesToken: Bool) {
        let client = Client(
            kind: RexClientIdentity.kind, platform: RexClientIdentity.platform,
            name: Self.cut(identity.name), version: Self.cut(identity.version), label: Self.cut(identity.label))
        if let reconnectToken {
            let text = Self.text(Message(reconnectToken: reconnectToken.value, client: client))
            if text.utf8.count <= RexControlProtocol.helloByteLimit { return (text, true) }
        }
        return (Self.text(Message(reconnectToken: nil, client: client)), false)
    }

    private struct Client: Encodable {
        package let kind: String
        package let platform: String
        package let name: String
        package let version: String
        package let label: String
    }

    private struct Message: Encodable {
        package let type = "hello"
        package let reconnectToken: String?
        package let client: Client
        package let apiRevision = RexControlProtocol.apiRevision
        package let apiMinRevision = RexControlProtocol.minimumAPIRevision

        private enum CodingKeys: String, CodingKey {
            case type
            case reconnectToken = "reconnect_token"
            case client
            case apiRevision = "api_revision"
            case apiMinRevision = "api_min_revision"
        }
    }

    private static func text(_ message: Message) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Strings and integers always encode.
        let data = (try? encoder.encode(message)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Whole characters only, so the text stays valid UTF-8.
    private static func cut(_ field: String) -> String {
        var result = ""
        var bytes = 0
        for character in field {
            let size = character.utf8.count
            guard bytes + size <= RexClientIdentity.fieldByteLimit else { break }
            result.append(character)
            bytes += size
        }
        return result
    }

    package init(
        identity: RexClientIdentity,
        reconnectToken: RexReconnectToken?
    ) {
        self.identity = identity
        self.reconnectToken = reconnectToken
    }
}

/// What a server answered a hello with.
package struct RexWelcome: Sendable {
    package let protocolName: String?
    package let apiRevision: Int?
    package let serverRevision: Int?
    package let minimumRevision: Int?
    package let maxMessageBytes: Int?
    package let clientID: String?
    package let reconnectToken: RexReconnectToken?
    /// The server kept the client the hello's token named. A welcome that
    /// leaves this out, or says null, made a new client.
    package let resumed: Bool

    package init(_ message: JSONValue) {
        protocolName = message["protocol"]?.stringValue
        apiRevision = message["api_revision"]?.rexInteger
        serverRevision = message["api_server_revision"]?.rexInteger
        minimumRevision = message["api_min_revision"]?.rexInteger
        maxMessageBytes = message["limits"]?["max_message_bytes"]?.rexInteger
        clientID = message["client"]?["id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        reconnectToken = message["client"]?["reconnect_token"]?.stringValue.flatMap(RexReconnectToken.init)
        resumed = message["client"]?["resumed"] == .bool(true)
    }

    package var offer: RexServerOffer {
        RexServerOffer(
            protocolName: protocolName, apiRevision: apiRevision, serverRevision: serverRevision,
            minimumRevision: minimumRevision)
    }

    package init(
        protocolName: String?,
        apiRevision: Int?,
        serverRevision: Int?,
        minimumRevision: Int?,
        maxMessageBytes: Int?,
        clientID: String?,
        reconnectToken: RexReconnectToken?,
        resumed: Bool
    ) {
        self.protocolName = protocolName
        self.apiRevision = apiRevision
        self.serverRevision = serverRevision
        self.minimumRevision = minimumRevision
        self.maxMessageBytes = maxMessageBytes
        self.clientID = clientID
        self.reconnectToken = reconnectToken
        self.resumed = resumed
    }
}

/// What a server offered that this build could not use. Every field is nil
/// when the server closed the connection before it welcomed this client.
package struct RexServerOffer: Sendable, Equatable {
    package var protocolName: String?
    package var apiRevision: Int?
    package var serverRevision: Int?
    package var minimumRevision: Int?

    package static let unknown = RexServerOffer()

    /// The newest revision the server said it speaks, for telling the user.
    package var newestRevision: Int? { serverRevision ?? apiRevision }

    package init(
        protocolName: String? = nil,
        apiRevision: Int? = nil,
        serverRevision: Int? = nil,
        minimumRevision: Int? = nil
    ) {
        self.protocolName = protocolName
        self.apiRevision = apiRevision
        self.serverRevision = serverRevision
        self.minimumRevision = minimumRevision
    }
}

/// An error a server answered a request with.
package struct RexServerError: Error, Sendable, Equatable {
    /// The server's code, such as `session_not_found`. Kept as sent, so a
    /// code this build does not know still reaches the caller.
    package let code: String
    package let message: String
    /// The HTTP-style status the server paired with the code.
    package let status: Int?

    package enum Kind: Sendable, Equatable {
        case badRequest
        case notFound
        case conflict
        case notSupported
        case refused
        case tooLarge
        case revisionTooLow
        case timedOut
        case serverFailure
        case other
    }

    /// The code's meaning; a code this build does not know is read by its status.
    package var kind: Kind {
        switch code {
        case "bad_request": .badRequest
        case "not_found", "method_not_found", "session_not_found": .notFound
        case "conflict", "client_unavailable": .conflict
        case "not_supported": .notSupported
        case "refused": .refused
        case "too_large": .tooLarge
        case "revision_too_low": .revisionTooLow
        case "timeout": .timedOut
        case "internal": .serverFailure
        default:
            switch status ?? 0 {
            case 400: .badRequest
            case 403: .refused
            case 404: .notFound
            case 409: .conflict
            case 413: .tooLarge
            case 504: .timedOut
            case 500...599: .serverFailure
            default: .other
            }
        }
    }

    package init(
        code: String,
        message: String,
        status: Int?
    ) {
        self.code = code
        self.message = message
        self.status = status
    }
}

/// One answer to a request: its result and where it falls among events.
package struct RexResponse: Sendable {
    package let method: String
    /// The seq of the last event the server queued before it began this
    /// request; 0 when it had queued none, or the response named no seq. An
    /// event with this seq or a lower one is already part of the result.
    package let seq: UInt64
    package let deliveredEventCount: UInt64
    private let message: Data

    package init(method: String, seq: UInt64, message: Data, deliveredEventCount: UInt64 = 0) {
        self.method = method
        self.seq = seq
        self.deliveredEventCount = deliveredEventCount
        self.message = message
    }

    /// The result, decoded as `Result`. A response without one decodes as
    /// an empty object.
    package func result<Result: Decodable>(_ type: Result.Type = Result.self) throws(RexControlError) -> Result {
        do {
            let envelope = try JSONDecoder().decode(ResultEnvelope<Result>.self, from: message)
            if let payload = envelope.payload { return payload }
            return try JSONDecoder().decode(Result.self, from: Data("{}".utf8))
        } catch {
            throw .unreadableResult(method: method)
        }
    }

    private struct ResultEnvelope<Payload: Decodable>: Decodable {
        package let payload: Payload?
    }
}

/// One event a server pushed, with its place in the connection's sequence.
package struct RexControlEvent: Sendable, Equatable {
    package let seq: UInt64
    /// The session a session event came wrapped in; nil for server-wide events.
    package let sessionID: String?
    package let body: RexEventBody

    package init(
        seq: UInt64,
        sessionID: String?,
        body: RexEventBody
    ) {
        self.seq = seq
        self.sessionID = sessionID
        self.body = body
    }
}

/// The events this build reads. Others are skipped.
package enum RexEventBody: Sendable, Equatable {
    case sessionCreated(sessionID: String, label: String?)
    case sessionDestroyed(sessionID: String)
    case sessionMoved(sessionID: String, beforeSessionID: String?)
    case sessionLabelChanged(label: String?)
    case sessionViewChanged(revision: Int?)
    case windowCreated(windowID: String, label: String?)
    case windowClosed(windowID: String)
    case windowLabelChanged(windowID: String, label: String?)
    case activeWindowChanged(windowID: String?)
    case blockCreated(blockID: String)
    case blockClosed(blockID: String)
    case blockOwnerChanged(blockID: String, owner: String?, previousOwner: String?, reason: String?)
    /// An event a block's creator raised, such as a terminal's process change.
    case blockEvent(blockID: String, creatorName: String?, name: String, payload: JSONValue?)
    /// An event this build knows whose fields it could not read. What it
    /// changed is unknown, so whatever was built from events needs a fresh read.
    case unreadable(name: String)
}

/// What one inbound text message is.
package enum RexInbound: Sendable {
    case welcome(RexWelcome)
    case response(id: String, seq: UInt64?, outcome: Outcome)
    /// `seq` is nil when the event carried none readable; `event` is nil for
    /// an event this build does not know.
    case event(seq: UInt64?, event: (sessionID: String?, body: RexEventBody)?)
    /// Not JSON, of an unknown type, or missing what its type needs.
    case skipped

    package enum Outcome: Sendable {
        case result(Data)
        case error(RexServerError)
    }

    private struct InboundHeader: Decodable {
        package let type: String?
        package let id: String?
        package let seq: UInt64?
        package let error: RexServerError?

        private enum CodingKeys: String, CodingKey {
            case type, id, seq, error
        }

        private enum ErrorKeys: String, CodingKey {
            case code, message, status
        }

        package init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try? container.decode(String.self, forKey: .type)
            id = try? container.decode(String.self, forKey: .id)
            if let number = try? container.decode(Double.self, forKey: .seq),
                number.rounded() == number, number >= 0, number <= 9_007_199_254_740_992
            {
                seq = UInt64(number)
            } else {
                seq = nil
            }
            if container.contains(.error), (try? container.decodeNil(forKey: .error)) != true {
                if let err = try? container.nestedContainer(keyedBy: ErrorKeys.self, forKey: .error) {
                    let code = (try? err.decode(String.self, forKey: .code)) ?? ""
                    let message = (try? err.decode(String.self, forKey: .message)) ?? ""
                    let status: Int?
                    if let value = try? err.decode(Double.self, forKey: .status),
                        value.rounded() == value, abs(value) <= 9_007_199_254_740_992
                    {
                        status = Int(value)
                    } else {
                        status = nil
                    }
                    error = RexServerError(code: code, message: message, status: status)
                } else {
                    error = RexServerError(code: "", message: "", status: nil)
                }
            } else {
                error = nil
            }
        }
    }

    package init(text: String) {
        self.init(data: Data(text.utf8))
    }

    package init(data: Data) {
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(InboundHeader.self, from: data) else {
            self = .skipped
            return
        }
        switch header.type {
        case "response":
            guard let id = header.id else {
                self = .skipped
                return
            }
            if let error = header.error {
                self = .response(id: id, seq: header.seq, outcome: .error(error))
            } else {
                self = .response(id: id, seq: header.seq, outcome: .result(data))
            }
        case "welcome":
            guard let message = try? decoder.decode(JSONValue.self, from: data) else {
                self = .skipped
                return
            }
            self = .welcome(RexWelcome(message))
        case "event":
            guard let message = try? decoder.decode(JSONValue.self, from: data) else {
                self = .skipped
                return
            }
            self = .event(seq: header.seq, event: Self.event(message["payload"]))
        default:
            self = .skipped
        }
    }

    private static func event(_ envelope: JSONValue?) -> (sessionID: String?, body: RexEventBody)? {
        guard let name = envelope?["type"]?.stringValue else { return nil }
        let fields = envelope?["payload"]
        guard name == "session_event" else {
            return body(name: name, fields: fields, sessionID: nil).map { (nil, $0) }
        }
        let sessionID = fields?["session_id"]?.stringValue
        let inner = fields?["event"]
        guard let innerName = inner?["type"]?.stringValue else {
            return (sessionID, .unreadable(name: name))
        }
        return body(name: innerName, fields: inner?["payload"], sessionID: sessionID).map { (sessionID, $0) }
    }

    private static func body(name: String, fields: JSONValue?, sessionID: String?) -> RexEventBody? {
        func text(_ key: String) -> String? { fields?[key]?.stringValue }
        func required(_ key: String, _ make: (String) -> RexEventBody) -> RexEventBody {
            text(key).map(make) ?? .unreadable(name: name)
        }
        switch name {
        case "session_created":
            guard let session = fields?["session"], let id = session["session_id"]?.stringValue else {
                return .unreadable(name: name)
            }
            return .sessionCreated(sessionID: id, label: session["label"]?.stringValue)
        case "session_destroyed":
            guard let id = text("session_id") ?? sessionID else { return .unreadable(name: name) }
            return .sessionDestroyed(sessionID: id)
        case "session_moved":
            guard let id = text("session_id") ?? sessionID else { return .unreadable(name: name) }
            return .sessionMoved(sessionID: id, beforeSessionID: text("before_session_id"))
        case "session_label_changed":
            return .sessionLabelChanged(label: text("label"))
        case "session_view_changed":
            return .sessionViewChanged(revision: fields?["revision"]?.rexInteger)
        case "window_created":
            return required("window_id") { .windowCreated(windowID: $0, label: text("label")) }
        case "window_closed":
            return required("window_id") { .windowClosed(windowID: $0) }
        case "window_label_changed":
            return required("window_id") { .windowLabelChanged(windowID: $0, label: text("label")) }
        case "active_window_changed":
            return .activeWindowChanged(windowID: text("window_id"))
        case "block_created":
            return required("block_id") { .blockCreated(blockID: $0) }
        case "block_closed":
            return required("block_id") { .blockClosed(blockID: $0) }
        case "block_owner_changed":
            return required("block_id") {
                .blockOwnerChanged(blockID: $0, owner: text("owner"), previousOwner: text("previous"), reason: text("reason"))
            }
        case "block_event":
            guard let blockID = text("block_id"), let eventName = text("name") else { return .unreadable(name: name) }
            return .blockEvent(blockID: blockID, creatorName: text("creator_name"), name: eventName, payload: fields?["payload"])
        default:
            return nil
        }
    }
}

extension JSONValue {
    /// A whole number that fits an `Int`.
    fileprivate var rexInteger: Int? {
        guard case .number(let value) = self, value.rounded() == value, abs(value) <= 9_007_199_254_740_992 else {
            return nil
        }
        return Int(value)
    }

    fileprivate var rexSeq: UInt64? {
        rexInteger.flatMap { $0 >= 0 ? UInt64($0) : nil }
    }
}
