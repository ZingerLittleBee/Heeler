import Foundation
import HeelerCore

package struct ChatSubagentPresentation: Sendable {
    package let activity: ChatSubagentActivity

    package init(activity: ChatSubagentActivity) {
        self.activity = activity
    }

    package var name: String {
        activity.agentPath?.split(separator: "/").last.map(String.init) ?? String(localized: "Unnamed subagent")
    }

    package var status: String { Self.label(for: activity.events.last ?? "unknown") }
    package var eventCount: String {
        activity.events.count == 1
            ? String(localized: "1 event") : String(localized: "\(activity.events.count) events")
    }

    package var copyText: String {
        ([String(localized: "Subagent: \(name)"), activity.agentPath].compactMap { $0 }
            + history.map(\.label)).joined(separator: "\n")
    }

    package struct EventRun: Identifiable, Sendable {
        package let id: Int
        package let kind: String
        package var count: Int

        package init(id: Int, kind: String, count: Int) {
            self.id = id
            self.kind = kind
            self.count = count
        }

        package var label: String {
            let label = ChatSubagentPresentation.label(for: kind)
            return count == 1 ? label : "\(label) ×\(count)"
        }
    }

    package var history: [EventRun] {
        var runs: [EventRun] = []
        for (index, kind) in activity.events.enumerated() {
            if runs.last?.kind == kind {
                runs[runs.count - 1].count += 1
            } else {
                runs.append(EventRun(id: index, kind: kind, count: 1))
            }
        }
        return runs
    }

    package static func label(for kind: String) -> String {
        switch kind {
        case "started": String(localized: "Started")
        case "interacted": String(localized: "Message exchanged")
        case "completed": String(localized: "Completed")
        case "interrupted": String(localized: "Interrupted")
        default: String(localized: "Activity recorded")
        }
    }

    package static func symbol(for kind: String) -> String {
        switch kind {
        case "started": "play.circle"
        case "interacted": "bubble.left.and.bubble.right"
        case "completed": "checkmark.circle"
        case "interrupted": "pause.circle"
        default: "ellipsis.circle"
        }
    }
}
