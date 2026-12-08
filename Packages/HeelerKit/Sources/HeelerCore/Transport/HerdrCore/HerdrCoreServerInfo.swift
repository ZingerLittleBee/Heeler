import Foundation
import HeelerExtensionCore

/// The core cannot serve this app until it is updated. Never retried: the same
/// core gives the same answer until someone updates it on that machine.
package struct HerdrCoreUpdateRequired: Error, Equatable, Sendable {
    /// What gave it away: an `error.data.kind`, or the failed `hello` check.
    package let kind: String

    package init(kind: String) {
        self.kind = kind
    }
}

/// What a framed `hello` reply says about the core. The version is advisory;
/// the generation and the features decide.
package struct HerdrCoreServerInfo: Equatable, Sendable {
    package static let requiredFeatures: Set<String> = ["framed", "attach", "events", "status"]
    /// Kinds that only an older core gives this app's requests. Every domain
    /// error shares one code, so these are told apart by `error.data.kind`.
    package static let updateRequiredKinds: Set<String> = [
        "needs_framed", "unknown_method", "unsupported_generation",
    ]

    package let version: String
    package let generation: Int
    package let features: Set<String>
    package let coreID: String

    /// The plain line that switches a connection to frames. It never carries
    /// a `core` field, which would register the connection as a peer core.
    package static func helloRequestLine(id: String) throws -> String {
        try HerdrCoreWire.requestLine(
            id: id, method: "hello",
            params: .object([
                "generation": .number(Double(HerdrCoreWire.generation)),
                "framed": .bool(true),
            ]))
    }

    package static func result(from data: Data, id: String) throws -> JSONValue {
        do {
            return try HerdrCoreWire.result(from: data, id: id)
        } catch let error as HerdrAPIError where updateRequiredKinds.contains(error.code) {
            throw HerdrCoreUpdateRequired(kind: error.code)
        }
    }

    package static func result(from envelope: JSONValue, id: String) throws -> JSONValue {
        do {
            return try HerdrCoreWire.result(from: envelope, id: id)
        } catch let error as HerdrAPIError where updateRequiredKinds.contains(error.code) {
            throw HerdrCoreUpdateRequired(kind: error.code)
        }
    }

    package init(hello: JSONValue) throws {
        guard let generation = HerdrCoreWire.integer(hello["generation"]),
            generation == HerdrCoreWire.generation
        else { throw HerdrCoreUpdateRequired(kind: "generation") }
        guard case .array(let listed) = hello["features"] else {
            throw HerdrCoreUpdateRequired(kind: "features")
        }
        let features = Set(listed.compactMap(\.stringValue))
        guard Self.requiredFeatures.isSubset(of: features) else {
            throw HerdrCoreUpdateRequired(kind: "features")
        }
        guard hello["framed"] == .bool(true) else {
            throw HerdrCoreUpdateRequired(kind: "framed")
        }
        guard let coreID = hello["core"]?["id"]?.stringValue, !coreID.isEmpty else {
            throw TransportError.malformedResponse(String(localized: "Herdr Core: The hello response has no core id."))
        }
        self.generation = generation
        self.features = features
        self.coreID = coreID
        version = hello["version"]?.stringValue ?? ""
    }
}

/// `server.status`, which answers on a framed channel 0 before any subscribe.
package struct HerdrCoreServerStatus: Equatable, Sendable {
    package let coreID: String
    package let version: String
    package let pid: Int
    package let uptimeMilliseconds: Int
    package let live: Int
    package let finished: Int
    /// The `herdr-core hold` processes the core's Terminals run under, which
    /// start them with the hold's environment, not the core's: `holders[].pid`
    /// and `holder.pid`, each once, in that order. Empty until a first Terminal.
    package let holderPIDs: [Int]

    package init(result: JSONValue) throws {
        guard let coreID = result["core"]?["id"]?.stringValue,
            let pid = HerdrCoreWire.integer(result["pid"]),
            let uptime = HerdrCoreWire.integer(result["uptime_ms"])
        else {
            throw TransportError.malformedResponse(
                String(localized: "Herdr Core: The server status has no core, pid or uptime."))
        }
        self.coreID = coreID
        self.pid = pid
        uptimeMilliseconds = uptime
        version = result["version"]?.stringValue ?? ""
        live = HerdrCoreWire.integer(result["live"]) ?? 0
        finished = HerdrCoreWire.integer(result["finished"]) ?? 0
        var holders: [JSONValue] = []
        if case .array(let listed) = result["holders"] { holders = listed }
        if let current = result["holder"] { holders.append(current) }
        var holderPIDs: [Int] = []
        for holder in holders {
            guard let pid = HerdrCoreWire.integer(holder["pid"]), pid > 0, !holderPIDs.contains(pid) else { continue }
            holderPIDs.append(pid)
        }
        self.holderPIDs = holderPIDs
    }
}
