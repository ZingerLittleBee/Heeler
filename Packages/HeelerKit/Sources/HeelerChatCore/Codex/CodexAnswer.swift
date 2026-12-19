import Foundation
import HeelerCore

package enum CodexAnswer {
    package struct Choice: Equatable, Sendable {
        package enum Prompt: Equatable, Sendable {
            case command(String)
            case question(String)
        }

        package enum Reply: Equatable, Sendable {
            case accept
            case cancel
            case option(String)
            case note(String)
        }

        package let prompt: Prompt
        package let reply: Reply

        package init(prompt: Prompt, reply: Reply) {
            self.prompt = prompt
            self.reply = reply
        }
    }

    package enum Outcome: Equatable, Sendable {
        case delivered
        case absent
        case unknown
    }

    private static let otherLabel = "None of the above"
    private static let commandMethod = "item/commandExecution/requestApproval"
    private static let questionMethod = "item/tool/requestUserInput"

    package static func choice(_ action: DialogAction, on dialog: BlockedDialog) -> Choice? {
        switch dialog.kind {
        case .codexQuestion:
            guard dialog.progress == "Question 1/1", let question = dialog.subject.question else { return nil }
            switch action {
            case .choose(let ordinal):
                guard let option = dialog.option(ordinal), option.role == .answer else { return nil }
                return Choice(prompt: .question(question), reply: .option(option.label))
            case .respond(let ordinal, let text):
                let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard dialog.option(ordinal)?.role == .otherText, !note.isEmpty else { return nil }
                return Choice(prompt: .question(question), reply: .note(note))
            default:
                return nil
            }
        case .codexExec:
            guard case .choose(let ordinal) = action, let command = dialog.subject.command else { return nil }
            switch dialog.option(ordinal)?.role {
            case .approve: return Choice(prompt: .command(command), reply: .accept)
            case .decline: return Choice(prompt: .command(command), reply: .cancel)
            default: return nil
            }
        default:
            return nil
        }
    }

    package static func deliver(
        _ choice: Choice, over socket: any HostWebSocket,
        wait: Duration = .seconds(5), settle: Duration = .seconds(1)
    ) async -> Outcome {
        let inbox = Inbox()
        let reader = Task {
            do {
                while !Task.isCancelled { await inbox.push(try await socket.receive()) }
            } catch {
                await inbox.end()
            }
        }
        let outcome = await converse(choice, socket: socket, inbox: inbox, wait: wait, settle: settle)
        reader.cancel()
        await socket.close()
        return outcome
    }

    private static func converse(
        _ choice: Choice, socket: any HostWebSocket, inbox: Inbox, wait: Duration, settle: Duration
    ) async -> Outcome {
        let requestID: String
        let reply: String
        do {
            try await socket.send(
                text([
                    "id": 1, "method": "initialize",
                    "params": [
                        "clientInfo": ["name": "heeler", "title": "Heeler", "version": "1"],
                        "capabilities": ["experimentalApi": true],
                    ],
                ]))
            _ = try await response(1, from: inbox, within: wait)
            try await socket.send(text(["method": "initialized"]))
            try await socket.send(text(["id": 2, "method": "thread/loaded/list", "params": [String: Any]()]))
            let loaded = try await response(2, from: inbox, within: wait)["result"] as? [String: Any]
            let threads = loaded?["data"] as? [String] ?? []
            guard !threads.isEmpty, loaded?["nextCursor"] as? String == nil else { return .absent }
            for (index, thread) in threads.enumerated() {
                try await socket.send(
                    text(["id": 3 + index, "method": "thread/resume", "params": ["threadId": thread, "excludeTurns": true]]))
            }
            var unanswered = Set(3..<3 + threads.count)
            var matches: [(id: Any, result: [String: Any])] = []
            let resumeDeadline = ContinuousClock.now + wait
            var settleDeadline: ContinuousClock.Instant?
            while true {
                guard let message = await next(from: inbox, until: settleDeadline ?? resumeDeadline) else {
                    guard unanswered.isEmpty else { return .absent }
                    break
                }
                guard let id = message["id"] else { continue }
                if message["method"] == nil {
                    if let number = id as? Int {
                        unanswered.remove(number)
                        if unanswered.isEmpty, settleDeadline == nil {
                            settleDeadline = ContinuousClock.now + settle
                        }
                    }
                } else if let result = result(choice, for: message) {
                    matches.append((id, result))
                }
            }
            guard matches.count == 1, let match = matches.first else { return .absent }
            requestID = String(describing: match.id)
            reply = text(["id": match.id, "result": match.result])
        } catch {
            return .absent
        }
        do {
            try await socket.send(reply)
        } catch {
            return .unknown
        }
        let resolvedDeadline = ContinuousClock.now + wait
        while let message = await next(from: inbox, until: resolvedDeadline) {
            guard message["method"] as? String == "serverRequest/resolved",
                let resolved = (message["params"] as? [String: Any])?["requestId"]
            else { continue }
            if String(describing: resolved) == requestID { return .delivered }
        }
        return .unknown
    }

    private static func result(_ choice: Choice, for message: [String: Any]) -> [String: Any]? {
        let method = message["method"] as? String
        let params = message["params"] as? [String: Any] ?? [:]
        switch (choice.prompt, choice.reply) {
        case (.command(let command), .accept), (.command(let command), .cancel):
            guard method == commandMethod, params["networkApprovalContext"] as? [String: Any] == nil else { return nil }
            let actions = params["commandActions"] as? [[String: Any]] ?? []
            let shown = [params["command"] as? String] + actions.map { $0["command"] as? String }
            guard shown.contains(where: { $0.map(squeezed) == squeezed(command) }) else { return nil }
            return ["decision": choice.reply == .accept ? "accept" : "cancel"]
        case (.question(let text), _):
            guard method == questionMethod,
                let questions = params["questions"] as? [[String: Any]], questions.count == 1,
                let question = questions.first, let id = question["id"] as? String,
                (question["question"] as? String).map(squeezed) == squeezed(text)
            else { return nil }
            let labels = (question["options"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String }
            let answers: [String]
            switch choice.reply {
            case .option(let shown):
                let same = labels.filter { squeezed($0) == squeezed(shown) }
                guard same.count == 1 else { return nil }
                answers = same
            case .note(let note):
                guard question["isOther"] as? Bool == true else { return nil }
                answers = [otherLabel, "user_note: \(note)"]
            case .accept, .cancel:
                return nil
            }
            return ["answers": [id: ["answers": answers]]]
        default:
            return nil
        }
    }

    private static func squeezed(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace })
    }

    private static func text(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func response(_ id: Int, from inbox: Inbox, within wait: Duration) async throws -> [String: Any] {
        let deadline = ContinuousClock.now + wait
        while let message = await next(from: inbox, until: deadline) {
            guard message["method"] == nil, message["id"] as? Int == id else { continue }
            guard message["error"] == nil else { break }
            return message
        }
        throw CancellationError()
    }

    private static func next(from inbox: Inbox, until deadline: ContinuousClock.Instant) async -> [String: Any]? {
        while true {
            if ContinuousClock.now >= deadline { return nil }
            if let line = await inbox.pop() {
                return (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
            }
            if await inbox.ended { return nil }
            guard (try? await Task.sleep(for: .milliseconds(10))) != nil else { return nil }
        }
    }

    private actor Inbox {
        private var lines: [String] = []
        private(set) var ended = false

        func push(_ line: String) {
            lines.append(line)
        }

        func end() {
            ended = true
        }

        func pop() -> String? {
            lines.isEmpty ? nil : lines.removeFirst()
        }
    }
}
