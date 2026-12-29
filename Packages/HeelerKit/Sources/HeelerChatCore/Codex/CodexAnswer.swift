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
            case other
            case note(String)
        }

        package let prompt: Prompt
        package let reply: Reply
        package let requestName: String?

        package init(prompt: Prompt, reply: Reply, requestName: String? = nil) {
            self.prompt = prompt
            self.reply = reply
            self.requestName = requestName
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

    package static func choice(_ action: DialogAction, on dialog: BlockedDialog, requestName: String? = nil) -> Choice? {
        switch dialog.kind {
        case .codexQuestion:
            guard dialog.progress == "Question 1/1", let question = dialog.subject.question else { return nil }
            switch action {
            case .choose(let ordinal):
                guard let option = dialog.option(ordinal) else { return nil }
                switch option.role {
                case .answer: return Choice(prompt: .question(question), reply: .option(option.label), requestName: requestName)
                case .otherText: return Choice(prompt: .question(question), reply: .other, requestName: requestName)
                default: return nil
                }
            case .respond(let ordinal, let text):
                let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard dialog.option(ordinal)?.role == .otherText, !note.isEmpty else { return nil }
                return Choice(prompt: .question(question), reply: .note(note), requestName: requestName)
            case .dismiss:
                guard dialog.focus.notesText == nil else { return nil }
                return Choice(prompt: .question(question), reply: .cancel, requestName: requestName)
            default:
                return nil
            }
        case .codexExec:
            guard let command = dialog.subject.command else { return nil }
            switch action {
            case .choose(let ordinal):
                guard let option = dialog.option(ordinal), let reply = decision(on: option) else { return nil }
                return Choice(prompt: .command(command), reply: reply, requestName: requestName)
            case .dismiss:
                return Choice(prompt: .command(command), reply: .cancel, requestName: requestName)
            default:
                return nil
            }
        case .codexPatch:
            guard !dialog.subject.destinations.isEmpty else { return nil }
            switch action {
            case .choose(let ordinal):
                guard let option = dialog.option(ordinal), let reply = decision(on: option), reply != .acceptAlways
                else { return nil }
                return Choice(prompt: .edit(dialog.subject.destinations), reply: reply, requestName: requestName)
            case .dismiss:
                return Choice(prompt: .edit(dialog.subject.destinations), reply: .cancel, requestName: requestName)
            default:
                return nil
            }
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

    private enum Payload {
        case result([String: Any])
        case interrupt(threadID: String, turnID: String)
    }

    private static func converse(
        _ choice: Choice, socket: any HostWebSocket, inbox: Inbox, wait: Duration, settle: Duration
    ) async -> Outcome {
        let target: (thread: String, id: String)?
        if let requestName = choice.requestName {
            guard let parsed = parsedRequestName(requestName) else { return .absent }
            target = parsed
        } else {
            target = nil
        }
        let requestID: String
        let reply: String
        let interruptID: Int?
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
            let resumedThreads: [String]
            if let target {
                if loaded?["nextCursor"] as? String == nil {
                    guard threads.contains(target.thread) else { return .absent }
                }
                resumedThreads = [target.thread]
            } else {
                guard !threads.isEmpty, loaded?["nextCursor"] as? String == nil else { return .absent }
                resumedThreads = threads
            }
            for (index, thread) in resumedThreads.enumerated() {
                var params: [String: Any] = ["threadId": thread, "excludeTurns": true]
                if case .edit = choice.prompt {
                    params["initialTurnsPage"] = ["limit": 1, "sortDirection": "desc", "itemsView": "full"]
                }
                try await socket.send(text(["id": 3 + index, "method": "thread/resume", "params": params]))
            }
            var unanswered = Set(3..<3 + resumedThreads.count)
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
                    if resumedThreads.indices.contains(number - 3) {
                        changed.merge(changedPaths(in: message, thread: resumedThreads[number - 3])) { _, new in new }
                    }
                } else {
                    requests.append(message)
                }
            }
            let matches: [(id: Any, payload: Payload)] = requests.compactMap { request in
                guard let id = request["id"], matchesTarget(target, request: request, id: id),
                    let payload = payload(choice, for: request, changed: changed)
                else {
                    return nil
                }
                return (id, payload)
            }
            guard matches.count == 1, let match = matches.first else { return .absent }
            requestID = String(describing: match.id)
            switch match.payload {
            case .result(let result):
                interruptID = nil
                reply = text(["id": match.id, "result": result])
            case .interrupt(let threadID, let turnID):
                let nextID = 3 + resumedThreads.count
                interruptID = nextID
                reply = text([
                    "id": nextID, "method": "turn/interrupt",
                    "params": ["threadId": threadID, "turnId": turnID],
                ])
            }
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
            if let interruptID, message["method"] == nil, message["id"] as? Int == interruptID, message["error"] != nil {
                return .absent
            }
            guard message["method"] as? String == "serverRequest/resolved",
                let params = message["params"] as? [String: Any],
                let resolved = params["requestId"]
            else { continue }
            if let target, let resolvedThread = params["threadId"] as? String, resolvedThread != target.thread {
                continue
            }
            if String(describing: resolved) == requestID { return .delivered }
        }
        return .unknown
    }

    private static func parsedRequestName(_ name: String) -> (thread: String, id: String)? {
        guard let hash = name.lastIndex(of: "#") else { return nil }
        let thread = String(name[..<hash])
        let id = String(name[name.index(after: hash)...])
        guard !thread.isEmpty, !id.isEmpty else { return nil }
        return (thread, id)
    }

    private static func matchesTarget(
        _ target: (thread: String, id: String)?, request: [String: Any], id: Any
    ) -> Bool {
        guard let target else { return true }
        let params = request["params"] as? [String: Any]
        guard params?["threadId"] as? String == target.thread else { return false }
        return String(describing: id) == target.id
    }

    package static func changedPaths(in response: [String: Any], thread: String) -> [String: [String]] {
        let result = response["result"] as? [String: Any]
        let turns = (result?["initialTurnsPage"] as? [String: Any])?["data"] as? [[String: Any]] ?? []
        var paths: [String: [String]] = [:]
        for item in turns.flatMap({ $0["items"] as? [[String: Any]] ?? [] }) where item["type"] as? String == "fileChange" {
            guard let id = item["id"] as? String else { continue }
            let changes = item["changes"] as? [[String: Any]] ?? []
            var listed: [String] = []
            for change in changes {
                if let path = change["path"] as? String, !path.isEmpty, !listed.contains(path) {
                    listed.append(path)
                }
                if let movePath = (change["kind"] as? [String: Any])?["move_path"] as? String,
                    !movePath.isEmpty, !listed.contains(movePath)
                {
                    listed.append(movePath)
                }
            }
            paths["\(thread) \(id)"] = listed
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

    private static func payload(
        _ choice: Choice, for message: [String: Any], changed: [String: [String]]
    ) -> Payload? {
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
            case .accept: return .result(["decision": "accept"])
            case .decline:
                guard offered.contains(where: { $0 as? String == "decline" }) else { return nil }
                return .result(["decision": "decline"])
            case .cancel: return .result(["decision": "cancel"])
            case .acceptForSession:
                guard offered.contains(where: { $0 as? String == "acceptForSession" }) else { return nil }
                return .result(["decision": "acceptForSession"])
            case .acceptAlways:
                let rules = offered.compactMap { $0 as? [String: Any] }.filter { $0[amendment] != nil }
                guard rules.count == 1, let rule = rules.first else { return nil }
                return .result(["decision": rule])
            case .option, .other, .note:
                return nil
            }
        case (.edit(let destinations), _):
            guard method == editMethod, let thread = params["threadId"] as? String,
                let item = params["itemId"] as? String, let paths = changed["\(thread) \(item)"],
                isShown(paths, as: destinations)
            else { return nil }
            switch choice.reply {
            case .accept: return .result(["decision": "accept"])
            case .acceptForSession: return .result(["decision": "acceptForSession"])
            case .decline: return .result(["decision": "decline"])
            case .cancel: return .result(["decision": "cancel"])
            case .acceptAlways, .option, .other, .note: return nil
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
            case .other:
                guard question["isOther"] as? Bool == true else { return nil }
                answers = [otherLabel]
            case .note(let note):
                guard question["isOther"] as? Bool == true else { return nil }
                answers = [otherLabel, "user_note: \(note)"]
            case .cancel:
                guard let threadID = params["threadId"] as? String, !threadID.isEmpty,
                    let turnID = params["turnId"] as? String, !turnID.isEmpty
                else { return nil }
                return .interrupt(threadID: threadID, turnID: turnID)
            case .accept, .acceptForSession, .acceptAlways, .decline:
                return nil
            }
            return .result(["answers": [id: ["answers": answers]]])
        }
    }

    private static func squeezed(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace })
    }

    package static func text(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    package static func response(_ id: Int, from inbox: Inbox, within wait: Duration) async throws -> [String: Any] {
        let deadline = ContinuousClock.now + wait
        while let message = await next(from: inbox, until: deadline) {
            guard message["method"] == nil, message["id"] as? Int == id else { continue }
            guard message["error"] == nil else { break }
            return message
        }
        throw CancellationError()
    }

    package static func next(from inbox: Inbox, until deadline: ContinuousClock.Instant) async -> [String: Any]? {
        while true {
            if ContinuousClock.now >= deadline { return nil }
            if let line = await inbox.pop() {
                return (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
            }
            if await inbox.ended { return nil }
            guard (try? await Task.sleep(for: .milliseconds(10))) != nil else { return nil }
        }
    }

    package actor Inbox {
        package init() {}

        private var lines: [String] = []
        package private(set) var ended = false

        package func push(_ line: String) {
            lines.append(line)
        }

        package func end() {
            ended = true
        }

        package func pop() -> String? {
            lines.isEmpty ? nil : lines.removeFirst()
        }
    }
}
