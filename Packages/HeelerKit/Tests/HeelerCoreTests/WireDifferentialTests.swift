import Foundation
import Testing
import HeelerCore
import HeelerExtensionCore
import HeelerCoreTestSupport

@Suite("Cross-language JS and Swift wire differential tests")
struct WireDifferentialTests {
    private struct PairingCase: Codable, Sendable {
        let addresses: [String]
        let port: Int
        let username: String
        let hostKeyFingerprint: String
        let bootstrapSeedBase64URL: String?
        let expiresAt: Int?
        let socketPath: String?
        let herdrPath: String?
        let machine: Bool
    }

    private struct NotificationCase: Codable, Sendable {
        let keyBase64URL: String
        let nonceBase64URL: String
        let paneId: String
        let agentKind: String
        let status: String
        let timestamp: Int
        let project: String?
        let title: String?
        let tab: String?
        let directory: String?
    }

    private struct ActivityFieldCase: Codable, Sendable {
        let text: String
        let fg: String?
        let bold: Bool?
        let dim: Bool?
    }

    private struct ActivityAgentCase: Codable, Sendable {
        let pane: String
        let kind: String
        let name: String?
        let workspace: String?
        let status: String
        let title: String?
        let rows: [[ActivityFieldCase]]?
    }

    private struct ActivityCase: Codable, Sendable {
        let keyBase64URL: String
        let nonceBase64URL: String
        let host: String
        let agents: [ActivityAgentCase]
        let swiftSealed: String
    }

    private struct FrameCase: Codable, Sendable {
        let channel: UInt32
        let kind: UInt8
        let payloadBase64: String
        let swiftEncodedBase64: String
    }

    private struct TamperedEnvelopeCase: Codable, Sendable {
        let keyBase64URL: String
        let envelope: String
        let swiftErrorCode: String
    }

    private struct TamperedPairingCase: Codable, Sendable {
        let code: String
        let swiftErrorCode: String
    }

    private struct DifferentialRequest: Codable, Sendable {
        let pairingCases: [PairingCase]
        let notificationCases: [NotificationCase]
        let activityCases: [ActivityCase]
        let frameCases: [FrameCase]
        let tamperedActivityCases: [TamperedEnvelopeCase]
        let tamperedPairingCases: [TamperedPairingCase]
    }

    private struct NotificationResult: Codable, Sendable {
        let keyId: String
        let envelope: String
    }

    private struct ActivityResult: Codable, Sendable {
        let keyId: String
        let jsEnvelope: String
        let openedSwiftPlaintext: String
    }

    private struct FrameResult: Codable, Sendable {
        let jsEncodedBase64: String
        let decodedSwiftChannel: UInt32
        let decodedSwiftKind: UInt8
        let decodedSwiftPayloadBase64: String
    }

    private struct DifferentialResponse: Codable, Sendable {
        let pairingEncoded: [String]
        let notificationResults: [NotificationResult]
        let activityResults: [ActivityResult]
        let frameResults: [FrameResult]
        let tamperedActivityErrorCodes: [String]
        let tamperedPairingErrorCodes: [String]
    }

    @Test func pureSwiftCrossCodecAndDomainSeparationDifferentialProperties() throws {
        try FuzzRunner.check(
            label: "pure-swift-wire-differential",
            baseSeed: 0xD1FF_0001,
            iterations: 150,
            generate: { rng -> (Data, Data, AgentActivityDetails, Data) in
                let key = rng.nextBytes(count: 32)
                let nonce = rng.nextBytes(count: 12)
                let host = FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...8)
                let agentCount = rng.nextInt(in: 0...5)
                var agents: [AgentActivityDetails.AgentDetail] = []
                for idx in 0..<agentCount {
                    let rows: [[AgentActivityDetails.Field]]? = rng.nextBool()
                        ? [[AgentActivityDetails.Field(text: FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...3), fg: rng.nextBool() ? "accent" : nil, bold: rng.nextBool() ? true : nil, dim: rng.nextBool() ? false : nil)]]
                        : nil
                    agents.append(
                        AgentActivityDetails.AgentDetail(
                            paneID: "w\(idx):p\(rng.nextInt(in: 0...99))",
                            kind: rng.pick(from: ["claude", "codex", "agy", "opencode", "grok"]) ?? "claude",
                            name: rng.nextBool() ? FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...4) : nil,
                            workspace: rng.nextBool() ? FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...4) : nil,
                            status: rng.pick(from: ["working", "blocked", "idle", "error"]) ?? "working",
                            title: rng.nextBool() ? FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...8) : nil,
                            rows: rows
                        )
                    )
                }
                let details = AgentActivityDetails(hostName: host, agents: agents)
                let notifyPlaintext = Data(
                    #"{"pane":"w1:p2","kind":"claude","status":"blocked","ts":1753305600,"project":\#(FuzzGenerators.escapedJSONString(host))}"#.utf8
                )
                return (key, nonce, details, notifyPlaintext)
            },
            property: { input in
                let activitySealed = try AgentActivityEnvelope.seal(input.2, using: input.0, nonce: input.1)
                let activityOpened = try AgentActivityEnvelope.open(activitySealed, using: input.0)
                guard activityOpened == input.2 else {
                    throw FuzzInvariantViolation("activity seal/open round-trip mismatch")
                }

                let notifySealed = try SealedEnvelopeCodec.seal(
                    input.3,
                    using: input.0,
                    authenticating: Data("HERDR-NOTIFY:1".utf8),
                    nonce: input.1
                )
                let notifyOpened = try NotificationEnvelope.decrypt(notifySealed, using: input.0)
                guard notifyOpened.paneID == "w1:p2", notifyOpened.project == input.2.hostName else {
                    throw FuzzInvariantViolation("notification seal/decrypt round-trip mismatch")
                }

                do {
                    _ = try AgentActivityEnvelope.open(notifySealed, using: input.0)
                    throw FuzzInvariantViolation("notification envelope opened under activity AAD")
                } catch let error as AgentActivityEnvelopeError {
                    guard error.wireCode == "decrypt_failed" else {
                        throw FuzzInvariantViolation("expected decrypt_failed, got \(error.wireCode)")
                    }
                }
            }
        )
    }

    @Test func jsAndSwiftAgreeBitForBitAcrossRandomizedSeededPayloads() throws {
        let repoRoot = HeelerCoreTestResources.repositoryRoot
        let pluginSrc = repoRoot.appendingPathComponent("plugin/src/envelope.js")
        guard FileManager.default.fileExists(atPath: pluginSrc.path) else {
            return
        }
        guard let nodePath = Self.findNodeExecutable() else {
            return
        }

        var rng = SeededPRNG(seed: 0xD1FF_2026)

        var pairingCases: [PairingCase] = []
        for idx in 0..<60 {
            let addrCount = rng.nextInt(in: 1...3)
            var addresses: [String] = []
            for j in 0..<addrCount {
                if j == 0 && idx % 3 == 0 {
                    addresses.append("fd7a:115c:a1e0::\(String(rng.nextInt(in: 1...65535), radix: 16))")
                } else {
                    addresses.append("10.\(rng.nextInt(in: 0...255)).\(rng.nextInt(in: 0...255)).\(rng.nextInt(in: 1...254))")
                }
            }
            let port = idx == 0 ? 1 : (idx == 1 ? 65535 : rng.nextInt(in: 1...65535))
            let username = idx % 4 == 0
                ? "用户_\(FuzzGenerators.safeIdentifier(rng: &rng, lengthRange: 1...6))"
                : FuzzGenerators.safeIdentifier(rng: &rng, lengthRange: 1...16)
            let digest = rng.nextBytes(count: 32)
            let fp = "SHA256:" + digest.base64EncodedString().replacingOccurrences(of: "=", with: "")
            let withBootstrap = rng.nextBool()
            let seedB64 = withBootstrap ? rng.nextBytes(count: 32).base64URLEncodedString() : nil
            let exp = withBootstrap ? 1_750_000_000 + rng.nextInt(in: 1...50_000_000) : nil

            let mode = idx % 3
            let socketPath: String?
            let herdrPath: String?
            let machine: Bool
            if mode == 1 {
                let rawSession = FuzzGenerators.safeIdentifier(rng: &rng, lengthRange: 1...8)
                    .replacingOccurrences(of: ":", with: "_")
                let sessionName = (rawSession == "." || rawSession == "..") ? "s\(idx)" : rawSession
                socketPath = idx % 6 == 1
                    ? "/tmp/herdr/herdr.sock"
                    : "/tmp/herdr/sessions/\(sessionName)/herdr.sock"
                herdrPath = "/usr/local/bin/herdr"
                machine = false
            } else if mode == 2 {
                socketPath = nil
                herdrPath = nil
                machine = true
            } else {
                socketPath = nil
                herdrPath = nil
                machine = false
            }
            pairingCases.append(
                PairingCase(
                    addresses: addresses,
                    port: port,
                    username: username,
                    hostKeyFingerprint: fp,
                    bootstrapSeedBase64URL: seedB64,
                    expiresAt: exp,
                    socketPath: socketPath,
                    herdrPath: herdrPath,
                    machine: machine
                )
            )
        }

        var notificationCases: [NotificationCase] = []
        for idx in 0..<60 {
            let key = rng.nextBytes(count: 32)
            let nonce = rng.nextBytes(count: 12)
            let project: String? = idx == 0
                ? String(repeating: "p", count: 256)
                : (rng.nextBool() ? Self.boundedDisplayText(rng: &rng, maxUnits: 120) : nil)
            let title: String? = rng.nextBool() ? Self.boundedDisplayText(rng: &rng, maxUnits: 160) : nil
            let tab: String? = rng.nextBool() ? Self.boundedDisplayText(rng: &rng, maxUnits: 64) : nil
            let directory: String? = rng.nextBool() ? "~/\(Self.boundedDisplayText(rng: &rng, maxUnits: 80))" : nil
            notificationCases.append(
                NotificationCase(
                    keyBase64URL: key.base64URLEncodedString(),
                    nonceBase64URL: nonce.base64URLEncodedString(),
                    paneId: "w\(rng.nextInt(in: 0...99)):p\(rng.nextInt(in: 0...99))",
                    agentKind: rng.pick(from: ["claude", "codex", "agy", "opencode", "grok"]) ?? "claude",
                    status: rng.pick(from: ["working", "blocked", "idle", "error", "custom"]) ?? "blocked",
                    timestamp: 1_700_000_000 + rng.nextInt(in: 1...100_000_000),
                    project: project,
                    title: title,
                    tab: tab,
                    directory: directory
                )
            )
        }

        var activityCases: [ActivityCase] = []
        var activityDetailsList: [AgentActivityDetails] = []
        var tamperedActivityCases: [TamperedEnvelopeCase] = []
        for idx in 0..<60 {
            let key = rng.nextBytes(count: 32)
            let nonce = rng.nextBytes(count: 12)
            let host = Self.boundedDisplayText(rng: &rng, maxUnits: 40)
            let agentCount = rng.nextInt(in: 0...5)
            var agentCases: [ActivityAgentCase] = []
            var swiftAgents: [AgentActivityDetails.AgentDetail] = []
            for j in 0..<agentCount {
                let pane = "w\(j):p\(rng.nextInt(in: 0...99))"
                let kind = rng.pick(from: ["claude", "codex", "agy", "opencode", "grok"]) ?? "claude"
                let name = rng.nextBool() ? Self.boundedDisplayText(rng: &rng, maxUnits: 32) : nil
                let workspace = rng.nextBool() ? Self.boundedDisplayText(rng: &rng, maxUnits: 32) : nil
                let status = rng.pick(from: ["working", "blocked", "idle", "error"]) ?? "working"
                let title = rng.nextBool() ? Self.boundedDisplayText(rng: &rng, maxUnits: 64) : nil
                let hasRows = rng.nextBool()
                let rowsCase: [[ActivityFieldCase]]?
                let swiftRows: [[AgentActivityDetails.Field]]?
                if hasRows {
                    let spanText = Self.boundedDisplayText(rng: &rng, maxUnits: 24)
                    let fg = rng.nextBool() ? "accent" : nil
                    let bold = rng.nextBool() ? true : nil
                    let dim = rng.nextBool() ? false : nil
                    rowsCase = [[ActivityFieldCase(text: spanText, fg: fg, bold: bold, dim: dim)]]
                    swiftRows = [[AgentActivityDetails.Field(text: spanText, fg: fg, bold: bold, dim: dim)]]
                } else {
                    rowsCase = nil
                    swiftRows = nil
                }
                agentCases.append(
                    ActivityAgentCase(
                        pane: pane,
                        kind: kind,
                        name: name,
                        workspace: workspace,
                        status: status,
                        title: title,
                        rows: rowsCase
                    )
                )
                swiftAgents.append(
                    AgentActivityDetails.AgentDetail(
                        paneID: pane,
                        kind: kind,
                        name: name,
                        workspace: workspace,
                        status: status,
                        title: title,
                        rows: swiftRows
                    )
                )
            }
            let details = AgentActivityDetails(hostName: host, agents: swiftAgents)
            let swiftSealedData = try AgentActivityEnvelope.seal(details, using: key, nonce: nonce)
            let swiftSealedString = String(decoding: swiftSealedData, as: UTF8.self)
            activityDetailsList.append(details)
            activityCases.append(
                ActivityCase(
                    keyBase64URL: key.base64URLEncodedString(),
                    nonceBase64URL: nonce.base64URLEncodedString(),
                    host: host,
                    agents: agentCases,
                    swiftSealed: swiftSealedString
                )
            )
            if idx < 20 {
                let tamperedEnvelope: String
                switch idx % 4 {
                case 0:
                    tamperedEnvelope = try Self.tamperEnvelopeJSONField(swiftSealedString, field: "ct", rng: &rng)
                case 1:
                    tamperedEnvelope = try Self.tamperEnvelopeJSONField(swiftSealedString, field: "n", rng: &rng)
                case 2:
                    tamperedEnvelope = swiftSealedString.replacingOccurrences(of: "\"v\":1", with: "\"v\":99")
                default:
                    tamperedEnvelope = "{not-json"
                }
                let swiftCode: String
                do {
                    _ = try AgentActivityEnvelope.open(Data(tamperedEnvelope.utf8), using: key)
                    Issue.record("expected tampered activity envelope \(idx) to fail in Swift")
                    swiftCode = "unexpected_ok"
                } catch {
                    swiftCode = error.wireCode
                }
                tamperedActivityCases.append(
                    TamperedEnvelopeCase(
                        keyBase64URL: key.base64URLEncodedString(),
                        envelope: tamperedEnvelope,
                        swiftErrorCode: swiftCode
                    )
                )
            }
        }

        var frameCases: [FrameCase] = []
        var swiftFrames: [HerdrCoreFrame] = []
        for idx in 0..<60 {
            let channel: UInt32 = idx == 0 ? 0xFFFF_FFFF : rng.nextUInt32()
            let frame: HerdrCoreFrame
            switch idx % 6 {
            case 0:
                frame = HerdrCoreFrame(channel: channel, kind: .data, payload: rng.nextBytes(countRange: 0...128))
            case 1:
                frame = HerdrCoreFrame.credit(channel: channel, bytes: rng.nextUInt32())
            case 2:
                frame = HerdrCoreFrame(channel: channel, kind: .close)
            case 3:
                frame = try HerdrCoreFrame.resize(channel: channel, columns: rng.nextInt(in: 1...400), rows: rng.nextInt(in: 1...200))
            case 4:
                frame = HerdrCoreFrame.focus(channel: channel, gained: rng.nextBool())
            default:
                frame = HerdrCoreFrame(channel: channel, kind: .facts, payload: Data(FuzzGenerators.jsonObjectString(rng: &rng, maxDepth: 2).utf8))
            }
            let encoded = try frame.encoded()
            swiftFrames.append(frame)
            frameCases.append(
                FrameCase(
                    channel: frame.channel,
                    kind: frame.kind.rawValue,
                    payloadBase64: frame.payload.base64EncodedString(),
                    swiftEncodedBase64: encoded.base64EncodedString()
                )
            )
        }

        let tamperedPairingRaw = [
            "NOT-A-CODE",
            "HERDR-PAIR:99:e30",
            "HERDR-PAIR:1:!!!not-base64!!!",
            "HERDR-PAIR:1:" + Data("{bad".utf8).base64URLEncodedString(),
            "HERDR-PAIR:1:" + Data(#"{"addrs":[],"port":22,"user":"a","fp":"SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}"#.utf8).base64URLEncodedString(),
            "HERDR-PAIR:1:" + Data(#"{"addrs":["10.0.0.1"],"port":0,"user":"a","fp":"SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}"#.utf8).base64URLEncodedString(),
        ]
        var tamperedPairingCases: [TamperedPairingCase] = []
        for code in tamperedPairingRaw {
            let swiftCode: String
            do {
                _ = try PairingCode.decode(code)
                Issue.record("expected invalid pairing code to fail in Swift")
                swiftCode = "unexpected_ok"
            } catch {
                swiftCode = error.wireCode
            }
            tamperedPairingCases.append(TamperedPairingCase(code: code, swiftErrorCode: swiftCode))
        }

        let request = DifferentialRequest(
            pairingCases: pairingCases,
            notificationCases: notificationCases,
            activityCases: activityCases,
            frameCases: frameCases,
            tamperedActivityCases: tamperedActivityCases,
            tamperedPairingCases: tamperedPairingCases
        )
        let response = try Self.runNodeDifferentialBridge(
            nodePath: nodePath,
            repoRoot: repoRoot,
            request: request
        )

        #expect(response.pairingEncoded.count == pairingCases.count)
        for (idx, (input, encoded)) in zip(pairingCases, response.pairingEncoded).enumerated() {
            let decoded = try PairingCode.decode(encoded)
            #expect(decoded.addresses == input.addresses, "pairing[\(idx)] addresses")
            #expect(decoded.port == input.port, "pairing[\(idx)] port")
            #expect(decoded.username == input.username, "pairing[\(idx)] username")
            #expect(decoded.hostKeyFingerprint.displayString == input.hostKeyFingerprint, "pairing[\(idx)] fingerprint")
            if let seedB64 = input.bootstrapSeedBase64URL, let exp = input.expiresAt {
                let expectedSeed = try #require(Data(base64URLEncoded: seedB64))
                #expect(decoded.bootstrap?.seed == expectedSeed, "pairing[\(idx)] bootstrap seed")
                #expect(decoded.bootstrap?.expiresAt == Date(timeIntervalSince1970: TimeInterval(exp)), "pairing[\(idx)] bootstrap exp")
            } else {
                #expect(decoded.bootstrap == nil, "pairing[\(idx)] bootstrap nil")
            }
            if let sock = input.socketPath, let herdr = input.herdrPath {
                #expect(decoded.endpoint?.socketPath == sock, "pairing[\(idx)] socketPath")
                #expect(decoded.endpoint?.executablePath == herdr, "pairing[\(idx)] herdrPath")
                #expect(decoded.source == .herdrPlugin)
            } else if input.machine {
                #expect(decoded.endpoint == nil)
                #expect(decoded.source == .machine)
            } else {
                #expect(decoded.endpoint == nil)
                #expect(decoded.source == .herdrPlugin)
            }
        }

        #expect(response.notificationResults.count == notificationCases.count)
        for (idx, (input, jsOut)) in zip(notificationCases, response.notificationResults).enumerated() {
            let key = try #require(Data(base64URLEncoded: input.keyBase64URL))
            #expect(NotificationEnvelope.keyID(for: key) == jsOut.keyId, "notify[\(idx)] keyID")
            let decoded = try NotificationEnvelope.decrypt(Data(jsOut.envelope.utf8), using: key)
            #expect(decoded.paneID == input.paneId, "notify[\(idx)] paneID")
            #expect(decoded.agentKind == input.agentKind, "notify[\(idx)] agentKind")
            #expect(decoded.status == AgentStatus(rawValue: input.status), "notify[\(idx)] status")
            #expect(decoded.timestamp == Date(timeIntervalSince1970: TimeInterval(input.timestamp)), "notify[\(idx)] timestamp")
            #expect(decoded.project == input.project, "notify[\(idx)] project")
            #expect(decoded.title == input.title, "notify[\(idx)] title")
            #expect(decoded.tab == input.tab, "notify[\(idx)] tab")
            #expect(decoded.directory == input.directory, "notify[\(idx)] directory")
        }

        #expect(response.activityResults.count == activityCases.count)
        for (idx, ((input, expected), jsOut)) in zip(zip(activityCases, activityDetailsList), response.activityResults).enumerated() {
            let key = try #require(Data(base64URLEncoded: input.keyBase64URL))
            #expect(AgentActivityEnvelope.keyID(for: key) == jsOut.keyId, "activity[\(idx)] keyID")
            #expect(input.swiftSealed == jsOut.jsEnvelope, "activity[\(idx)] bit-for-bit envelope match")
            let openedFromJS = try AgentActivityEnvelope.open(Data(jsOut.jsEnvelope.utf8), using: key)
            #expect(openedFromJS == expected, "activity[\(idx)] Swift open of JS envelope")
            #expect(!jsOut.openedSwiftPlaintext.isEmpty)
        }

        #expect(response.frameResults.count == frameCases.count)
        var swiftDecoder = HerdrCoreFrameDecoder()
        for (idx, ((input, frame), jsOut)) in zip(zip(frameCases, swiftFrames), response.frameResults).enumerated() {
            #expect(input.swiftEncodedBase64 == jsOut.jsEncodedBase64, "frame[\(idx)] bit-for-bit wire match")
            #expect(jsOut.decodedSwiftChannel == frame.channel, "frame[\(idx)] JS decoded channel")
            #expect(jsOut.decodedSwiftKind == frame.kind.rawValue, "frame[\(idx)] JS decoded kind")
            #expect(jsOut.decodedSwiftPayloadBase64 == input.payloadBase64, "frame[\(idx)] JS decoded payload")
            let jsBytes = try #require(Data(base64Encoded: jsOut.jsEncodedBase64))
            swiftDecoder.append(jsBytes)
            #expect(try swiftDecoder.next() == frame, "frame[\(idx)] Swift decoded JS bytes")
        }
        #expect(swiftDecoder.bufferedByteCount == 0)

        for (idx, (tampered, jsCode)) in zip(tamperedActivityCases, response.tamperedActivityErrorCodes).enumerated() {
            #expect(tampered.swiftErrorCode == jsCode, "tamperedActivity[\(idx)] error code mismatch")
        }
        for (idx, (tampered, jsCode)) in zip(tamperedPairingCases, response.tamperedPairingErrorCodes).enumerated() {
            #expect(tampered.swiftErrorCode == jsCode, "tamperedPairing[\(idx)] error code mismatch")
        }
    }

    private static func boundedDisplayText(rng: inout SeededPRNG, maxUnits: Int) -> String {
        let raw = FuzzGenerators.displayText(rng: &rng, tokenCountRange: 1...12)
        var out = ""
        var utf16Count = 0
        for scalar in raw.unicodeScalars {
            let step = scalar.utf16.count
            if utf16Count + step > maxUnits { break }
            out.unicodeScalars.append(scalar)
            utf16Count += step
        }
        return out.isEmpty ? "x" : out
    }

    private static func tamperEnvelopeJSONField(
        _ envelope: String,
        field: String,
        rng: inout SeededPRNG
    ) throws -> String {
        let obj = try #require(try JSONSerialization.jsonObject(with: Data(envelope.utf8)) as? [String: Any])
        var mutable = obj
        let encoded = try #require(obj[field] as? String)
        let raw = try #require(Data(base64URLEncoded: encoded))
        let flipped = ByteMutator.flipBit(raw, rng: &rng)
        mutable[field] = flipped.base64URLEncodedString()
        let data = try JSONSerialization.data(withJSONObject: mutable)
        return String(decoding: data, as: UTF8.self)
    }

    private static func findNodeExecutable() -> String? {
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        var candidates = envPath.split(separator: ":").map { "\($0)/node" }
        candidates.append(contentsOf: ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"])
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func runNodeDifferentialBridge(
        nodePath: String,
        repoRoot: URL,
        request: DifferentialRequest
    ) throws -> DifferentialResponse {
        let script = """
        import { readFileSync } from "node:fs";
        import { pathToFileURL } from "node:url";
        const root = process.argv[1];
        const envMod = await import(pathToFileURL(root + "/plugin/src/envelope.js").href);
        const notifyMod = await import(pathToFileURL(root + "/plugin/src/notification-envelope.js").href);
        const actMod = await import(pathToFileURL(root + "/plugin/src/activity-envelope.js").href);
        const frameMod = await import(pathToFileURL(root + "/plugin/helper/core/frames.js").href);
        const input = JSON.parse(readFileSync(0, "utf8"));
        const pairingEncoded = input.pairingCases.map((c) => envMod.encodePairingCode({
          addresses: c.addresses,
          port: c.port,
          username: c.username,
          hostKeyFingerprint: c.hostKeyFingerprint,
          ...(c.bootstrapSeedBase64URL ? { bootstrapSeed: Buffer.from(c.bootstrapSeedBase64URL, "base64url"), expiresAt: c.expiresAt } : {}),
          ...(c.socketPath ? { socketPath: c.socketPath, herdrPath: c.herdrPath } : {}),
          ...(c.machine ? { machine: true } : {}),
        }));
        const notificationResults = input.notificationCases.map((c) => {
          const key = Buffer.from(c.keyBase64URL, "base64url");
          const nonce = Buffer.from(c.nonceBase64URL, "base64url");
          return {
            keyId: notifyMod.notificationKeyId(key),
            envelope: notifyMod.encryptNotificationEnvelope({
              paneId: c.paneId,
              agentKind: c.agentKind,
              status: c.status,
              timestamp: c.timestamp,
              project: c.project,
              title: c.title,
              tab: c.tab,
              directory: c.directory,
            }, key, { nonce }),
          };
        });
        const activityResults = input.activityCases.map((c) => {
          const key = Buffer.from(c.keyBase64URL, "base64url");
          const nonce = Buffer.from(c.nonceBase64URL, "base64url");
          const plaintext = { v: 1, host: c.host, agents: c.agents };
          const jsEnvelope = actMod.encryptActivityEnvelope(plaintext, key, { nonce });
          const openedSwift = actMod.decryptActivityEnvelope(c.swiftSealed, key);
          return {
            keyId: actMod.activityKeyId(key),
            jsEnvelope,
            openedSwiftPlaintext: JSON.stringify(openedSwift),
          };
        });
        const frameResults = input.frameCases.map((c) => {
          const payload = Buffer.from(c.payloadBase64, "base64");
          const jsEncoded = frameMod.encodeFrame({ channel: c.channel, kind: c.kind, payload });
          const decoder = new frameMod.FrameDecoder();
          decoder.append(Buffer.from(c.swiftEncodedBase64, "base64"));
          const decoded = decoder.next();
          return {
            jsEncodedBase64: jsEncoded.toString("base64"),
            decodedSwiftChannel: decoded.channel,
            decodedSwiftKind: decoded.kind,
            decodedSwiftPayloadBase64: decoded.payload.toString("base64"),
          };
        });
        const tamperedActivityErrorCodes = input.tamperedActivityCases.map((c) => {
          const key = Buffer.from(c.keyBase64URL, "base64url");
          try {
            actMod.decryptActivityEnvelope(c.envelope, key);
            return "unexpected_ok";
          } catch (err) {
            return err.code || "unknown_error";
          }
        });
        const tamperedPairingErrorCodes = input.tamperedPairingCases.map((c) => {
          try {
            envMod.decodePairingCode(c.code);
            return "unexpected_ok";
          } catch (err) {
            return err.code || "unknown_error";
          }
        });
        process.stdout.write(JSON.stringify({
          pairingEncoded,
          notificationResults,
          activityResults,
          frameResults,
          tamperedActivityErrorCodes,
          tamperedPairingErrorCodes,
        }));
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: nodePath)
        process.arguments = ["--input-type=module", "-e", script, repoRoot.path]
        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        let payload = try JSONEncoder().encode(request)
        try stdinPipe.fileHandleForWriting.write(contentsOf: payload)
        try stdinPipe.fileHandleForWriting.close()
        let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errText = String(decoding: stderrData, as: UTF8.self)
            throw FuzzInvariantViolation("node differential bridge failed (status \(process.terminationStatus)): \(errText)")
        }
        return try JSONDecoder().decode(DifferentialResponse.self, from: stdoutData)
    }
}
