import Foundation
import HeelerCore

package enum ClaudeTaskOutputEnd: Equatable, Sendable {
    case open
    case closed
    case capped

    package static let tailLength = 128

    package init(tail: Data) {
        let lines = String(decoding: tail, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count >= 2, lines[lines.count - 1].isEmpty else {
            self = .open
            return
        }
        let last = lines[lines.count - 2]
        if last == "[killed]" || (last.hasPrefix("[exited with code ") && last.hasSuffix("]")) {
            self = .closed
        } else if last.hasPrefix("[output truncated: exceeded ") && last.hasSuffix(" disk cap]") {
            self = .capped
        } else {
            self = .open
        }
    }
}

package struct ClaudeBackgroundCommandSearch: Sendable {
    private struct Answer: Sendable {
        let taskID: String
        let isBackgroundCommand: Bool
        let offset: UInt64
        let timestamp: String?
    }

    package private(set) var open: [String: String]
    package private(set) var found: [String: ChatBackgroundWorkItem] = [:]
    package private(set) var reachedCompaction = false
    private var answers: [String: Answer] = [:]

    private static let compactionMarker = Data("compact_boundary".utf8)

    package init(open: [String: String]) {
        self.open = open
    }

    package var terms: [String] { open.keys.sorted() + answers.keys.sorted() }

    package var isDone: Bool { reachedCompaction || (open.isEmpty && answers.isEmpty) }

    package func mayMatter(_ line: Data) -> Bool {
        if line.range(of: Self.compactionMarker) != nil { return true }
        if open.keys.contains(where: { line.range(of: Data($0.utf8)) != nil }) { return true }
        return answers.keys.contains { line.range(of: Data($0.utf8)) != nil }
    }

    package mutating func read(_ line: ClaudeLine) {
        switch line {
        case .record(let record):
            read(record)
        case .metadata(.queueOperation(operation: "enqueue", content: let content?, timestamp: _)):
            noteNotification(in: content)
        default:
            break
        }
    }

    package var results: [ChatBackgroundWorkItem] {
        var items = found
        for (callID, answer) in answers where answer.isBackgroundCommand && items[answer.taskID] == nil {
            guard let outputPath = open[answer.taskID] else { continue }
            var item = ChatBackgroundWorkItem(
                id: callID, kind: .command, title: String(localized: "Command"), outputPath: outputPath,
                launchOffset: answer.offset, launchedAt: ClaudeTranscriptProjection.date(answer.timestamp))
            item.taskID = answer.taskID
            items[answer.taskID] = item
        }
        return items.values.sorted { $0.launchOffset < $1.launchOffset }
    }

    private mutating func read(_ record: ClaudeRecord) {
        guard !record.isSidechain, record.teamName == nil else { return }
        switch record.kind {
        case .system("compact_boundary"):
            reachedCompaction = true
        case .attachment("task_status"):
            if let status = record.attachment?.taskStatus { note(status, at: record) }
        case .attachment("queued_command"):
            if let text = record.attachment?.queuedCommand?.text { noteNotification(in: text) }
        case .user where record.toolResults.isEmpty:
            if !record.isMeta { noteNotification(in: record.texts.joined(separator: "\n")) }
        case .user:
            noteAnswers(in: record)
        case .assistant:
            noteCalls(in: record)
        default:
            break
        }
    }

    private mutating func noteNotification(in text: String) {
        guard case .taskNotification(let notification) = ClaudeUserText.classify(text),
            let taskID = notification.taskID, open[taskID] != nil
        else { return }
        if notification.isMonitorEvent {
            guard notification.event?.hasPrefix(ClaudeTaskNotification.monitorClosingPrefix) == true else { return }
        } else if notification.status == "blocked" {
            return
        }
        open[taskID] = nil
    }

    private mutating func noteAnswers(in record: ClaudeRecord) {
        guard let result = record.toolResult?.result else { return }
        for answer in record.toolResults where !answer.toolUseID.isEmpty {
            if let taskID = result.backgroundTaskID, open[taskID] != nil {
                answers[answer.toolUseID] = Answer(
                    taskID: taskID, isBackgroundCommand: true, offset: record.byteOffset, timestamp: record.timestamp)
            } else if let taskID = result.taskID, open[taskID] != nil {
                answers[answer.toolUseID] = Answer(
                    taskID: taskID, isBackgroundCommand: false, offset: record.byteOffset, timestamp: record.timestamp)
            }
        }
    }

    private mutating func noteCalls(in record: ClaudeRecord) {
        for use in record.toolUses {
            guard let answer = answers.removeValue(forKey: use.id), let outputPath = open[answer.taskID] else {
                continue
            }
            switch use.name {
            case "TaskStop", "KillShell":
                open[answer.taskID] = nil
            case "Monitor":
                launch(use, taskID: answer.taskID, outputPath: outputPath, in: record)
            default:
                if answer.isBackgroundCommand { launch(use, taskID: answer.taskID, outputPath: outputPath, in: record) }
            }
        }
    }

    private mutating func launch(_ use: ClaudeToolUse, taskID: String, outputPath: String, in record: ClaudeRecord) {
        let command = use.input.command.flatMap { $0.isEmpty ? nil : $0 }
        let description = use.input.description.flatMap { $0.isEmpty ? nil : $0 }
        var item = ChatBackgroundWorkItem(
            id: use.id, kind: .command, title: command ?? description ?? String(localized: "Command"),
            subtitle: command == nil || description == command ? nil : description, outputPath: outputPath,
            launchOffset: record.byteOffset, launchedAt: ClaudeTranscriptProjection.date(record.timestamp))
        item.taskID = taskID
        found[taskID] = item
        open[taskID] = nil
    }

    private mutating func note(_ status: ClaudeTaskStatus, at record: ClaudeRecord) {
        guard let outputPath = open[status.taskID] else { return }
        open[status.taskID] = nil
        guard status.status == "running", let callID = status.toolUseID, !callID.isEmpty else { return }
        let command = status.command.flatMap { $0.isEmpty ? nil : $0 }
        let description = status.description.flatMap { $0.isEmpty ? nil : $0 }
        var item = ChatBackgroundWorkItem(
            id: callID, kind: .command, title: command ?? description ?? String(localized: "Command"),
            subtitle: command == nil || description == command ? nil : description, outputPath: outputPath,
            launchOffset: record.byteOffset)
        item.taskID = status.taskID
        found[status.taskID] = item
    }
}

package struct ClaudeBackgroundCommandScan: Sendable {
    package private(set) var search: ClaudeBackgroundCommandSearch
    package private(set) var end: UInt64
    package private(set) var spent = 0
    private var pending = Data()
    private var skipping = false

    package init(open: [String: String], windowStart: UInt64) {
        search = ClaudeBackgroundCommandSearch(open: open)
        end = windowStart
    }

    package func isFinished(budget: Int) -> Bool {
        search.isDone || end == 0 || spent >= budget
    }

    package mutating func consume(_ chunk: Data, at start: UInt64, lineCap: Int) {
        end = start
        spent += chunk.count
        let data: Data
        if skipping {
            guard let newline = chunk.lastIndex(of: 0x0A) else { return }
            data = Data(chunk[chunk.startIndex...newline])
            skipping = false
        } else {
            data = Data(chunk) + pending
        }
        pending = Data()
        var cursor = data.count
        while cursor > 0, !search.isDone {
            let newline = cursor - 1
            guard let previous = data[..<newline].lastIndex(of: 0x0A) else { break }
            feed(data[(previous + 1)..<newline], offset: start + UInt64(previous + 1))
            cursor = previous + 1
        }
        guard !search.isDone, cursor > 0 else { return }
        if start == 0 {
            feed(data[..<(cursor - 1)], offset: 0)
        } else if cursor > lineCap {
            skipping = true
        } else {
            pending = Data(data[..<cursor])
        }
    }

    package mutating func consume(newestFirst lines: [HostCommandScan.Line], downTo first: UInt64) {
        spent += Int(end - first)
        end = first
        for line in lines where !search.isDone { feed(line.data, offset: line.offset) }
    }

    private mutating func feed(_ line: Data, offset: UInt64) {
        let bytes = Data(line)
        guard search.mayMatter(bytes) else { return }
        search.read(ClaudeLine.decode(ChatLine(offset: offset, data: bytes)))
    }
}
