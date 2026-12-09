import Foundation
import HeelerCore

package enum DroidTaskPanel {
    package struct Process: Equatable {
        package var pid: String
        package var command: String

        package init(pid: String, command: String) {
            self.pid = pid
            self.command = command
        }
    }

    package enum ListEntry: Equatable {
        case process(Process)
        case truncated(String)

        package func mayIdentify(_ item: ChatBackgroundWorkItem) -> Bool {
            switch self {
            case .process(let process): return DroidTaskPanel.matches(process, item: item)
            case .truncated(let prefix):
                guard let pid = item.taskID, let first = item.title.first else { return false }
                return [item.title, first.uppercased() + item.title.dropFirst()].contains {
                    "bash: \($0) (pid: \(pid))".hasPrefix(prefix)
                }
            }
        }
    }

    package enum Page: Equatable {
        case list([ListEntry], selection: Int)
        case detail(Process, output: String)
    }

    package static func read(_ screen: ANSIScreen) -> Page? {
        let lines = screen.rows.map(\.trimmedText)
        guard let footer = lines.lastIndex(where: { !$0.isEmpty }), footer > 1 else { return nil }
        let hint = footer - 1
        if lines[hint] == "[enter] details | [esc] back" {
            var processes: [ListEntry] = []
            var focus: Int?
            var index = hint
            while index > 0 {
                index -= 1
                var row = lines[index]
                let selected = row.hasPrefix("> ")
                if selected { row = String(row.dropFirst(2)) }
                let entry: ListEntry
                if let process = process(row) { entry = .process(process) }
                else if row.hasPrefix("bash: "), row.hasSuffix("...") {
                    entry = .truncated(String(row.dropLast(3)))
                } else { break }
                if selected {
                    guard focus == nil else { return nil }
                    focus = processes.count
                }
                processes.append(entry)
            }
            guard let focus else { return nil }
            return .list(processes.reversed(), selection: processes.count - 1 - focus)
        }
        guard lines[hint] == "[K] Kill [Esc] Back",
              let border = lines[..<hint].lastIndex(where: { $0.hasPrefix("╰──") && $0.hasSuffix("─╯") }),
              border + 2 < hint, let selected = process(lines[border + 1]),
              let started = lines[(border + 2)..<hint].firstIndex(where: { !$0.isEmpty }), lines[started].hasPrefix("Started: "),
              let output = lines[(started + 1)..<hint].firstIndex(of: "--- Latest output ---") else { return nil }
        return .detail(selected, output: lines[(output + 1)..<hint].joined(separator: "\n").trimmingCharacters(in: .newlines))
    }

    private static func process(_ line: String) -> Process? {
        guard let match = line.wholeMatch(of: /bash: (.+) \(pid: ([1-9][0-9]*)\)/) else { return nil }
        return .init(pid: String(match.2), command: String(match.1))
    }

    package static func matches(_ process: Process, item: ChatBackgroundWorkItem) -> Bool {
        guard item.kind == .command, item.taskID == process.pid, let first = item.title.first else { return false }
        return process.command == item.title || process.command == first.uppercased() + item.title.dropFirst()
    }
}

package extension ChatBackgroundWorkItem {
    var allowsDroidTaskPanel: Bool {
        kind == .command && taskID?.isEmpty == false && droidScriptCallID == nil
    }
}
