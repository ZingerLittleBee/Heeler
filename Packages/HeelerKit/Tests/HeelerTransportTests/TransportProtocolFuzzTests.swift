import Foundation
import Testing
import HeelerCore
import HeelerExtensionCore
import HeelerTransport
import HeelerCoreTestSupport

@Suite("Transport protocol fuzz and property tests")
struct TransportProtocolFuzzTests {
    @Test func webSocketHandshakeRoundTripsAndRejectsMutatedResponses() throws {
        try FuzzRunner.check(
            label: "websocket-handshake",
            baseSeed: 0x74A1_0001,
            iterations: 250,
            generate: { rng -> (String, String, String, Data, Data, Data) in
                let path = "/" + FuzzGenerators.safeIdentifier(rng: &rng, lengthRange: 1...24)
                let host = FuzzGenerators.safeIdentifier(rng: &rng, lengthRange: 1...24)
                let subprotocol = FuzzGenerators.safeIdentifier(rng: &rng, lengthRange: 1...20)
                let nonce = rng.nextBytes(count: 16)
                let trailing = rng.nextBytes(countRange: 0...64)
                let mutatedHeader = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...256)
                return (path, host, subprotocol, nonce, trailing, mutatedHeader)
            },
            property: { input in
                let handshake = try WebSocketHandshake(
                    path: input.0,
                    host: input.1,
                    subprotocol: input.2,
                    nonce: input.3
                )
                let accept = WebSocketHandshake.acceptValue(forKey: handshake.key)
                let validHeader = [
                    "HTTP/1.1 101 Switching Protocols",
                    "Upgrade: websocket",
                    "Connection: keep-alive, Upgrade",
                    "Sec-WebSocket-Accept: \(accept)",
                    "Sec-WebSocket-Protocol: \(input.2)",
                    "", "",
                ].joined(separator: "\r\n")
                let validBytes = Data(validHeader.utf8) + input.4
                let leftover = try handshake.response(from: validBytes)
                guard leftover == input.4 else {
                    throw FuzzInvariantViolation("handshake leftover bytes mismatch")
                }

                let wrongAcceptHeader = validHeader.replacingOccurrences(of: accept, with: "AAAAAAAAAAAAAAAAAAAAAAAAAAA=")
                do {
                    _ = try handshake.response(from: Data(wrongAcceptHeader.utf8))
                    throw FuzzInvariantViolation("handshake accepted wrong Sec-WebSocket-Accept")
                } catch let error as WebSocketError {
                    guard case .upgradeInvalid(.wrongAccept) = error else {
                        throw FuzzInvariantViolation("expected wrongAccept, got \(error)")
                    }
                }

                let partial = Data(validHeader.utf8.prefix(max(0, validHeader.utf8.count - 3)))
                let partialOutcome = try handshake.response(from: partial)
                guard partialOutcome == nil else {
                    throw FuzzInvariantViolation("incomplete handshake header returned non-nil")
                }

                do {
                    _ = try handshake.response(from: input.5)
                } catch is WebSocketError {
                }
            }
        )
    }

    @Test func webSocketHandshakeRejectsOversizedAndInvalidRequests() throws {
        try FuzzRunner.check(
            label: "websocket-handshake-request-validation",
            baseSeed: 0x74A1_0002,
            iterations: 200,
            generate: { rng -> (String, String, String, Data) in
                let path = FuzzGenerators.utf8String(rng: &rng, tokenCountRange: 0...20)
                let host = FuzzGenerators.utf8String(rng: &rng, tokenCountRange: 0...20)
                let sub = FuzzGenerators.utf8String(rng: &rng, tokenCountRange: 0...20)
                let nonceCount = rng.pick(from: [0, 8, 15, 16, 17, 32]) ?? 16
                let nonce = rng.nextBytes(count: nonceCount)
                return (path, host, sub, nonce)
            },
            property: { input in
                do {
                    let hs = try WebSocketHandshake(
                        path: input.0,
                        host: input.1,
                        subprotocol: input.2,
                        nonce: input.3
                    )
                    guard input.0.hasPrefix("/"), input.3.count == 16, !input.2.contains(",") else {
                        throw FuzzInvariantViolation("invalid request accepted by WebSocketHandshake")
                    }
                    guard !hs.request.isEmpty else {
                        throw FuzzInvariantViolation("empty handshake request generated")
                    }
                } catch is WebSocketError {
                }
            }
        )

        let baseline = try WebSocketHandshake(
            path: "/api/control",
            host: "localhost",
            subprotocol: "rex.control.v1",
            nonce: Data(repeating: 7, count: 16)
        )
        let oversized = Data(repeating: 0x41, count: WebSocketHandshake.maximumResponseHeaderBytes + 1)
        do {
            _ = try baseline.response(from: oversized)
            Issue.record("expected responseHeaderTooLarge")
        } catch {
            if case .upgradeInvalid(.responseHeaderTooLarge) = error {
            } else {
                Issue.record("expected responseHeaderTooLarge, got \(error)")
            }
        }
    }

    @Test func rexControlWireInboundResistsHostilePayloads() throws {
        try FuzzRunner.check(
            label: "rex-control-wire-inbound",
            baseSeed: 0x74A1_0003,
            iterations: 300,
            generate: { rng -> Data in
                switch rng.nextInt(in: 0...3) {
                case 0:
                    let type = rng.pick(from: ["welcome", "response", "event", "unknown"]) ?? "event"
                    let eventType = rng.pick(from: [
                        "session_event", "session_created", "session_destroyed", "session_moved",
                        "window_created", "window_closed", "block_created", "block_closed",
                        "block_owner_changed", "block_event", "future_event",
                    ]) ?? "session_event"
                    let json = #"{"type":"\#(type)","id":"r1","seq":\#(rng.nextInt(in: 0...9999)),"error":{"code":"not_found","message":"missing","status":404},"payload":{"type":"\#(eventType)","payload":{"session_id":"s1","window_id":"w1","block_id":"b1","name":"proc","event":{"type":"block_created","payload":{"block_id":"b2"}}}}}"#
                    return rng.nextBool() ? Data(json.utf8) : ByteMutator.mutate(Data(json.utf8), steps: 2, rng: &rng)
                case 1:
                    return Data(FuzzGenerators.jsonObjectString(rng: &rng, maxDepth: 4).utf8)
                case 2:
                    return Data(FuzzGenerators.jsonString(rng: &rng, maxDepth: 3).utf8)
                default:
                    return FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...256)
                }
            },
            property: { data in
                let inbound = RexInbound(data: data)
                switch inbound {
                case .welcome(let welcome):
                    _ = welcome.offer.newestRevision
                case .response(_, _, .error(let err)):
                    _ = err.kind
                case .response, .event, .skipped:
                    break
                }
            }
        )
    }

    @Test func generatedHerdrAPITypesDecodeLenientlyAndRoundTrip() throws {
        try FuzzRunner.check(
            label: "herdr-api-types-decoding",
            baseSeed: 0x74A1_0004,
            iterations: 250,
            generate: { rng -> (Data, Data, Int) in
                let version = "\(rng.nextInt(in: 0...2)).\(rng.nextInt(in: 0...20)).\(rng.nextInt(in: 0...20))"
                let proto = rng.nextInt(in: 1...30)
                let liveHandoff = rng.nextBool()
                let daemon = rng.nextBool()
                let extraKey = FuzzGenerators.safeIdentifier(rng: &rng, lengthRange: 2...10)
                let pongJSON = #"{"version":"\#(version)","protocol":\#(proto),"capabilities":{"live_handoff":\#(liveHandoff),"detached_server_daemon":\#(daemon),"\#(extraKey)":true},"unknown_top":123}"#
                let mutated = ByteMutator.mutate(Data(pongJSON.utf8), steps: rng.nextInt(in: 1...3), rng: &rng)
                return (Data(pongJSON.utf8), mutated, proto)
            },
            property: { input in
                let decoded = try JSONDecoder().decode(PongResponse.self, from: input.0)
                let reencoded = try JSONEncoder().encode(decoded)
                let second = try JSONDecoder().decode(PongResponse.self, from: reencoded)
                guard decoded == second else {
                    throw FuzzInvariantViolation("PongResponse round-trip mismatch")
                }
                guard decoded.protocolVersion == input.2 else {
                    throw FuzzInvariantViolation("PongResponse protocolVersion mismatch")
                }
                _ = try? JSONDecoder().decode(PongResponse.self, from: input.1)
                _ = try? JSONDecoder().decode(ServerCapabilities.self, from: input.1)
                _ = try? JSONDecoder().decode(AgentInfo.self, from: input.1)
                _ = try? JSONDecoder().decode(AgentExplainResponse.self, from: input.1)
            }
        )
    }
}
