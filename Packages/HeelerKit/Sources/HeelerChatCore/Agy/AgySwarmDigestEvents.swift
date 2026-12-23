import Foundation
import HeelerCore
import HeelerExtensionCore

struct AgySwarmDigestEvents: Sendable {
    private static let maximumUserText = 2_000
    private static let maximumReplyText = 4_000

    private enum Content: Sendable {
        case user(String)
        case reply(String)
        case plan(AgySwarmCoordinatorDigest.Plan)
        case addition(member: String, isFork: Bool)
        case kill(member: String)
        case restart
    }

    private struct Event: Sendable {
        var step: Int
        var result: Int?
        var date: Date?
        var content: Content
    }

    private var events: [Event] = []
    private var outcomes: [Int: AgyStep.Status] = [:]
    private var earliestStep: Int?
    private var awaitedResults: Set<Int>?
    private(set) var value = AgySwarmCoordinatorDigest()
    private(set) var kills: [AgySwarmMemberDigest.Kill] = []

    mutating func append(_ steps: [AgyStep]) {
        guard !steps.isEmpty else { return }
        for step in steps { take(step) }
        publish()
    }

    mutating func prepend(_ steps: [AgyStep]) {
        var older = AgySwarmDigestEvents()
        for step in steps { older.take(step) }
        if let earliestStep { older.drop(from: earliestStep) }
        guard !older.events.isEmpty || !older.outcomes.isEmpty || older.earliestStep != nil else { return }
        events = older.events + events
        outcomes.merge(older.outcomes) { newer, _ in newer }
        earliestStep = [earliestStep, older.earliestStep].compactMap { $0 }.min()
        publish()
    }

    private mutating func drop(from step: Int) {
        while let last = events.last, last.step >= step { events.removeLast() }
        if outcomes.keys.contains(where: { $0 >= step }) {
            outcomes = outcomes.filter { $0.key < step }
        }
    }

    private mutating func take(_ step: AgyStep) {
        guard let index = step.stepIndex else { return }
        if step.rewindsEarlierSteps {
            drop(from: index)
            earliestStep = min(earliestStep ?? index, index)
        }
        switch step.kind {
        case .userInput:
            guard let text = step.request?.text, !text.isEmpty else { return }
            events.append(
                Event(step: index, date: step.createdAt, content: .user(String(text.prefix(Self.maximumUserText)))))
        case .plannerResponse:
            awaitedResults = []
            guard !step.calls.isEmpty else {
                let text = step.content?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !text.isEmpty, !step.isPlannerError else { return }
                events.append(
                    Event(
                        step: index, date: step.createdAt,
                        content: .reply(String(text.prefix(Self.maximumReplyText)))))
                return
            }
            for (position, call) in step.calls.enumerated() {
                guard let content = Self.content(of: call, step: step, index: index) else { continue }
                let result = index + position + 1
                awaitedResults?.insert(result)
                events.append(Event(step: index, result: result, date: step.createdAt, content: content))
            }
        case .toolResult:
            if awaitedResults?.contains(index) ?? true { outcomes[index] = step.status }
        case .systemMessage:
            guard step.systemMessageText?.hasPrefix(AgyTranscriptReducer.restartNotice) == true else { return }
            events.append(Event(step: index, date: step.createdAt, content: .restart))
        case .checkpoint, .errorMessage, .ephemeral, .unknown:
            break
        }
    }

    private static func content(of call: AgyStep.Call, step: AgyStep, index: Int) -> Content? {
        if call.name == "swarm" {
            guard let member = text(call.args?["name"]) else { return nil }
            switch text(call.args?["action"]) {
            case "add": return .addition(member: member, isFork: text(call.args?["fork"]) != nil)
            case "kill": return .kill(member: member)
            default: return nil
            }
        }
        guard let path = text(call.args?["Path"]) ?? text(call.args?["TargetFile"]),
            path.hasSuffix("swarm/plan.json"),
            let body = text(call.args?["Content"]) ?? text(call.args?["CodeContent"])
        else { return nil }
        return plan(in: body, step: index, date: step.createdAt).map(Content.plan)
    }

    private static func text(_ value: JSONValue?) -> String? {
        guard let text = value?.stringValue, !text.isEmpty else { return nil }
        return text
    }

    static func plan(in body: String, step: Int, date: Date?) -> AgySwarmCoordinatorDigest.Plan? {
        let data = Data(body.utf8)
        let decoder = JSONDecoder()
        let whole = try? decoder.decode(JSONValue.self, from: data)
        let repaired = whole == nil ? CodexJSONPrefix.repaired(data) : nil
        guard let root = whole ?? repaired.flatMap({ try? decoder.decode(JSONValue.self, from: $0) }),
            case .object = root
        else { return nil }
        var titles: [String: String] = [:]
        if case .object(let tasks)? = root["tasks"] {
            for (member, value) in tasks {
                guard let title = line(value) else { continue }
                titles[member] = title
            }
        }
        var threads: [AgySwarmCoordinatorDigest.Plan.Thread] = []
        if case .array(let items)? = root["threads"] {
            for item in items {
                guard let title = line(item["title"]), case .array(let members)? = item["tasks"] else { continue }
                threads.append(.init(title: title, members: members.compactMap(\.stringValue)))
            }
        }
        let goal = line(root["goal"]?["title"])
        guard goal != nil || !titles.isEmpty || !threads.isEmpty else { return nil }
        return AgySwarmCoordinatorDigest.Plan(
            step: step, date: date, goalTitle: goal, titles: titles, threads: threads)
    }

    private static func line(_ value: JSONValue?) -> String? {
        guard let text = value?.stringValue else { return nil }
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.isEmpty ? nil : line
    }

    private mutating func publish() {
        var next = AgySwarmCoordinatorDigest()
        var stopped: [AgySwarmMemberDigest.Kill] = []
        for event in events {
            if let result = event.result, outcomes[result] != .done { continue }
            switch event.content {
            case .user(let text):
                next.userMessages.append(.init(step: event.step, date: event.date, text: text))
            case .reply(let text):
                next.replies.append(.init(step: event.step, date: event.date, text: text))
            case .plan(let plan):
                next.plans.append(plan)
            case .addition(let member, let isFork):
                next.additions.append(.init(step: event.step, date: event.date, member: member, isFork: isFork))
            case .kill(let member):
                stopped.append(.init(member: member, date: event.date))
            case .restart:
                if let date = event.date { next.restarts.append(date) }
            }
        }
        value = next
        kills = stopped
    }
}
