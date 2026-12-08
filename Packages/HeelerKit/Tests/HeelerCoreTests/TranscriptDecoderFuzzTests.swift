import Foundation
import Testing
@testable import HeelerCore
import HeelerExtensionCore
import HeelerCoreTestSupport

@Suite("Transcript and record decoder fuzz tests")
struct TranscriptDecoderFuzzTests {
    @Test func jsonlLineFramerChunkingMatchesWholeBufferFraming() throws {
        try FuzzRunner.check(
            label: "jsonl-line-framer-chunk-equivalence",
            baseSeed: 0x72A1_0001,
            iterations: 250,
            generate: { rng -> (Data, UInt64, Bool, Int, Int, [Data]) in
                let data = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...400)
                let startOffset = UInt64(rng.nextInt(in: 0...1024))
                let dropLeading = rng.nextBool()
                let lineCap = rng.nextInt(in: 8...128)
                let prefixCap = rng.nextInt(in: 0...lineCap)
                let chunks = rng.chunkSplits(of: data, maxChunks: 16)
                return (data, startOffset, dropLeading, lineCap, prefixCap, chunks)
            },
            property: { input in
                let whole = JSONLLineFramer.lines(
                    in: input.0,
                    startOffset: input.1,
                    dropsLeadingFragment: input.2,
                    lineCap: input.3,
                    prefixCap: input.4
                )
                var streamed: [ChatLine] = []
                var framer = JSONLLineFramer(
                    startOffset: input.1,
                    dropsLeadingFragment: input.2,
                    lineCap: input.3,
                    prefixCap: input.4
                )
                for chunk in input.5 {
                    streamed.append(contentsOf: framer.append(chunk))
                }
                guard streamed == whole else {
                    throw FuzzInvariantViolation("chunked framing diverged from whole-buffer framing")
                }
                var previousEnd: UInt64 = input.1
                for line in streamed {
                    guard line.offset >= previousEnd else {
                        throw FuzzInvariantViolation("line offset went backwards")
                    }
                    guard line.length > 0 else {
                        throw FuzzInvariantViolation("empty line emitted")
                    }
                    if line.length > input.3 {
                        guard line.isTruncated && line.data.count <= input.4 else {
                            throw FuzzInvariantViolation("oversized line exceeded prefixCap")
                        }
                    } else {
                        guard !line.isTruncated && line.data.count == line.length else {
                            throw FuzzInvariantViolation("normal line truncated unexpectedly")
                        }
                    }
                    previousEnd = line.end
                }
            }
        )
    }

    @Test func claudeLineDecoderResistsArbitraryAndMutatedJSON() throws {
        try FuzzRunner.check(
            label: "claude-line-decoder",
            baseSeed: 0x72A1_0002,
            iterations: 300,
            generate: { rng -> ChatLine in
                let payload: Data
                switch rng.nextInt(in: 0...3) {
                case 0:
                    payload = Data(FuzzGenerators.jsonObjectString(rng: &rng, maxDepth: 3).utf8)
                case 1:
                    let type = rng.pick(from: ["user", "assistant", "system", "attachment", "progress", "summary", "future_type"]) ?? "user"
                    let uuid = FuzzGenerators.safeIdentifier(rng: &rng, lengthRange: 4...16)
                    let content = FuzzGenerators.escapedJSONString(FuzzGenerators.displayText(rng: &rng, tokenCountRange: 0...16))
                    let json = #"{"type":"\#(type)","uuid":"\#(uuid)","parentUuid":null,"message":{"role":"user","content":\#(content)}}"#
                    payload = Data(json.utf8)
                case 2:
                    let base = Data(FuzzGenerators.jsonObjectString(rng: &rng, maxDepth: 2).utf8)
                    payload = ByteMutator.mutate(base, steps: rng.nextInt(in: 1...3), rng: &rng)
                default:
                    payload = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...256)
                }
                let offset = UInt64(rng.nextInt(in: 0...10_000))
                let truncated = rng.nextBool(numerator: 1, denominator: 6)
                let length = truncated ? payload.count + rng.nextInt(in: 1...64) : payload.count
                return ChatLine(offset: offset, length: length, data: payload)
            },
            property: { line in
                let decoded = ClaudeLine.decode(line)
                if line.isTruncated {
                    guard decoded == .invalid else {
                        throw FuzzInvariantViolation("truncated line decoded as non-invalid")
                    }
                }
                if case .record(let record) = decoded {
                    guard record.byteOffset == line.offset, record.byteLength == line.length else {
                        throw FuzzInvariantViolation("record offset/length mismatch")
                    }
                    guard !record.uuid.isEmpty else {
                        throw FuzzInvariantViolation("record decoded with empty uuid")
                    }
                }
            }
        )
    }

    @Test func codexPrefixRepairProducesValidJSONAndDecoderNeverTraps() throws {
        try FuzzRunner.check(
            label: "codex-prefix-classifier-decoder",
            baseSeed: 0x72A1_0003,
            iterations: 300,
            generate: { rng -> (Data, Bool, CodexRolloutDialect) in
                let baseData: Data
                switch rng.nextInt(in: 0...3) {
                case 0:
                    baseData = Data(FuzzGenerators.jsonObjectString(rng: &rng, maxDepth: 3).utf8)
                case 1:
                    let envelopeType = rng.pick(from: ["session_meta", "event_msg", "response_item", "turn_context", "compacted", "retained_context", "unknown_x"]) ?? "event_msg"
                    let payloadType = rng.pick(from: ["user_message", "agent_message", "item_completed", "message", "function_call", "function_call_output", "future_ev"]) ?? "user_message"
                    let text = FuzzGenerators.escapedJSONString(FuzzGenerators.displayText(rng: &rng, tokenCountRange: 0...12))
                    let json = #"{"type":"\#(envelopeType)","ordinal":\#(rng.nextInt(in: 0...1000)),"payload":{"type":"\#(payloadType)","role":"assistant","name":"shell","call_id":"c1","message":\#(text)}}"#
                    baseData = Data(json.utf8)
                case 2:
                    let full = Data(FuzzGenerators.jsonObjectString(rng: &rng, maxDepth: 3).utf8)
                    baseData = ByteMutator.truncate(full, rng: &rng)
                default:
                    baseData = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...256)
                }
                let isTruncated = rng.nextBool(numerator: 1, denominator: 3)
                let dialect: CodexRolloutDialect = rng.nextBool() ? .paginated : .legacy
                return (baseData, isTruncated, dialect)
            },
            property: { input in
                let data = input.0
                let complete = CodexJSONPrefix.isCompleteObject(data)
                let repaired = CodexJSONPrefix.repaired(data)
                if complete {
                    guard repaired == data else {
                        throw FuzzInvariantViolation("complete object repair altered bytes")
                    }
                }
                if let repaired {
                    do {
                        let parsed = try JSONSerialization.jsonObject(with: repaired)
                        guard parsed is [String: Any] else {
                            throw FuzzInvariantViolation("repaired JSON is not an object")
                        }
                    } catch let error as FuzzInvariantViolation {
                        throw error
                    } catch {
                        if let text = String(data: repaired, encoding: .utf8),
                           (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))) == nil
                        {
                            throw FuzzInvariantViolation("repaired JSON failed decoding: \(error)")
                        }
                    }
                }
                let classification = CodexLineClassifier.classify(data)
                let lineLength = input.1 ? data.count + 32 : data.count
                let line = ChatLine(offset: 0, length: lineLength, data: data)
                let context = CodexRecordDecoder.Context(dialect: input.2, cwd: "/tmp")
                _ = CodexRecordDecoder.decode(line, as: classification, in: context)
            }
        )
    }

    @Test func agyStepDecoderAndExtractorsResistHostileInputs() throws {
        try FuzzRunner.check(
            label: "agy-step-decoder",
            baseSeed: 0x72A1_0004,
            iterations: 300,
            generate: { rng -> ChatLine in
                let data: Data
                switch rng.nextInt(in: 0...2) {
                case 0:
                    let type = rng.pick(from: ["USER_INPUT", "PLANNER_RESPONSE", "GENERIC", "SYSTEM_MESSAGE", "CHECKPOINT", "ERROR_MESSAGE", "EPHEMERAL_MESSAGE", "CUSTOM"]) ?? "USER_INPUT"
                    let status = rng.pick(from: ["DONE", "RUNNING", "ERROR", "INVALID", "OTHER"]) ?? "DONE"
                    let content = FuzzGenerators.escapedJSONString(
                        "<USER_REQUEST>\n\(FuzzGenerators.displayText(rng: &rng, tokenCountRange: 0...10))\n</USER_REQUEST>\n<USER_SETTINGS_CHANGE>\nThe user changed setting `Model Selection` from A to B.\n</USER_SETTINGS_CHANGE>"
                    )
                    let json = #"{"step_index":\#(rng.nextInt(in: 0...50)),"type":"\#(type)","status":"\#(status)","created_at":"2026-11-07T15:52:19Z","model":"gemini-4-carbon-high","content":\#(content),"tool_calls":[{"name":"run","args":{"cmd":"ls"}}]}"#
                    data = rng.nextBool() ? Data(json.utf8) : ByteMutator.truncate(Data(json.utf8), rng: &rng)
                case 1:
                    let base = Data(FuzzGenerators.jsonObjectString(rng: &rng, maxDepth: 3).utf8)
                    data = ByteMutator.mutate(base, steps: rng.nextInt(in: 1...3), rng: &rng)
                default:
                    data = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...256)
                }
                let truncated = rng.nextBool(numerator: 1, denominator: 3)
                return ChatLine(offset: 64, length: truncated ? data.count + 16 : data.count, data: data)
            },
            property: { line in
                if let step = AgyStep.decode(line) {
                    guard step.offset == line.offset, step.length == line.length else {
                        throw FuzzInvariantViolation("AgyStep offset/length mismatch")
                    }
                    _ = step.request
                    _ = step.modelSelection
                    _ = step.plannerModel
                    _ = step.resultBody
                    _ = step.systemMessage
                    _ = step.trimmedError
                    _ = step.isPlannerError
                }
            }
        )
    }
}
