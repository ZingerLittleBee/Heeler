import Foundation
import HeelerTransport

package enum TerminalForegroundCommand {
    private static let maximumLength = 160

    private static let interpreters: Set<String> = [
        "node", "nodejs", "bun", "deno", "python", "python3", "ruby", "perl", "php",
    ]

    package static func text(arguments: [String], name: String) -> String? {
        command(HerdrCoreAgentRule.program(arguments: arguments, name: name), arguments: arguments, name: name)
    }

    package static func text(of record: HerdrCoreTerminalRecord) -> String? {
        guard !record.hasFinished, !record.isRestarting else { return nil }
        let arguments = record.foreground?.argv ?? record.argv
        let name = record.foreground?.name ?? ""
        return command(HerdrCoreAgentRule.program(of: record), arguments: arguments, name: name)
    }

    package static func text(of details: RexTerminalDetails) -> String? {
        guard !details.awaitsForeground, let name = details.program else { return nil }
        return text(arguments: RexAgentRule.arguments(of: details), name: name)
    }

    private static func command(
        _ program: HerdrCoreAgentRule.Program, arguments: [String], name: String
    ) -> String? {
        guard case .other(let program, _) = program, !HerdrCoreAgentRule.isShell(program), program != "login"
        else { return nil }
        var words = (arguments.isEmpty ? [name] : arguments).map(oneLine).filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        words[0] = lastPathComponent(words[0])
        let executable = words[0].lowercased()
        if words.count > 1, interpreters.contains(executable) || executable.hasPrefix("python"),
            !words[1].hasPrefix("-")
        {
            words[0] = executable
            words[1] = lastPathComponent(words[1])
        }
        let text = words.joined(separator: " ")
        return text.count > maximumLength ? String(text.prefix(maximumLength)) : text
    }

    private static func lastPathComponent(_ word: String) -> String {
        guard word.contains("/") || word.contains("\\") else { return word }
        let last = word.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? word
        return String(last.drop { $0 == "-" })
    }

    private static func oneLine(_ word: String) -> String {
        let characters = word.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) ? " " : Character($0)
        }
        return String(characters).split(separator: " ").joined(separator: " ")
    }
}
