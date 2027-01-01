import Foundation
import HeelerCore

package enum CodexRequest {
    private static let flags: Set<String> = ["waitingOnApproval", "waitingOnUserInput"]
    private static let resolvedMethod = "serverRequest/resolved"
    private static let loadedLimit = 16

    package static func open(
        thread: String?, over socket: any HostWebSocket, wait: Duration = .seconds(5),
        settle: Duration = .milliseconds(500)
    ) async throws -> [AgentRequest.Open] {
        let inbox = CodexAnswer.Inbox()
        let reader = Task {
            do {
                while !Task.isCancelled { await inbox.push(try await socket.receive()) }
            } catch {
                await inbox.end()
            }
        }
        let result: Result<[AgentRequest.Open], any Error>
        do {
            result = .success(try await converse(thread: thread, socket: socket, inbox: inbox, wait: wait, settle: settle))
        } catch {
            result = .failure(error)
        }
        reader.cancel()
        await socket.close()
        return try result.get()
    }

    private static func converse(
        thread named: String?, socket: any HostWebSocket, inbox: CodexAnswer.Inbox, wait: Duration, settle: Duration
    ) async throws -> [AgentRequest.Open] {
        try await socket.send(
            CodexAnswer.text([
                "id": 1, "method": "initialize",
                "params": [
                    "clientInfo": ["name": "heeler", "title": "Heeler", "version": "1"],
                    "capabilities": ["experimentalApi": true],
                ],
            ]))
        _ = try await CodexAnswer.response(1, from: inbox, within: wait)
        try await socket.send(CodexAnswer.text(["method": "initialized"]))
        guard let thread = try await waitingThread(named, socket: socket, inbox: inbox, wait: wait) else { return [] }
        try await socket.send(
            CodexAnswer.text([
                "id": 3, "method": "thread/resume",
                "params": [
                    "threadId": thread, "excludeTurns": true,
                    "initialTurnsPage": ["limit": 1, "sortDirection": "desc", "itemsView": "full"],
                ],
            ]))
        var requests: [[String: Any]] = []
        var resolved: Set<String> = []
        var changed: [String: [String]] = [:]
        let resumeDeadline = ContinuousClock.now + wait
        var settleDeadline: ContinuousClock.Instant?
        while true {
            guard let message = await CodexAnswer.next(from: inbox, until: settleDeadline ?? resumeDeadline) else {
                guard settleDeadline != nil else { throw CancellationError() }
                break
            }
            if message["method"] == nil {
                guard message["id"] as? Int == 3 else { continue }
                guard message["error"] == nil else { return [] }
                changed = CodexAnswer.changedPaths(in: message, thread: thread)
                settleDeadline = ContinuousClock.now + settle
            } else if message["method"] as? String == resolvedMethod {
                if let id = (message["params"] as? [String: Any])?["requestId"] { resolved.insert(String(describing: id)) }
            } else if message["id"] != nil {
                requests.append(message)
            }
        }
        return requests.compactMap { request in
            guard let id = request["id"].map({ String(describing: $0) }), !resolved.contains(id),
                let params = request["params"] as? [String: Any]
            else { return nil }
            if let other = params["threadId"] as? String, other != thread { return nil }
            var body: [String: Any] = ["thread": thread, "request": request]
            if let item = params["itemId"] as? String, let paths = changed["\(thread) \(item)"] { body["paths"] = paths }
            return AgentRequest.Open(name: "\(thread)#\(id)", input: Data(CodexAnswer.text(body).utf8))
        }
    }

    private static func isWaiting(
        _ thread: String, socket: any HostWebSocket, inbox: CodexAnswer.Inbox, id: Int, wait: Duration
    ) async throws -> Bool? {
        try await socket.send(
            CodexAnswer.text(["id": id, "method": "thread/read", "params": ["threadId": thread, "includeTurns": false]]))
        guard let read = try await reply(id, from: inbox, within: wait) else { return nil }
        return isWaiting(read["result"] as? [String: Any])
    }

    private static func waitingThread(
        _ named: String?, socket: any HostWebSocket, inbox: CodexAnswer.Inbox, wait: Duration
    ) async throws -> String? {
        if let named {
            return try await isWaiting(named, socket: socket, inbox: inbox, id: 2, wait: wait) == true ? named : nil
        }
        try await socket.send(CodexAnswer.text(["id": 2, "method": "thread/loaded/list", "params": [String: Any]()]))
        guard let listed = try await reply(2, from: inbox, within: wait),
            let page = listed["result"] as? [String: Any], page["nextCursor"] as? String == nil,
            let loaded = page["data"] as? [String], loaded.count <= loadedLimit
        else { return nil }
        var waiting: [String] = []
        for (index, thread) in loaded.enumerated() {
            guard let waits = try await isWaiting(thread, socket: socket, inbox: inbox, id: 10 + index, wait: wait)
            else { return nil }
            if waits { waiting.append(thread) }
        }
        return waiting.count == 1 ? waiting.first : nil
    }

    private static func isWaiting(_ result: [String: Any]?) -> Bool {
        let status = (result?["thread"] as? [String: Any])?["status"] as? [String: Any]
        guard status?["type"] as? String == "active" else { return false }
        return (status?["activeFlags"] as? [String] ?? []).contains(where: flags.contains)
    }

    private static func reply(_ id: Int, from inbox: CodexAnswer.Inbox, within wait: Duration) async throws
        -> [String: Any]?
    {
        let deadline = ContinuousClock.now + wait
        while let message = await CodexAnswer.next(from: inbox, until: deadline) {
            guard message["method"] == nil, message["id"] as? Int == id else { continue }
            return message["error"] == nil ? message : nil
        }
        throw CancellationError()
    }
}
