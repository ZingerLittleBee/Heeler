import Foundation
import HeelerCore
import HeelerExtensionCore

package enum AgyRequestRead {
    package static let dialect = AgentRequest.Dialect(
        program: .agy, listOpenScript: listOpenScript, listScript: { listScript(processIDs: $0) },
        isOff: { isOff(stdout: $0) }, openProcessIDs: { openProcessIDs(stdout: $0) },
        waiting: { waiting(stdout: $0) }, card: { AgyRequestCard.built(from: $0) },
        isUnreadable: { isUnreadable(stdout: $0) },
        isAsked: { open, conversation in
            guard let conversation, let described = AgyRequestRead.line(of: open) else { return false }
            return described.cascade == conversation
        })

    package static let openMarker = "HEELER_AGY_OPEN"
    package static let requestMarker = "HEELER_AGY_REQUEST"
    package static let unreadMarker = "HEELER_AGY_UNREAD"
    private static let absentMarker = "HEELER_AGY_ABSENT"

    package static let listOpenScript = AgyAnswer.script(
        running: AgyMemberApproval.common + "\n\n" + servers + "\n\n" + openBody, request: [:])

    package static func listScript(processIDs: [Int]) -> Data {
        AgyAnswer.script(
            running: AgyMemberApproval.common + "\n\n" + AgyMemberApproval.describing + "\n\n" + servers + "\n\n"
                + requestBody,
            request: ["pids": processIDs])
    }

    package static func isOff(stdout: String) -> Bool {
        stdout.split(whereSeparator: \.isNewline).contains { $0 == absentMarker }
    }

    package static func isUnreadable(stdout: String) -> Bool {
        stdout.split(whereSeparator: \.isNewline).contains { $0 == unreadMarker }
    }

    package static func openProcessIDs(stdout: String) -> Set<Int> {
        Set(
            stdout.split(whereSeparator: \.isNewline).compactMap { line -> Int? in
                let words = line.split(separator: " ")
                guard words.count == 2, words[0] == openMarker else { return nil }
                return Int(words[1])
            })
    }

    package static func waiting(stdout: String) -> [AgentRequest.Open] {
        let lines = stdout.split(separator: "\n", omittingEmptySubsequences: true)
        return lines.indices.compactMap { index in
            let words = lines[index].split(separator: " ")
            guard words.count == 2, words[0] == requestMarker, lines.index(after: index) < lines.endIndex else { return nil }
            return AgentRequest.Open(name: String(words[1]), input: Data(lines[lines.index(after: index)].utf8))
        }
    }

    package struct Line: Decodable, Equatable, Sendable {
        package struct Question: Decodable, Equatable, Sendable {
            package let question: String
            package let options: [String]
            package let multi: Bool
        }

        package let cascade: String
        package let trajectory: String
        package let step: Int
        package let kind: String
        package let tool: String
        package let action: String
        package let target: String
        package let mark: String
        package let isCut: Bool
        package let exists: Bool?
        package let arguments: JSONValue?
        package let argumentsAreCut: Bool
        package let questions: [Question]?
    }

    package static func line(of open: AgentRequest.Open) -> Line? {
        try? JSONDecoder().decode(Line.self, from: open.input)
    }

    private static let servers = #"""
        def alive(pid):
            try:
                os.kill(pid, 0)
            except Exception:
                return False
            return True

        def files():
            folder = os.path.expanduser("~/.gemini/antigravity-cli/daemon")
            try:
                names = sorted(os.listdir(folder))
            except Exception:
                return folder, []
            return folder, [name for name in names if name.startswith("cli_") and name.endswith(".json")]

        def servers(wanted):
            folder, names = files()
            found = []
            for name in names:
                try:
                    with open(os.path.join(folder, name)) as handle:
                        daemon = json.load(handle)
                except Exception:
                    continue
                pid = daemon.get("pid") if isinstance(daemon, dict) else None
                if type(pid) is int and (wanted is None or pid in wanted) and alive(pid):
                    found.append(daemon)
            return found

        def waiting(daemon):
            found = []
            complete = True
            try:
                listed = summaries(daemon)
            except ConnectionRefusedError:
                return found, complete
            except urllib.error.URLError as error:
                if isinstance(error.reason, ConnectionRefusedError):
                    return found, complete
                raise
            for cascade, summary in listed.items():
                if not isinstance(summary, dict) or summary.get("killed"):
                    continue
                count = int(summary.get("stepCount") or 0)
                if count <= 0:
                    continue
                if time.monotonic() - started > 4:
                    complete = False
                    continue
                offset = max(0, count - 10)
                try:
                    recent = steps(daemon, cascade, offset)
                except Exception:
                    complete = False
                    continue
                for index, step in enumerate(recent):
                    wants = asked(step) if step.get("status") == WAITING else None
                    if wants:
                        found.append((cascade, str(summary.get("trajectoryId") or ""), offset + index, step, wants))
            return found, complete
        """#

    private static let openBody = #"""
        unread = False
        if not files()[1]:
            print("HEELER_AGY_ABSENT")
        for daemon in servers(None):
            try:
                found, complete = waiting(daemon)
            except Exception:
                unread = True
                continue
            unread = unread or not complete
            if found:
                print("HEELER_AGY_OPEN %d" % daemon["pid"])
        if unread:
            print("HEELER_AGY_UNREAD")
        """#

    private static let requestBody = #"""
        def questions(step, wants):
            if wants[0] != "question":
                return None
            asking = rows(table(table(step.get("requestedInteraction")).get("askQuestion")).get("questions"))
            try:
                given = rows(table(json.loads(table(table(step.get("metadata")).get("toolCall")).get("argumentsJson") or "{}")).get("questions"))
            except Exception:
                return None
            if not given or len(given) != len(asking):
                return None
            found = []
            for one, other in zip(given, asking):
                one, other = table(one), table(other)
                labels = [label for label in rows(one.get("options")) if isinstance(label, str)]
                named = rows(other.get("options"))
                if not isinstance(one.get("question"), str) or one.get("question") != other.get("question"):
                    return None
                if not labels or len(labels) != len(rows(one.get("options"))) or len(labels) != len(named):
                    return None
                for label, option in zip(labels, named):
                    shown = table(option).get("label")
                    if isinstance(shown, str) and shown != label:
                        return None
                found.append({"question": one["question"], "options": labels[:50], "multi": one.get("is_multi_select") is True})
            return found

        try:
            wanted = json.loads(base64.b64decode(os.environ["HEELER_AGY_REQUEST"]))
            wanting = set(wanted["pids"])
        except Exception:
            wanting = set()
        unread = False
        if not files()[1]:
            print("HEELER_AGY_ABSENT")
        for daemon in servers(wanting):
            try:
                found, complete = waiting(daemon)
            except Exception:
                unread = True
                continue
            unread = unread or not complete
            for cascade, trajectory, index, step, wants in found:
                line = described(cascade, trajectory, index, step, wants)
                line["questions"] = questions(step, wants)
                print("HEELER_AGY_REQUEST %s.%d.%s" % (cascade, index, line["mark"][:8]))
                print(json.dumps(line))
        if unread:
            print("HEELER_AGY_UNREAD")
        """#
}
