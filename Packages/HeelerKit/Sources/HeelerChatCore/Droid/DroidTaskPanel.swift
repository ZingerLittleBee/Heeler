import Foundation
import HeelerCore

package enum DroidTaskPanel {
    package struct Process: Equatable {
        package var pid: String
        package var command: String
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
                    let row = "\($0) (pid: \(pid))"
                    return row.hasPrefix(prefix) || "bash: \(row)".hasPrefix(prefix)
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
            let bottom = lines[hint - 1]
            let named = bottom.hasPrefix("bash: ") || bottom.hasPrefix("> bash: ")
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
                else if row.hasPrefix("bash: ") || !named, row.hasSuffix("...") {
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
        guard lines[hint] == "[K] Kill [Esc] Back" else { return nil }
        let title: Int
        if let border = lines[..<hint].lastIndex(where: { $0.hasPrefix("╰──") && $0.hasSuffix("─╯") }),
           process(lines[border + 1]) != nil {
            title = border + 1
        } else if let output = lines[..<hint].lastIndex(of: latestOutput),
                  let started = lines[..<output].lastIndex(where: { $0.hasPrefix("Started: ") }), started > 0 {
            title = started - 1
        } else { return nil }
        guard let selected = process(lines[title]),
              let started = lines[(title + 1)..<hint].firstIndex(where: { !$0.isEmpty }), lines[started].hasPrefix("Started: "),
              let output = lines[(started + 1)..<hint].firstIndex(of: latestOutput) else { return nil }
        return .detail(selected, output: lines[(output + 1)..<hint].joined(separator: "\n").trimmingCharacters(in: .newlines))
    }

    private static let latestOutput = "--- Latest output ---"

    package static func isProcessCount(_ line: String) -> Bool {
        line.wholeMatch(of: /\([1-9][0-9]*\) process(?:es)? running \(press ↓ to view\)/) != nil
    }

    private static func process(_ line: String) -> Process? {
        guard let match = line.wholeMatch(of: /(?:bash: )?(.+) \(pid: ([1-9][0-9]*)\)/) else { return nil }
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
