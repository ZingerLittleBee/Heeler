import Foundation
import HeelerExtensionCore

package enum GrokStoreTranslator {
    package static let directoryUpdate = "heeler_session_directory"
    package static let directoryOffset: UInt64 = 1

    package struct Turn: Sendable {
        package var index: Int
        package var kind: GrokStoreRecords.Turn.Kind
        package var opensWithPrompt: Bool
        package var itemCount: Int
        package var header: GrokStoreMessage

        package init(_ turn: GrokStoreRecords.Turn) {
            index = turn.index
            kind = turn.kind
            opensWithPrompt = turn.opensWithPrompt
            itemCount = turn.itemCount
            let header = GrokStoreMessage(turn.header)
            if turn.itemCount == 0, let first = header.fields.first, header.fields.count == 1,
                let inner = header.message(first.number)
            {
                self.header = inner
            } else {
                self.header = header
            }
        }

        package var firstStep: Int { opensWithPrompt ? 1 : 0 }
        package var compactions: [Int] { header.numbers(1001).map { Int(clamping: $0) } }

        package var ending: Ending? {
            let record = header.message(1000)
            if let settled = record?.message(5) {
                let error = settled.message(4)
                return Ending(
                    outcome: settled.number(2) ?? 1, isSendNow: settled.number(5) == 2,
                    isExit: settled.number(5) == 4 || settled.number(6) == 1000,
                    error: [error?.string(2), error?.string(3)].compactMap(\.self).filter { !$0.isEmpty }
                        .joined(separator: "\n").nonEmpty ?? settled.string(3)?.nonEmpty,
                    endedAt: settled.number(9), elapsed: record?.number(4))
            }
            guard let run = header.message(17), let status = run.number(2), (2...4).contains(status) else { return nil }
            return Ending(
                outcome: status == 2 ? 1 : status == 3 ? 3 : 2, isSendNow: false, isExit: false, error: nil,
                endedAt: run.number(4), elapsed: nil)
        }
    }

    package struct Ending: Sendable {
        package var outcome: Int64
        package var isSendNow: Bool
        package var isExit: Bool
        package var error: String?
        package var endedAt: Int64?
        package var elapsed: Int64?
    }

    package struct Step: Sendable {
        package var lines: [ChatLine] = []
        package var callID: String?
        package var isBackgrounded = false
        package var isRejected = false
        package var isUnanswered = false
        package var waitingLines: [ChatLine] = []
        package var fullStep: String?
    }

    private enum Slot: UInt64 {
        case compaction = 0
        case main = 1
        case started = 2
        case result = 3
        case end = 4
    }

    private static let turnShift: UInt64 = 24
    private static let itemsStart: UInt64 = 1 << 17
    private static let completionsStart: UInt64 = (1 << 16) + 64
    private static let endStart: UInt64 = (1 << 24) - 256
    private static let compactionLimit = 128

    package static func turnStart(_ turn: Int) -> UInt64 { UInt64(max(turn, 0) + 1) << turnShift }

    package static func turnEnd(_ turn: Turn) -> UInt64 {
        turnStart(turn.index) + endStart + 1 + UInt64(min(turn.compactions.count, compactionLimit))
    }

    package static func windowOffset(of position: GrokStorePosition) -> UInt64 {
        position.item == 0 ? turnStart(position.turn) : offset(of: position, .compaction)
    }

    package static func position(at offset: UInt64) -> GrokStorePosition? {
        let turn = Int(offset >> turnShift) - 1
        let rest = offset & ((1 << turnShift) - 1)
        guard turn >= 0, rest < endStart else { return nil }
        return GrokStorePosition(turn: turn, item: rest < itemsStart ? 0 : Int((rest - itemsStart) / 8))
    }

    private static func offset(of position: GrokStorePosition, _ slot: Slot) -> UInt64 {
        turnStart(position.turn) + itemsStart + UInt64(position.item) * 8 + slot.rawValue
    }

    package static func directoryLine(workspace: String) -> ChatLine? {
        var path = workspace
        if path.hasPrefix("file://") {
            path = String(path.dropFirst("file://".count))
            path = path.removingPercentEncoding ?? path
        }
        path = WindowsStagePath.windowsPath(fromSFTP: path) ?? path
        guard RemoteHostPath.isAbsolute(path) else { return nil }
        return line(directoryOffset, ["sessionUpdate": .string(directoryUpdate), "cwd": .string(path)])
    }

    package static func blank(at offset: UInt64) -> ChatLine {
        line(offset, ["sessionUpdate": "background_tasks"])
    }

    package static func promptText(_ item: GrokStoreRecords.Item) -> (text: String?, reference: String?) {
        let message = GrokStoreMessage(item.head)
        return (message.string(1)?.nonEmpty, message.reference(18))
    }

    package static func promptLines(
        of turn: Turn, item: GrokStoreRecords.Item, text override: String? = nil
    ) -> [ChatLine] {
        let message = GrokStoreMessage(item.head)
        let promptOffset = turnStart(turn.index) + (UInt64(item.hash.prefix(4), radix: 16) ?? 0)
        let ending = turn.ending
        let started = ending.flatMap { end in end.elapsed.flatMap { elapsed in end.endedAt.map { $0 - elapsed } } }
            ?? message.number(25) ?? turn.header.message(17)?.number(3)
        let text = override ?? message.string(1) ?? ""

        func chunk(_ index: Int, _ content: [String: GrokStoreValue], isHidden: Bool = false) -> ChatLine {
            var meta: [String: GrokStoreValue] = ["promptIndex": .number(turn.index)]
            if isHidden { meta["hideFromScrollback"] = true }
            return line(
                promptOffset + UInt64(index),
                ["sessionUpdate": "user_message_chunk", "content": .object(content), "_meta": .object(meta)],
                at: started, event: "turn\(turn.index)-\(index)")
        }

        if turn.kind == .shell {
            let command = line(
                promptOffset,
                [
                    "sessionUpdate": "user_message_chunk",
                    "content": ["type": "text", "text": .string(text), "_meta": ["bash_command": .string(text)]],
                ])
            let call = line(
                promptOffset + 1,
                [
                    "sessionUpdate": "tool_call", "toolCallId": .string(shellCallID(turn.index)),
                    "title": .string(text), "rawInput": ["command": .string(text)],
                ])
            return [command, call]
        }

        guard message.number(5) != 1 else {
            var lines = [chunk(0, ["type": "text", "text": .string(text)], isHidden: true)]
            for (index, completion) in message.messages(1002).prefix(64).enumerated() {
                lines.append(completionLine(completion, at: turnStart(turn.index) + completionsStart + UInt64(index)))
            }
            return lines
        }

        var lines: [ChatLine] = []
        if !text.isEmpty {
            var content: [String: GrokStoreValue] = ["type": "text", "text": .string(text)]
            let context = message.message(3)
            let commands = (context?.messages(12) ?? []).flatMap { [$0.string(5), $0.string(1)] }
            if text.hasPrefix("/"), commands.compactMap(\.self).contains(where: { name in
                let name = name.hasPrefix("/") ? String(name.dropFirst()) : name
                return !name.isEmpty && text.dropFirst().prefix { !$0.isWhitespace } == name
            }) {
                content["_meta"] = ["displayText": .string(text), "displayAsSkill": true]
            }
            lines.append(chunk(0, content))
        }
        for _ in (message.message(3)?.messages(1) ?? []).prefix(63) {
            lines.append(chunk(lines.count, ["type": "image"]))
        }
        return lines.isEmpty ? [chunk(0, ["type": "text", "text": ""])] : lines
    }

    package static func endLines(of turn: Turn, isRejected: Bool, from lowest: Int) -> [ChatLine] {
        var lines: [ChatLine] = []
        let ending = turn.ending
        let steps = turn.itemCount - turn.firstStep
        for (index, count) in turn.compactions.prefix(compactionLimit).enumerated() {
            let update: [String: GrokStoreValue] = ["sessionUpdate": "compaction_checkpoint"]
            if count >= steps, ending != nil {
                lines.append(line(turnStart(turn.index) + endStart + 1 + UInt64(index), update))
            } else if count + turn.firstStep >= lowest {
                let position = GrokStorePosition(turn: turn.index, item: count + turn.firstStep)
                lines.append(line(offset(of: position, .compaction), update))
            }
        }
        guard let ending else { return lines }
        var update: [String: GrokStoreValue] = ["sessionUpdate": "turn_completed"]
        var meta: [String: GrokStoreValue] = [:]
        switch ending.outcome {
        case 2:
            update["stop_reason"] = "cancelled"
            if ending.isSendNow {
                meta["cancelTrigger"] = "send_now"
            } else if isRejected {
                meta["cancellationCategory"] = "PermissionRejected"
            } else if ending.isExit {
                meta["cancelTrigger"] = "shutdown"
            }
        case 3:
            update["stop_reason"] = "error"
            update["agent_result"] = ending.error.map { .string($0) }
        default:
            update["stop_reason"] = "end_turn"
        }
        update["elapsed_ms"] = ending.elapsed.map { .number($0) }
        lines.append(line(turnStart(turn.index) + endStart, update, at: ending.endedAt, meta: meta))
        return lines
    }

    package struct PendingCall: Sendable {
        package var id: String
        var tool: GrokStoreTool
    }

    package static func pendingCalls(_ messages: [Data]) -> [PendingCall] {
        messages.flatMap { data -> [PendingCall] in
            guard let value = message(data), case .array(let content) = value["content"] else { return [] }
            return content.compactMap { item in
                guard item["type"]?.stringValue == "tool-call", let id = item["toolCallId"]?.stringValue, !id.isEmpty,
                    let name = item["toolName"]?.stringValue
                else { return nil }
                return PendingCall(
                    id: id, tool: GrokStoreTool(pending: name, arguments: item["args"] ?? item["input"] ?? .null))
            }
        }
    }

    package static func pendingLines(_ calls: [PendingCall], after turn: Turn) -> [ChatLine] {
        calls.prefix(64).enumerated().map { index, call in
            let position = GrokStorePosition(turn: turn.index, item: turn.itemCount + index)
            return line(offset(of: position, .main), callUpdate(call.tool, id: call.id))
        }
    }

    private static func message(_ data: Data) -> JSONValue? {
        if let value = try? JSONDecoder().decode(JSONValue.self, from: data) { return value }
        return CodexJSONPrefix.repaired(data).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
    }

    package static func step(_ item: GrokStoreRecords.Item, in turn: Turn) -> Step {
        let message = GrokStoreMessage(item.head)
        let position = item.position
        if turn.kind == .shell {
            let output = GrokStoreTool.joined(message.string(1), message.string(2))
            let result = GrokStoreTool.Result(
                text: output, raw: ["type": "Bash", "exit_code": .number(message.number(3) ?? 0)])
            return Step(
                lines: [line(offset(of: position, .result), resultUpdate(result, id: shellCallID(turn.index)))])
        }
        if let text = message.message(1)?.string(1) {
            return Step(lines: text.isEmpty ? [] : [
                line(
                    offset(of: position, .main),
                    ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": .string(text)]],
                    at: message.message(1)?.number(3))
            ])
        }
        if let text = message.message(3)?.string(1) {
            return Step(lines: text.isEmpty ? [] : [
                line(
                    offset(of: position, .main),
                    ["sessionUpdate": "agent_thought_chunk", "content": ["type": "text", "text": .string(text)]])
            ])
        }
        guard let call = message.message(2) else { return Step() }
        return toolStep(call, item: item)
    }

    private static let commonToolFields: Set<Int> = [57, 59, 60, 1005, 1006]

    private static func toolStep(_ call: GrokStoreMessage, item: GrokStoreRecords.Item) -> Step {
        let common = call.has(57) ? call : closingFields(item.tail) ?? call
        let position = item.position
        let id = common.string(57)?.nonEmpty ?? "turn\(position.turn)-\(position.item)"
        guard var kind = call.fields.first(where: { !commonToolFields.contains($0.number) })?.number,
            var payload = call.message(kind)
        else { return Step() }
        var step = Step(callID: id)
        if kind == 34 {
            step.fullStep = payload.reference(1)
            if let preview = payload.message(5),
                let inner = preview.fields.first(where: { !commonToolFields.contains($0.number) })?.number,
                let innerPayload = preview.message(inner)
            {
                kind = inner
                payload = innerPayload
            }
        }
        let tool = GrokStoreTool(finished: kind, payload)
        let result = GrokStoreTool.Result(kind, payload, isCut: item.isCut || step.fullStep != nil)
        let started = common.number(59)
        let ended = common.number(60)
        step.lines.append(line(offset(of: position, .main), callUpdate(tool, id: id), at: started))
        if tool.isSpawn {
            step.lines.append(line(offset(of: position, .started), spawnUpdate(tool, id: id), at: started))
        } else if result.isBackgrounded {
            step.lines.append(
                line(
                    offset(of: position, .started),
                    ["sessionUpdate": "task_backgrounded", "tool_call_id": .string(id), "task_id": .string(id)],
                    at: ended))
        }
        step.waitingLines = step.lines
        step.lines.append(line(offset(of: position, .result), resultUpdate(result, id: id), at: ended))
        if let report = result.subagentReport {
            var update: [String: GrokStoreValue] = [
                "sessionUpdate": "subagent_finished", "subagent_id": .string(id), "status": "completed",
            ]
            update["output"] = report.text.map { .string($0) }
            update["duration_ms"] = report.milliseconds.map { .number($0) }
            update["tool_calls"] = report.toolCalls.map { .number($0) }
            step.lines.append(line(offset(of: position, .end), update, at: ended))
        }
        step.isBackgrounded = result.isBackgrounded
        step.isRejected = result.notRun == "rejected"
        step.isUnanswered = result.isUnanswered
        return step
    }

    private static func closingFields(_ tail: Data) -> GrokStoreMessage? {
        let bytes = [UInt8](tail)
        guard bytes.count > 3 else { return nil }
        for index in stride(from: bytes.count - 3, through: 0, by: -1) where bytes[index] == 0xCA && bytes[index + 1] == 0x03 {
            let message = GrokStoreMessage(bytes[index...])
            if let id = message.string(57), !message.isCut(57), id.hasPrefix("call"), message.has(59) || message.has(60) {
                return message
            }
        }
        return nil
    }

    package static func shellEnd(_ entry: Data, at position: (String) -> GrokStorePosition?) -> ChatLine? {
        let entry = GrokStoreMessage(entry)
        guard let id = entry.string(1), let position = position(id), let end = entry.message(2) else { return nil }
        return line(
            offset(of: position, .end),
            taskEnd(
                id: id, kind: "bash", status: end.number(1), title: nil, exitCode: end.number(2), signal: end.string(3),
                isHidden: true),
            at: end.number(5))
    }

    private static func completionLine(_ completion: GrokStoreMessage, at offset: UInt64) -> ChatLine {
        let id = completion.string(10)?.nonEmpty ?? completion.string(1) ?? ""
        let status = completion.number(3)
        if completion.number(2) == 2 {
            var update: [String: GrokStoreValue] = [
                "sessionUpdate": "subagent_finished", "subagent_id": .string(id),
                "status": status == 2 ? "failed" : status == 3 ? "cancelled" : "completed",
            ]
            update["output"] = completion.string(5)?.nonEmpty.map { .string($0) }
            update["duration_ms"] = completion.number(1000).map { .number($0) }
            return line(offset, update, at: completion.number(12))
        }
        return line(
            offset,
            taskEnd(
                id: id, kind: completion.number(2) == 1000 ? "execute" : "bash", status: status,
                title: completion.string(4), exitCode: completion.number(1001), signal: completion.string(1002),
                isHidden: false),
            at: completion.number(12))
    }

    private static func taskEnd(
        id: String, kind: String, status: Int64?, title: String?, exitCode: Int64?, signal: String?, isHidden: Bool
    ) -> [String: GrokStoreValue] {
        var snapshot: [String: GrokStoreValue] = ["task_id": .string(id), "kind": .string(kind)]
        snapshot["command"] = title?.nonEmpty.map { .string($0) }
        if let signal = signal?.nonEmpty {
            snapshot["signal"] = .string(signal)
        } else if status == 3 {
            snapshot["explicitly_killed"] = true
        } else {
            snapshot["exit_code"] = .number(exitCode ?? (status == 2 ? 1 : 0))
        }
        var update: [String: GrokStoreValue] = ["sessionUpdate": "task_completed", "task_snapshot": .object(snapshot)]
        if isHidden { update["_meta"] = ["hideFromScrollback": true] }
        return update
    }

    private static func shellCallID(_ turn: Int) -> String { "bash-mode-\(turn)" }

    private static func callUpdate(_ tool: GrokStoreTool, id: String) -> [String: GrokStoreValue] {
        var update: [String: GrokStoreValue] = [
            "sessionUpdate": "tool_call", "toolCallId": .string(id), "title": .string(tool.name),
            "rawInput": .object(tool.input),
        ]
        var description: [String: GrokStoreValue] = ["name": .string(tool.name)]
        description["kind"] = tool.kind.map { .string($0) }
        description["label"] = tool.label.map { .string($0) }
        update["_meta"] = ["x.ai/tool": .object(description)]
        update["content"] = tool.preview.map { .array([$0]) }
        return update
    }

    private static func spawnUpdate(_ tool: GrokStoreTool, id: String) -> [String: GrokStoreValue] {
        var update: [String: GrokStoreValue] = ["sessionUpdate": "subagent_spawned", "subagent_id": .string(id)]
        update["description"] = tool.input["description"]
        update["subagent_type"] = tool.input["subagent_type"]
        return update
    }

    private static func resultUpdate(_ result: GrokStoreTool.Result, id: String) -> [String: GrokStoreValue] {
        var update: [String: GrokStoreValue] = [
            "sessionUpdate": "tool_call_update", "toolCallId": .string(id), "rawOutput": .object(result.raw),
        ]
        if !result.isBackgrounded { update["status"] = result.isFailure ? "failed" : "completed" }
        if let notRun = result.notRun { update["_meta"] = ["toolNotRun": .string(notRun)] }
        var content: [GrokStoreValue] = []
        if let text = result.text?.nonEmpty {
            content.append(["type": "content", "content": ["type": "text", "text": .string(text)]])
        }
        for _ in 0..<result.images {
            content.append(["type": "content", "content": ["type": "image"]])
        }
        if let diff = result.diff { content.append(diff) }
        if !content.isEmpty { update["content"] = .array(content) }
        return update
    }

    private static func line(
        _ offset: UInt64, _ update: [String: GrokStoreValue], at milliseconds: Int64? = nil, event: String? = nil,
        meta: [String: GrokStoreValue] = [:]
    ) -> ChatLine {
        var meta = meta
        meta["eventId"] = event.map { .string($0) }
        var record: [String: GrokStoreValue] = [:]
        if let milliseconds, milliseconds > 0 {
            meta["agentTimestampMs"] = .number(milliseconds)
            record["timestamp"] = .number(milliseconds / 1_000)
        }
        record["params"] = ["update": .object(update), "_meta": .object(meta)]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return ChatLine(offset: offset, data: (try? encoder.encode(GrokStoreValue.object(record).json)) ?? Data())
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
