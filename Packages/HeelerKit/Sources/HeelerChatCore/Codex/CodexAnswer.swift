import Foundation
import HeelerCore

package enum CodexAnswer {
    package struct Choice: Equatable, Sendable {
        package enum Prompt: Equatable, Sendable {
            case command(String)
            case edit([String])
            case question(String)
        }

        package enum Reply: Equatable, Sendable {
            case accept
            case acceptForSession
            case acceptAlways
            case decline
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
    private static let editMethod = "item/fileChange/requestApproval"
    private static let questionMethod = "item/tool/requestUserInput"
    private static let amendment = "acceptWithExecpolicyAmendment"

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
            guard case .choose(let ordinal) = action, let command = dialog.subject.command,
                let option = dialog.option(ordinal), let reply = decision(on: option)
            else { return nil }
            return Choice(prompt: .command(command), reply: reply)
        case .codexPatch:
            guard case .choose(let ordinal) = action, !dialog.subject.destinations.isEmpty,
                let option = dialog.option(ordinal), let reply = decision(on: option), reply != .acceptAlways
            else { return nil }
            return Choice(prompt: .edit(dialog.subject.destinations), reply: reply)
        default:
            return nil
        }
    }

    private static func decision(on option: DialogOption) -> Choice.Reply? {
        switch (option.role, option.shortcut) {
        case (.approve, _): .accept
        case (.approvePersistent, "a"): .acceptForSession
        case (.approvePersistent, "p"): .acceptAlways
        case (.decline, "d"): .decline
        case (.decline, "esc"): .cancel
        default: nil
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
                var params: [String: Any] = ["threadId": thread, "excludeTurns": true]
                if case .edit = choice.prompt {
                    params["initialTurnsPage"] = ["limit": 1, "sortDirection": "desc", "itemsView": "full"]
                }
                try await socket.send(text(["id": 3 + index, "method": "thread/resume", "params": params]))
            }
            var unanswered = Set(3..<3 + threads.count)
            var requests: [[String: Any]] = []
            var changed: [String: [String]] = [:]
            let resumeDeadline = ContinuousClock.now + wait
            var settleDeadline: ContinuousClock.Instant?
            while true {
                guard let message = await next(from: inbox, until: settleDeadline ?? resumeDeadline) else {
                    guard unanswered.isEmpty else { return .absent }
                    break
                }
                guard let id = message["id"] else { continue }
                if message["method"] == nil {
                    guard let number = id as? Int else { continue }
                    unanswered.remove(number)
                    if unanswered.isEmpty, settleDeadline == nil {
                        settleDeadline = ContinuousClock.now + settle
                    }
                    if threads.indices.contains(number - 3) {
                        changed.merge(changedPaths(in: message, thread: threads[number - 3])) { _, new in new }
                    }
                } else {
                    requests.append(message)
                }
            }
            let matches: [(id: Any, result: [String: Any])] = requests.compactMap { request in
                guard let id = request["id"], let result = result(choice, for: request, changed: changed) else {
                    return nil
                }
                return (id, result)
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

    private static func changedPaths(in response: [String: Any], thread: String) -> [String: [String]] {
        let result = response["result"] as? [String: Any]
        let turns = (result?["initialTurnsPage"] as? [String: Any])?["data"] as? [[String: Any]] ?? []
        var paths: [String: [String]] = [:]
        for item in turns.flatMap({ $0["items"] as? [[String: Any]] ?? [] }) where item["type"] as? String == "fileChange" {
            guard let id = item["id"] as? String else { continue }
            let changes = item["changes"] as? [[String: Any]] ?? []
            paths["\(thread) \(id)"] = changes.compactMap { $0["path"] as? String }
        }
        return paths
    }

    private static func isShown(_ paths: [String], as destinations: [String]) -> Bool {
        guard paths.count == destinations.count else { return false }
        return destinations.allSatisfy { destination in
            var shown = squeezed(destination)
            if shown.hasPrefix("~/") { shown.removeFirst(2) }
            return paths.map(squeezed).count { $0 == shown || $0.hasSuffix("/" + shown) } == 1
        }
    }

    private static func result(
        _ choice: Choice, for message: [String: Any], changed: [String: [String]]
    ) -> [String: Any]? {
        let method = message["method"] as? String
        let params = message["params"] as? [String: Any] ?? [:]
        switch (choice.prompt, choice.reply) {
        case (.command(let command), _):
            guard method == commandMethod, params["networkApprovalContext"] as? [String: Any] == nil else { return nil }
            let actions = params["commandActions"] as? [[String: Any]] ?? []
            let shown = [params["command"] as? String] + actions.map { $0["command"] as? String }
            guard shown.contains(where: { $0.map(squeezed) == squeezed(command) }) else { return nil }
            let offered = params["availableDecisions"] as? [Any] ?? []
            switch choice.reply {
            case .accept: return ["decision": "accept"]
            case .decline:
                guard offered.contains(where: { $0 as? String == "decline" }) else { return nil }
                return ["decision": "decline"]
            case .cancel: return ["decision": "cancel"]
            case .acceptForSession:
                guard offered.contains(where: { $0 as? String == "acceptForSession" }) else { return nil }
                return ["decision": "acceptForSession"]
            case .acceptAlways:
                let rules = offered.compactMap { $0 as? [String: Any] }.filter { $0[amendment] != nil }
                guard rules.count == 1, let rule = rules.first else { return nil }
                return ["decision": rule]
            case .option, .note:
                return nil
            }
        case (.edit(let destinations), _):
            guard method == editMethod, let thread = params["threadId"] as? String,
                let item = params["itemId"] as? String, let paths = changed["\(thread) \(item)"],
                isShown(paths, as: destinations)
            else { return nil }
            switch choice.reply {
            case .accept: return ["decision": "accept"]
            case .acceptForSession: return ["decision": "acceptForSession"]
            case .decline: return ["decision": "decline"]
            case .cancel: return ["decision": "cancel"]
            case .acceptAlways, .option, .note: return nil
            }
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
            case .accept, .acceptForSession, .acceptAlways, .decline, .cancel:
                return nil
            }
            return ["answers": [id: ["answers": answers]]]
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
