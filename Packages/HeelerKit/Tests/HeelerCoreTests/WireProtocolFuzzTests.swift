import Foundation
import Testing
import HeelerCore
import HeelerExtensionCore
import HeelerCoreTestSupport

@Suite("Wire and protocol parser fuzz tests")
struct WireProtocolFuzzTests {
    @Test func pairingCodeDecoderResistsArbitraryAndMutatedCodes() throws {
        try FuzzRunner.check(
            label: "pairing-code-decoder",
            baseSeed: 0x51A0_0001,
            iterations: 300,
            generate: { rng -> String in
                switch rng.nextInt(in: 0...2) {
                case 0:
                    let version = rng.pick(from: ["1", "2", "3", "0", "99", "v1", ""]) ?? "1"
                    let body = FuzzGenerators.base64URLString(rng: &rng, byteCount: rng.nextInt(in: 0...96))
                    return "HERDR-PAIR:\(version):\(body)"
                case 1:
                    let json = FuzzGenerators.jsonObjectString(rng: &rng, maxDepth: 2)
                    let encoded = Data(json.utf8).base64URLEncodedString()
                    let version = rng.pick(from: ["1", "2", "3"]) ?? "1"
                    let full = "HERDR-PAIR:\(version):\(encoded)"
                    return rng.nextBool() ? full : ByteMutator.mutateUTF8(full, steps: 2, rng: &rng)
                default:
                    return FuzzGenerators.utf8String(rng: &rng, tokenCountRange: 0...64)
                }
            },
            shrink: { text, fails in
                FuzzShrinker.shrinkString(text, fails: fails)
            },
            describe: { FuzzRunner.preview($0) },
            property: { code in
                do {
                    let parsed = try PairingCode.decode(code)
                    guard !parsed.addresses.isEmpty else {
                        throw FuzzInvariantViolation("decoded empty addresses")
                    }
                    guard (1...65535).contains(parsed.port) else {
                        throw FuzzInvariantViolation("decoded out-of-range port \(parsed.port)")
                    }
                    guard !parsed.username.isEmpty else {
                        throw FuzzInvariantViolation("decoded empty username")
                    }
                    if let bootstrap = parsed.bootstrap {
                        guard bootstrap.seed.count == 32 else {
                            throw FuzzInvariantViolation("bootstrap seed length != 32")
                        }
                    }
                } catch is PairingCodeError {
                }
            }
        )
    }

    @Test func notificationAndActivityEnvelopesRoundTripAndRejectTampering() throws {
        try FuzzRunner.check(
            label: "sealed-envelopes-roundtrip-and-tamper",
            baseSeed: 0x51A0_0002,
            iterations: 200,
            generate: { rng -> (Data, Data, AgentActivityDetails, Data, Data) in
                let key = rng.nextBytes(count: 32)
                let nonce = rng.nextBytes(count: 12)
                let hostName = FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...8)
                let agentCount = rng.nextInt(in: 0...6)
                var agents: [AgentActivityDetails.AgentDetail] = []
                for idx in 0..<agentCount {
                    agents.append(
                        AgentActivityDetails.AgentDetail(
                            paneID: "w\(idx):p\(rng.nextInt(in: 0...99))",
                            kind: rng.pick(from: ["claude", "codex", "agy", "opencode", "grok"]) ?? "claude",
                            name: rng.nextBool() ? FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...4) : nil,
                            workspace: rng.nextBool() ? FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...4) : nil,
                            status: rng.pick(from: ["working", "blocked", "idle", "error", "custom_state"]) ?? "working",
                            title: rng.nextBool() ? FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...8) : nil
                        )
                    )
                }
                let details = AgentActivityDetails(hostName: hostName, agents: agents)
                let wrongKey = ByteMutator.flipBit(key, rng: &rng)
                let garbage = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...256)
                return (key, nonce, details, wrongKey, garbage)
            },
            property: { input in
                let sealed = try AgentActivityEnvelope.seal(input.2, using: input.0, nonce: input.1)
                guard SealedEnvelopeCodec.peekKeyID(in: sealed) == AgentActivityEnvelope.keyID(for: input.0) else {
                    throw FuzzInvariantViolation("peekKeyID mismatch")
                }
                let opened = try AgentActivityEnvelope.open(sealed, using: input.0)
                guard opened.hostName == input.2.hostName else {
                    throw FuzzInvariantViolation("hostName mismatch after seal/open")
                }
                guard opened.agents == Array(input.2.agents.prefix(5)) else {
                    throw FuzzInvariantViolation("agents mismatch after seal/open")
                }
                do {
                    _ = try AgentActivityEnvelope.open(sealed, using: input.3)
                    throw FuzzInvariantViolation("wrong key unexpectedly opened activity envelope")
                } catch let error as AgentActivityEnvelopeError {
                    guard error == .decryptFailed else {
                        throw FuzzInvariantViolation("wrong key yielded \(error) instead of decryptFailed")
                    }
                }
                do {
                    _ = try NotificationEnvelope.decrypt(sealed, using: input.0)
                    throw FuzzInvariantViolation("activity envelope unexpectedly opened as notification envelope")
                } catch let error as NotificationEnvelopeError {
                    guard error == .decryptFailed else {
                        throw FuzzInvariantViolation("cross-AAD yielded \(error) instead of decryptFailed")
                    }
                }
                _ = NotificationEnvelope.peekKeyID(in: input.4)
                _ = try? NotificationEnvelope.decrypt(input.4, using: input.0)
                _ = try? AgentActivityEnvelope.open(input.4, using: input.0)
            }
        )
    }

    @Test func herdrCoreFramesRoundTripAcrossArbitraryChunkSplitsAndResistCorruption() throws {
        try FuzzRunner.check(
            label: "herdr-core-frames",
            baseSeed: 0x51A0_0003,
            iterations: 250,
            generate: { rng -> ([HerdrCoreFrame], [Data], Data) in
                let frameCount = rng.nextInt(in: 1...12)
                var frames: [HerdrCoreFrame] = []
                for _ in 0..<frameCount {
                    let channel = rng.nextUInt32()
                    switch rng.nextInt(in: 0...5) {
                    case 0:
                        frames.append(HerdrCoreFrame(channel: channel, kind: .data, payload: rng.nextBytes(countRange: 0...128)))
                    case 1:
                        frames.append(HerdrCoreFrame.credit(channel: channel, bytes: rng.nextUInt32()))
                    case 2:
                        frames.append(HerdrCoreFrame(channel: channel, kind: .close))
                    case 3:
                        let cols = rng.nextInt(in: 1...400)
                        let rows = rng.nextInt(in: 1...200)
                        if let resized = try? HerdrCoreFrame.resize(channel: channel, columns: cols, rows: rows) {
                            frames.append(resized)
                        }
                    case 4:
                        frames.append(HerdrCoreFrame.focus(channel: channel, gained: rng.nextBool()))
                    default:
                        frames.append(HerdrCoreFrame(channel: channel, kind: .facts, payload: Data(FuzzGenerators.jsonObjectString(rng: &rng, maxDepth: 2).utf8)))
                    }
                }
                let wire = frames.reduce(into: Data()) { acc, frame in
                    if let encoded = try? frame.encoded() {
                        acc.append(encoded)
                    }
                }
                let chunks = rng.chunkSplits(of: wire, maxChunks: 20)
                let hostile = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...128)
                return (frames, chunks, hostile)
            },
            property: { input in
                var decoder = HerdrCoreFrameDecoder()
                var decoded: [HerdrCoreFrame] = []
                for chunk in input.1 {
                    decoder.append(chunk)
                    while let frame = try decoder.next() {
                        decoded.append(frame)
                    }
                }
                guard decoded == input.0 else {
                    throw FuzzInvariantViolation("decoded frames mismatch original")
                }
                guard decoder.bufferedByteCount == 0 else {
                    throw FuzzInvariantViolation("decoder retained \(decoder.bufferedByteCount) leftover bytes")
                }
                var hostileDecoder = HerdrCoreFrameDecoder()
                hostileDecoder.append(input.2)
                do {
                    while try hostileDecoder.next() != nil {}
                } catch is HerdrCoreFrameError {
                    guard hostileDecoder.bufferedByteCount == 0 else {
                        throw FuzzInvariantViolation("failed decoder retained buffer bytes")
                    }
                }
            }
        )
    }

    @Test func webSocketFrameAndMessageReaderRoundTripAndRejectMalformedBytes() throws {
        try FuzzRunner.check(
            label: "websocket-frame-and-message-reader",
            baseSeed: 0x51A0_0004,
            iterations: 250,
            generate: { rng -> (WebSocketRole, WebSocketMessage, [Data], Data) in
                let isServerDecoding = rng.nextBool()
                let role: WebSocketRole = isServerDecoding ? .server : .client
                let maskKey: UInt32? = isServerDecoding ? rng.nextUInt32() : nil
                let isText = rng.nextBool()
                let text = FuzzGenerators.utf8String(rng: &rng, tokenCountRange: 0...40)
                let payload = isText ? Data(text.utf8) : rng.nextBytes(countRange: 0...300)
                let fragmentCount = rng.nextInt(in: 1...4)
                let pieces = rng.chunkSplits(of: payload, maxChunks: fragmentCount)
                var wire = Data()
                for (index, piece) in pieces.enumerated() {
                    let opcode: WebSocketOpcode = index == 0 ? (isText ? .text : .binary) : .continuation
                    let isFinal = index == pieces.count - 1
                    wire.append(WebSocketFrame(opcode: opcode, payload: piece, isFinal: isFinal).encoded(maskKey: maskKey))
                    if !isFinal && rng.nextBool() {
                        let pingPayload = rng.nextBytes(countRange: 0...16)
                        wire.append(WebSocketFrame(opcode: .ping, payload: pingPayload, isFinal: true).encoded(maskKey: maskKey))
                    }
                }
                let chunks = rng.chunkSplits(of: wire, maxChunks: 16)
                let hostile = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...128)
                let expected: WebSocketMessage = isText ? .text(text) : .binary(payload)
                return (role, expected, chunks, hostile)
            },
            property: { input in
                var reader = WebSocketMessageReader(role: input.0, maximumMessageBytes: 64 * 1024)
                var messages: [WebSocketMessage] = []
                for chunk in input.2 {
                    reader.append(chunk)
                    while let inbound = try reader.next() {
                        if case .message(let msg) = inbound {
                            messages.append(msg)
                        }
                    }
                }
                guard messages == [input.1] else {
                    throw FuzzInvariantViolation("WebSocket message round-trip mismatch")
                }
                var hostileReader = WebSocketMessageReader(role: input.0, maximumMessageBytes: 4096)
                hostileReader.append(input.3)
                do {
                    while try hostileReader.next() != nil {}
                } catch is WebSocketViolation {
                }
                _ = try? WebSocketClose(payload: input.3)
            }
        )
    }

    @Test func tmuxControlReaderIsChunkInvariantAndUnescapesOctalRoundTrip() throws {
        try FuzzRunner.check(
            label: "tmux-control-reader",
            baseSeed: 0x51A0_0005,
            iterations: 250,
            generate: { rng -> (Data, [Data], Data, Data) in
                let stream = FuzzGenerators.tmuxControlStream(rng: &rng, lineCountRange: 1...20)
                let chunks = rng.chunkSplits(of: stream, maxChunks: 20)
                let rawBytes = rng.nextBytes(countRange: 0...128)
                let hostile = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...256)
                return (stream, chunks, rawBytes, hostile)
            },
            property: { input in
                var wholeReader = TmuxControlReader()
                let wholeEvents = try wholeReader.read(input.0)
                var chunkReader = TmuxControlReader()
                var chunkEvents: [TmuxControlReader.Event] = []
                for chunk in input.1 {
                    chunkEvents.append(contentsOf: try chunkReader.read(chunk))
                }
                guard chunkEvents == wholeEvents else {
                    throw FuzzInvariantViolation("TmuxControlReader output depended on chunk boundaries")
                }
                let encoded = FuzzGenerators.tmuxOctalEncoded(input.2)
                let unescaped = TmuxControlReader.unescaped(encoded)
                guard unescaped == input.2 else {
                    throw FuzzInvariantViolation("tmux octal round-trip mismatch")
                }
                var hostileReader = TmuxControlReader(lineLimit: 128, blockLimit: 512)
                _ = try? hostileReader.read(input.3)
            }
        )
    }

    @Test func rexStreamScannerAndHandshakeHoldInvariants() throws {
        try FuzzRunner.check(
            label: "rex-stream-scanner-and-handshake",
            baseSeed: 0x51A0_0006,
            iterations: 250,
            generate: { rng -> (UInt64, Data, [Data], Data) in
                let nonce = rng.next()
                let otherNonce = nonce ^ 1
                var stream = Data()
                stream.append(rng.nextBytes(countRange: 0...40))
                let resizeJSON = #"{"type":"resize","cols":80,"rows":24,"cell_width":8,"cell_height":16}"#
                stream.append(Data("\u{1B}_rex1;\(nonce);\(resizeJSON)\u{1B}\\".utf8))
                let lookalike = Data("\u{1B}_rex1;\(otherNonce);\(resizeJSON)\u{1B}\\".utf8)
                let programA = rng.nextBytes(countRange: 0...32)
                stream.append(programA)
                stream.append(lookalike)
                let exitJSON = #"{"type":"child_exited","exit_code":0}"#
                stream.append(Data("\u{1B}_rex1;\(nonce);\(exitJSON)\u{1B}\\".utf8))
                let chunks = rng.chunkSplits(of: stream, maxChunks: 20)
                let hostile = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...128)
                return (nonce, stream, chunks, hostile)
            },
            property: { input in
                var wholeScanner = RexStreamScanner(nonce: input.0)
                let wholeItems = wholeScanner.scan(input.1)
                var chunkScanner = RexStreamScanner(nonce: input.0)
                var chunkItems: [RexStreamScanner.Item] = []
                for chunk in input.2 {
                    chunkItems.append(contentsOf: chunkScanner.scan(chunk))
                }
                func flattenProgram(_ items: [RexStreamScanner.Item]) -> (Data, [RexStreamMessage]) {
                    var bytes = Data()
                    var messages: [RexStreamMessage] = []
                    for item in items {
                        switch item {
                        case .program(let data): bytes.append(data)
                        case .message(let msg): messages.append(msg)
                        }
                    }
                    return (bytes, messages)
                }
                let wholeFlat = flattenProgram(wholeItems)
                let chunkFlat = flattenProgram(chunkItems)
                guard wholeFlat.0 == chunkFlat.0, wholeFlat.1 == chunkFlat.1 else {
                    throw FuzzInvariantViolation("RexStreamScanner depended on chunk boundaries")
                }
                guard wholeScanner.programByteCount == UInt64(wholeFlat.0.count) else {
                    throw FuzzInvariantViolation("programByteCount mismatch")
                }
                var hostileScanner = RexStreamScanner(nonce: input.0)
                _ = hostileScanner.scan(input.3)
                _ = RexDataHandshake.answer(input.3)
                _ = RexDataTicket(text: String(decoding: input.3, as: UTF8.self))
            }
        )
    }

    @Test func herdrWireDecodersResistHostileJSONLines() throws {
        try FuzzRunner.check(
            label: "herdr-wire-decoders",
            baseSeed: 0x51A0_0007,
            iterations: 300,
            generate: { rng -> Data in
                switch rng.nextInt(in: 0...2) {
                case 0:
                    return Data(FuzzGenerators.jsonObjectString(rng: &rng, maxDepth: 3).utf8)
                case 1:
                    let base = Data(FuzzGenerators.jsonObjectString(rng: &rng, maxDepth: 2).utf8)
                    return ByteMutator.mutate(base, steps: rng.nextInt(in: 1...3), rng: &rng)
                default:
                    return FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...256)
                }
            },
            property: { line in
                _ = HerdrWire.decodeEvent(fromLine: line)
                _ = try? HerdrWire.decodeResult(PongResponse.self, fromResponseLine: line, requestID: "req-1")
                _ = try? HerdrWire.decodeResult(AgentInfo.self, fromResponseLine: line, requestID: "req-1")
                _ = try? JSONDecoder().decode(JSONValue.self, from: line)
            }
        )
    }
}
