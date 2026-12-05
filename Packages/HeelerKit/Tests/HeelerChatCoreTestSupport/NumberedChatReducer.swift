import Foundation

import HeelerCore
import HeelerChatCore
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif

/// A stand-in program format for Chat's plumbing tests. Each `{"n":k}`
/// line becomes one user entry `n-k`; the conversation is titled with the
/// first line it was seeded with; `{"format":"old"}` is a format it does
/// not read; `{"continued":"<id>"}` links to another session;
/// `{"prompt":"<text>"}` is a typed prompt the file records (with
/// `"images":[…]`, the pasted image paths it records for one placeholder),
/// `{"compacted":true}` a compaction, and `{"tool":k,"output":"<text>"}`
/// tool row `t-k`, which references its line for the output instead of
/// keeping a preview, as a saved entry does. `{"workflow":"<id>",
/// "journal":"<path>","at":<epoch>}` launches Background Work, a Subagent
/// when it names no journal, and `{"ended":"<id>"}` ends it.
/// `{"turnEnded":true}` completes the turn the last prompt opened, or the
/// one opened above the loaded lines. `{"waiting":"<text>"}` is a prompt
/// shown before the file records it: entry `w-<offset>`, unrecorded.
package struct NumberedChatReducer: ChatTranscriptReducer {
    private struct Record: Codable {
        var n: Int?
        var format: String?
        var continued: String?
        var prompt: String?
        var images: [String]?
        var compacted: Bool?
        var tool: Int?
        var output: String?
        var workflow: String?
        var journal: String?
        var at: Double?
        var ended: String?
        var turnEnded: Bool?
        var waiting: String?
    }

    package let seed: ChatReducerSeed
    package private(set) var lines: [ChatLine] = []

    package init(seed: ChatReducerSeed) {
        self.seed = seed
    }

    package static func adapter(
        revision: Int = 1, limits: TranscriptFollower.Limits = TranscriptFollower.Limits(),
        wantsFirstLine: Bool = false
    ) -> ChatTranscriptAdapter {
        ChatTranscriptAdapter(
            revision: revision, limits: limits, wantsFirstLine: wantsFirstLine,
            makeReducer: { NumberedChatReducer(seed: $0) })
    }

    package static func line(_ n: Int) -> String { #"{"n":\#(n)}"# + "\n" }

    package static func lines(_ range: Range<Int>) -> String {
        range.map(line).joined()
    }

    /// Where line `n` starts in a file of `lines(0..<k)`.
    package static func offset(of n: Int) -> UInt64 {
        UInt64(lines(0..<n).utf8.count)
    }

    package static func ids(_ range: Range<Int>) -> [String] {
        range.map { "n-\($0)" }
    }

    package static func prompt(_ text: String, images: [String]? = nil) -> String {
        let data = (try? JSONEncoder().encode(Record(prompt: text, images: images))) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    package static let compaction = #"{"compacted":true}"# + "\n"

    package static let turnEnd = #"{"turnEnded":true}"# + "\n"

    package static func waiting(_ text: String) -> String {
        let data = (try? JSONEncoder().encode(Record(waiting: text))) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    package static func launch(_ id: String, journal: String?, at date: Date? = nil) -> String {
        let record = Record(workflow: id, journal: journal, at: date?.timeIntervalSince1970)
        let data = (try? JSONEncoder().encode(record)) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    package static func end(_ id: String) -> String {
        #"{"ended":"\#(id)"}"# + "\n"
    }

    package static func tool(_ n: Int, output: String) -> String {
        let data = (try? JSONEncoder().encode(Record(tool: n, output: output))) ?? Data()
        return String(decoding: data, as: UTF8.self) + "\n"
    }

    package mutating func append(_ lines: [ChatLine]) { self.lines += lines }
    package mutating func prepend(_ lines: [ChatLine]) { self.lines = lines + self.lines }

    package func transcript(_ context: ChatProjectionContext) -> ChatTranscript {
        let records = lines.map { (line: $0, record: Self.record($0)) }
        return ChatTranscript(
            entries: records.compactMap { line, record in
                if let prompt = record?.prompt {
                    return ChatEntry(
                        id: ChatEntryID("p-\(line.offset)"), sourceOffset: line.offset,
                        content: .user(ChatUserMessage(text: prompt)))
                }
                if let waiting = record?.waiting {
                    return ChatEntry(
                        id: ChatEntryID("w-\(line.offset)"), sourceOffset: line.offset,
                        content: .user(ChatUserMessage(text: waiting, delivery: .queued)))
                }
                if record?.compacted == true {
                    return ChatEntry(
                        id: ChatEntryID("c-\(line.offset)"), sourceOffset: line.offset,
                        content: .divider(ChatDivider(kind: .compaction)))
                }
                if let tool = record?.tool {
                    return ChatEntry(
                        id: ChatEntryID("t-\(tool)"), sourceOffset: line.offset,
                        content: .tool(
                            ChatToolActivity(
                                kind: .command, name: "Bash", title: "step \(tool)", status: .succeeded,
                                callID: "call-\(tool)",
                                output: ChatOutputReference(offset: line.offset, length: line.length))))
                }
                guard let n = record?.n else { return nil }
                return ChatEntry(
                    id: ChatEntryID("n-\(n)"), sourceOffset: line.offset,
                    content: .user(ChatUserMessage(text: "\(n)")))
            },
            title: seed.firstLine.map { String(decoding: $0.data, as: UTF8.self) },
            needsOlderHistory: context.windowStart > 0,
            recordedPrompts: records.compactMap { line, record in
                record?.prompt.map {
                    ChatRecordedPrompt(
                        offset: line.offset, text: $0, entryID: ChatEntryID("p-\(line.offset)"),
                        pastedImagePaths: record?.images)
                }
            },
            links: ChatTranscriptLinks(
                continuedInSessionID: records.lazy.compactMap { $0.record?.continued }.last),
            backgroundWork: Self.backgroundWork(records),
            latestPromptOffset: records.last { $0.record?.prompt != nil }?.line.offset,
            backgroundWorkEnds: Self.backgroundWorkEnds(records),
            turns: Self.turns(records).turns, precedingTurnEnd: Self.turns(records).precedingEnd,
            unrecordedEntryIDs: Set(
                records.compactMap { line, record in record?.waiting.map { _ in ChatEntryID("w-\(line.offset)") } }))
    }

    private static func turns(_ records: [(line: ChatLine, record: Record?)]) -> (turns: [ChatTurn], precedingEnd: ChatTurnEnd?) {
        var turns: [ChatTurn] = []
        var precedingEnd: ChatTurnEnd?
        for (line, record) in records {
            if record?.prompt != nil {
                turns.append(ChatTurn(firstEntryID: ChatEntryID("p-\(line.offset)")))
            } else if record?.turnEnded == true {
                if turns.isEmpty {
                    precedingEnd = ChatTurnEnd(ending: .completed)
                } else {
                    turns[turns.count - 1].ending = .completed
                }
            }
        }
        return (turns, precedingEnd)
    }

    private static func backgroundWorkEnds(_ records: [(line: ChatLine, record: Record?)]) -> [String: ChatBackgroundWorkEnd] {
        var ends: [String: ChatBackgroundWorkEnd] = [:]
        for (line, record) in records {
            if let id = record?.ended { ends[id] = ChatBackgroundWorkEnd(state: .completed, offset: line.offset) }
        }
        return ends
    }

    private static func backgroundWork(_ records: [(line: ChatLine, record: Record?)]) -> [ChatBackgroundWorkItem] {
        var items: [ChatBackgroundWorkItem] = []
        for (line, record) in records {
            if let id = record?.workflow {
                items.append(
                    ChatBackgroundWorkItem(
                        id: id, kind: record?.journal == nil ? .subagent : .workflow, title: id,
                        journalPath: record?.journal, launchOffset: line.offset,
                        launchedAt: record?.at.map { Date(timeIntervalSince1970: $0) }))
            }
            if let id = record?.ended, let index = items.firstIndex(where: { $0.id == id }) {
                items[index].state = .completed
                items[index].endOffset = line.offset
            }
        }
        return items
    }

    package var unsupportedFormat: String? {
        lines.lazy.compactMap { Self.record($0)?.format }.first
    }

    package func output(of line: ChatLine, for tool: ChatToolActivity) -> ChatToolOutput? {
        guard let record = Self.record(line), let n = record.tool, tool.callID == "call-\(n)" else { return nil }
        return .preview(record.output.map { ChatToolPreview(capping: $0) })
    }

    private static func record(_ line: ChatLine) -> Record? {
        try? JSONDecoder().decode(Record.self, from: line.data)
    }
}
