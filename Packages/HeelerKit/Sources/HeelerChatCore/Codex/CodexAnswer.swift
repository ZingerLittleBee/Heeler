import Foundation
import HeelerCore

package enum CodexAnswer {
    package enum Choice: Equatable, Sendable {
        case answers([[String]])
        case accept
        case cancel
    }

    package enum Outcome: Equatable, Sendable {
        case delivered
        case absent
        case unknown
    }

    private static let otherLabel = "None of the above"
    private static let commandMethod = "item/commandExecution/requestApproval"
    private static let fileMethod = "item/fileChange/requestApproval"
    private static let questionMethod = "item/tool/requestUserInput"

    package static func choice(
        _ action: DialogAction, on dialog: BlockedDialog, request: ChatPendingRequest
    ) -> Choice? {
        switch dialog.kind {
        case .codexQuestion:
            guard request.questions.count == 1 else { return nil }
            switch action {
            case .choose(let ordinal):
                guard let option = dialog.option(ordinal), option.role == .answer,
                    let labels = request.questions.first?.options.map(\.label), labels.indices.contains(ordinal - 1)
                else { return nil }
                return .answers([[labels[ordinal - 1]]])
            case .respond(let ordinal, let text):
                guard dialog.option(ordinal)?.role == .otherText else { return nil }
                return answers(for: request, [.text(text)])
            default:
                return nil
            }
        case .codexExec, .codexPatch:
            guard case .choose(let ordinal) = action else { return nil }
            switch dialog.option(ordinal)?.role {
            case .approve: return .accept
            case .decline: return .cancel
            default: return nil
            }
        default:
            return nil
        }
    }

    package static func answers(for request: ChatPendingRequest, _ answers: [QuestionFormAnswer]) -> Choice? {
        guard !request.questions.isEmpty, answers.count == request.questions.count else { return nil }
        var values: [[String]] = []
        for (question, answer) in zip(request.questions, answers) {
            switch answer {
            case .option(let index):
                guard question.options.indices.contains(index) else { return nil }
                values.append([question.options[index].label])
            case .text(let text):
                let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !note.isEmpty else { return nil }
                values.append([otherLabel, "user_note: \(note)"])
            case .options, .skipped:
                return nil
            }
        }
        return .answers(values)
    }

    package static func deliver(
        _ choice: Choice, callID: String, over socket: any HostWebSocket,
        wait: Duration = .seconds(5), settle: Duration = .seconds(1)
    ) async -> Outcome {
        let outcome = await converse(choice, callID: callID, socket: socket, wait: wait, settle: settle)
        await socket.close()
        return outcome
    }

    private static func converse(
        _ choice: Choice, callID: String, socket: any HostWebSocket, wait: Duration, settle: Duration
    ) async -> Outcome {
        let requestID: Any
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
            _ = try await response(1, on: socket, within: wait)
            try await socket.send(text(["method": "initialized"]))
            try await socket.send(text(["id": 2, "method": "thread/loaded/list", "params": [String: Any]()]))
            let loaded = try await response(2, on: socket, within: wait)
            let threads = (loaded["result"] as? [String: Any])?["data"] as? [String] ?? []
            guard !threads.isEmpty else { return .absent }
            for (index, thread) in threads.enumerated() {
                try await socket.send(
                    text(["id": 3 + index, "method": "thread/resume", "params": ["threadId": thread, "excludeTurns": true]]))
            }
            var unanswered = Set(3..<3 + threads.count)
            var found: [String: Any]?
            while found == nil {
                let message = try await next(on: socket, within: unanswered.isEmpty ? settle : wait)
                if message["method"] == nil, let id = message["id"] as? Int {
                    unanswered.remove(id)
                } else if message["id"] != nil, (message["params"] as? [String: Any])?["itemId"] as? String == callID {
                    found = message
                }
            }
            guard let found, let id = found["id"], let result = result(choice, for: found) else { return .absent }
            requestID = id
            reply = text(["id": id, "result": result])
        } catch {
            return .absent
        }
        do {
            try await socket.send(reply)
            while true {
                let message = try await next(on: socket, within: wait)
                guard message["method"] as? String == "serverRequest/resolved",
                    let resolved = (message["params"] as? [String: Any])?["requestId"]
                else { continue }
                if String(describing: resolved) == String(describing: requestID) { return .delivered }
            }
        } catch {
            return .unknown
        }
    }

    private static func result(_ choice: Choice, for message: [String: Any]) -> [String: Any]? {
        let method = message["method"] as? String
        switch choice {
        case .accept, .cancel:
            guard method == commandMethod || method == fileMethod else { return nil }
            return ["decision": choice == .accept ? "accept" : "cancel"]
        case .answers(let values):
            guard method == questionMethod,
                let questions = (message["params"] as? [String: Any])?["questions"] as? [[String: Any]],
                questions.count == values.count
            else { return nil }
            let ids = questions.compactMap { $0["id"] as? String }
            guard ids.count == values.count else { return nil }
            return [
                "answers": Dictionary(
                    zip(ids, values.map { ["answers": $0] }), uniquingKeysWith: { first, _ in first })
            ]
        }
    }

    private static func text(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    private static func response(
        _ id: Int, on socket: any HostWebSocket, within wait: Duration
    ) async throws -> [String: Any] {
        while true {
            let message = try await next(on: socket, within: wait)
            guard message["method"] == nil, message["id"] as? Int == id else { continue }
            guard message["error"] == nil else { throw CancellationError() }
            return message
        }
    }

    private static func next(on socket: any HostWebSocket, within wait: Duration) async throws -> [String: Any] {
        let line = try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { try await socket.receive() }
            group.addTask {
                try await Task.sleep(for: wait)
                throw CancellationError()
            }
            defer { group.cancelAll() }
            return try await group.next() ?? ""
        }
        return (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] ?? [:]
    }
}
