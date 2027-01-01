import Foundation
import HeelerCore
import HeelerExtensionCore

package enum AgyMemberApproval {
    package struct ID: Hashable, Sendable {
        package let cascadeID: String
        package let trajectoryID: String
        package let stepIndex: Int

        package init(cascadeID: String, trajectoryID: String, stepIndex: Int) {
            self.cascadeID = cascadeID
            self.trajectoryID = trajectoryID
            self.stepIndex = stepIndex
        }
    }

    package enum Subject: Equatable, Sendable {
        case command(String)
        case editFile(String)
        case createFile(String)
        case other(tool: String, target: String)
        case question(String)

        package var target: String {
            switch self {
            case .command(let text), .editFile(let text), .createFile(let text), .question(let text): text
            case .other(_, let target): target
            }
        }
    }

    package struct Request: Identifiable, Equatable, Sendable {
        package let id: AgyMemberApproval.ID
        package let subject: Subject
        package let shownTarget: String
        package let changes: [String]
        package let changesAreCut: Bool
        package let changesAreMissing: Bool
        package let mark: String
        package let isPermission: Bool
        package let isCut: Bool

        package init(
            id: AgyMemberApproval.ID, subject: Subject, changes: [String] = [], changesAreCut: Bool = false,
            changesAreMissing: Bool = false, mark: String, isPermission: Bool = true, isCut: Bool = false
        ) {
            self.id = id
            self.subject = subject
            shownTarget = AgyMemberApproval.shown(subject.target)
            self.changes = changes.map { AgyMemberApproval.shown($0) }
            self.changesAreCut = changesAreCut
            self.changesAreMissing = changesAreMissing
            self.mark = mark
            self.isPermission = isPermission
            self.isCut = isCut
        }

        package var isAnswerable: Bool { isPermission && !isCut }
    }

    package struct Waiting: Equatable, Sendable {
        package let request: Request
        package let waited: TimeInterval?

        package init(request: Request, waited: TimeInterval?) {
            self.request = request
            self.waited = waited
        }
    }

    package enum Ending: Equatable, Sendable {
        case expired
        case closed
    }

    package struct Reading: Equatable, Sendable {
        package var waiting: [Waiting]
        package var ended: [ID: Ending]
        package var unread: Set<String>

        package init(waiting: [Waiting] = [], ended: [ID: Ending] = [:], unread: Set<String> = []) {
            self.waiting = waiting
            self.ended = ended
            self.unread = unread
        }
    }

    package enum Report: Equatable, Sendable {
        case reading(Reading)
        case noServer
        case unsupported
    }

    package enum Outcome: Equatable, Sendable {
        case delivered
        case gone
        case notSent
        case unknown
        case unavailable
    }

    package static func readScript(processIDs: [Int], cascades: [String], watching: [ID]) -> Data {
        AgyAnswer.script(
            running: common + "\n\n" + describing + "\n\n" + reader,
            request: [
                "pids": processIDs,
                "cascades": cascades,
                "watching": watching.map { id -> [String: Any] in
                    ["cascade": id.cascadeID, "trajectory": id.trajectoryID, "step": id.stepIndex]
                },
            ])
    }

    package static func report(stdout: String) -> Report? {
        let lines = stdout.split(whereSeparator: \.isNewline)
        for line in lines {
            let parts = line.split(separator: " ")
            guard parts.count == 3, parts[0] == "HEELER_AGY_MEMBERS_READ", parts[2] == "END",
                let data = Data(base64Encoded: String(parts[1])),
                let page = try? JSONDecoder().decode(Page.self, from: data)
            else { continue }
            return .reading(reading(page))
        }
        if lines.contains("HEELER_AGY_MEMBERS_NO_SERVER") { return .noServer }
        if lines.contains("HEELER_AGY_ABSENT") { return .unsupported }
        return nil
    }

    package static func answerScript(processIDs: [Int], request: Request, allow: Bool) -> Data {
        AgyAnswer.script(
            running: common + "\n\n" + answerer,
            request: [
                "pids": processIDs,
                "cascade": request.id.cascadeID,
                "trajectory": request.id.trajectoryID,
                "step": request.id.stepIndex,
                "mark": request.mark,
                "allow": allow,
            ])
    }

    package static func outcome(stdout: String) -> Outcome {
        let lines = stdout.split(whereSeparator: \.isNewline)
        if lines.contains("HEELER_AGY_MEMBERS_DELIVERED") { return .delivered }
        if lines.contains("HEELER_AGY_MEMBERS_GONE") { return .gone }
        if lines.contains("HEELER_AGY_MEMBERS_SENDING") { return .unknown }
        if lines.contains("HEELER_AGY_MEMBERS_NO_SERVER") || lines.contains("HEELER_AGY_ABSENT") { return .unavailable }
        return .notSent
    }

    private struct Page: Decodable {
        struct Waiting: Decodable {
            let cascade: String
            let trajectory: String
            let step: Int
            let kind: String
            let tool: String
            let action: String
            let target: String
            let mark: String
            let isCut: Bool
            let exists: Bool?
            let waited: Double?
            let arguments: JSONValue?
            let argumentsAreCut: Bool
        }

        struct Ended: Decodable {
            let cascade: String
            let trajectory: String
            let step: Int
            let expired: Bool
        }

        let waiting: [Waiting]
        let ended: [Ended]
        let unread: [String]
    }

    private static func reading(_ page: Page) -> Reading {
        var reading = Reading(unread: Set(page.unread))
        for line in page.waiting {
            reading.waiting.append(Waiting(request: request(line), waited: line.waited))
        }
        for line in page.ended {
            let id = ID(cascadeID: line.cascade, trajectoryID: line.trajectory, stepIndex: line.step)
            reading.ended[id] = line.expired ? .expired : .closed
        }
        return reading
    }

    private static func request(_ line: Page.Waiting) -> Request {
        let isPermission = line.kind == "permission"
        let writesFile = isPermission && line.action == "write_file"
        let subject: Subject
        if isPermission, line.action == "command" {
            subject = .command(line.target)
        } else if writesFile {
            let changesFile = AgyToolCall.editTools.contains(line.tool) || line.exists == true
            subject = changesFile ? .editFile(line.target) : .createFile(line.target)
        } else if line.kind == "question" {
            subject = .question(line.target)
        } else {
            subject = .other(tool: line.tool, target: line.target)
        }
        var changes: [String] = []
        var changesAreMissing = writesFile
        if writesFile, let arguments = line.arguments {
            let call = AgyToolCall(
                entryID: ChatEntryID("agy-member"), call: AgyStep.Call(name: line.tool, args: arguments))
            if let files = call.fileChanges(isDone: false) {
                changes = BlockedRequestMatch.agyChangeRows(files)
                changesAreMissing = false
            }
        }
        return Request(
            id: ID(cascadeID: line.cascade, trajectoryID: line.trajectory, stepIndex: line.step),
            subject: subject, changes: changes, changesAreCut: line.argumentsAreCut && !changes.isEmpty,
            changesAreMissing: changesAreMissing, mark: line.mark, isPermission: isPermission, isCut: line.isCut)
    }

    package static func shown(_ text: String) -> String {
        var shown = ""
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            if isReadable(scalar, after: previous) {
                shown.unicodeScalars.append(scalar)
            } else {
                shown += "\\u{" + String(scalar.value, radix: 16, uppercase: true) + "}"
            }
            previous = scalar
        }
        return shown
    }

    private static func isReadable(_ scalar: Unicode.Scalar, after previous: Unicode.Scalar?) -> Bool {
        if scalar == "\n" || scalar == "\t" { return true }
        if scalar.value == 0xFE0F, let previous, !previous.isASCII, previous.properties.isEmoji { return true }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: return false
        default: return !scalar.properties.isDefaultIgnorableCodePoint
        }
    }

    package static let common = #"""
        import calendar, hashlib, re, time

        started = time.monotonic()
        WAITING = "CORTEX_STEP_STATUS_WAITING"
        FAILED = "CORTEX_STEP_STATUS_ERROR"

        def table(value):
            return value if isinstance(value, dict) else {}

        def rows(value):
            return value if isinstance(value, list) else []

        def summaries(daemon):
            return table(call(daemon, "GetAllCascadeTrajectories", {}).get("trajectorySummaries"))

        def steps(daemon, cascade, offset):
            return rows(call(daemon, "GetCascadeTrajectorySteps",
                             {"cascadeId": cascade, "stepOffset": offset}).get("steps"))

        def asked(step):
            wants = table(step.get("requestedInteraction"))
            if not wants:
                return None
            if isinstance(wants.get("permission"), dict):
                resource = table(wants["permission"].get("resource"))
                return ("permission", str(resource.get("action") or ""), str(resource.get("target") or ""))
            if isinstance(wants.get("askQuestion"), dict):
                texts = [str(table(entry).get("question") or "") for entry in rows(wants["askQuestion"].get("questions"))]
                return ("question", "", "\n".join(texts))
            return ("other", "", "")

        def mark(wants, step=None):
            parts = list(wants)
            if step is not None:
                tool = table(table(step.get("metadata")).get("toolCall"))
                parts.append(str(tool.get("name") or ""))
                raw = str(tool.get("argumentsJson") or "")
                try:
                    raw = json.dumps(json.loads(raw), sort_keys=True, separators=(",", ":"))
                except Exception:
                    pass
                parts.append(raw)
            return hashlib.sha256("\n".join(parts).encode("utf-8", "replace")).hexdigest()

        def seconds(stamp):
            found = re.match(r"(\d{4})-(\d\d)-(\d\d)[Tt](\d\d):(\d\d):(\d\d)(\.\d+)?([Zz]|[+-]\d\d:\d\d)?$", str(stamp or ""))
            if not found:
                return None
            value = calendar.timegm(tuple(int(part) for part in found.groups()[:6]) + (0, 0, 0))
            value += float(found.group(7) or 0)
            zone = found.group(8) or "Z"
            if zone not in "Zz":
                shift = (int(zone[1:3]) * 60 + int(zone[4:6])) * 60
                value += -shift if zone[0] == "+" else shift
            return value

        def moves(step):
            entries = rows(table(table(step.get("metadata")).get("internalMetadata")).get("statusTransitions"))
            return [(table(entry).get("updatedStatus"), seconds(table(entry).get("timestamp"))) for entry in entries]

        def waited(step):
            metadata = table(step.get("metadata"))
            since = [moment for status, moment in moves(step) if status == WAITING and moment is not None][-1:]
            since += [seconds(metadata.get("startedAt")), seconds(metadata.get("createdAt"))]
            for moment in since:
                if moment is not None:
                    return max(0.0, time.time() - moment)
            return None

        def expired(step):
            if step.get("status") != FAILED:
                return False
            words = json.dumps(step.get("error") or {}).lower()
            if "permission" in words and "timed out" in words:
                return True
            begun = None
            for status, moment in moves(step):
                if moment is None:
                    continue
                if status == WAITING:
                    begun = moment
                elif begun is not None:
                    return moment - begun >= 59.5
            return False
        """#

    package static let describing = #"""
        def shortened(value, cut):
            if isinstance(value, str):
                lines = value.split("\n")
                if len(lines) > 200 or len(value) > 16000:
                    cut.append(True)
                    return "\n".join(lines[:200])[:16000]
                return value
            if isinstance(value, list):
                if len(value) > 50:
                    cut.append(True)
                return [shortened(entry, cut) for entry in value[:50]]
            if isinstance(value, dict):
                return dict((key, shortened(entry, cut)) for key, entry in value.items())
            return value

        def described(cascade, trajectory, index, step, wants):
            kind, action, target = wants
            tool = table(table(step.get("metadata")).get("toolCall"))
            writes = kind == "permission" and action == "write_file"
            arguments = None
            cut = []
            if writes:
                try:
                    arguments = shortened(table(json.loads(tool.get("argumentsJson") or "{}")), cut)
                except Exception:
                    arguments = None
            return {
                "cascade": cascade, "trajectory": trajectory, "step": index, "kind": kind,
                "tool": str(tool.get("name") or ""), "action": action, "target": target[:32000],
                "isCut": len(target) > 32000, "mark": mark(wants, step), "waited": waited(step),
                "exists": os.path.exists(os.path.expanduser(target)) if writes else None,
                "arguments": arguments, "argumentsAreCut": bool(cut)}
        """#

    private static let reader = #"""
        try:
            wanted = json.loads(base64.b64decode(os.environ["HEELER_AGY_REQUEST"]))
            servers = daemons(wanted["pids"])
        except Exception:
            servers = []
        if not servers:
            done("MEMBERS_NO_SERVER")
        watched = {}
        for entry in wanted["watching"]:
            watched.setdefault(entry["cascade"], []).append(entry)
        names = list(wanted["cascades"])
        names += [cascade for cascade in watched if cascade not in names]
        report = {"waiting": [], "ended": [], "unread": []}
        found = set()
        answered = 0
        for daemon in servers:
            try:
                listed = summaries(daemon)
            except Exception:
                continue
            answered += 1
            for cascade in names:
                summary = listed.get(cascade)
                if not isinstance(summary, dict) or cascade in found:
                    continue
                found.add(cascade)
                expected = watched.get(cascade, [])
                if summary.get("killed") and not expected:
                    continue
                if time.monotonic() - started > 4:
                    report["unread"].append(cascade)
                    continue
                trajectory = str(summary.get("trajectoryId") or "")
                newest = max(0, int(summary.get("stepCount") or 0) - 10)
                offset = min([newest] + [entry["step"] for entry in expected if newest - 120 <= entry["step"]])
                try:
                    recent = steps(daemon, cascade, offset)
                    waiting = []
                    for index, step in enumerate(recent):
                        wants = asked(step) if step.get("status") == WAITING and not summary.get("killed") else None
                        if wants:
                            waiting.append(described(cascade, trajectory, offset + index, step, wants))
                    ended = []
                    for entry in expected:
                        place = entry["step"] - offset
                        same = entry["trajectory"] == trajectory and 0 <= place < len(recent)
                        if same and any(line["step"] == entry["step"] for line in waiting):
                            continue
                        ended.append(dict(entry, expired=same and expired(recent[place])))
                except Exception:
                    report["unread"].append(cascade)
                    continue
                report["waiting"] += waiting
                report["ended"] += ended
        if not answered:
            done("MEMBERS_FAILED")
        for cascade, expected in watched.items():
            if cascade in found:
                continue
            if answered < len(servers):
                report["unread"].append(cascade)
            else:
                report["ended"] += [dict(entry, expired=False) for entry in expected]
        print("HEELER_AGY_MEMBERS_READ " + base64.b64encode(json.dumps(report).encode()).decode() + " END")
        """#

    private static let answerer = #"""
        def current(daemon, wanted):
            found = steps(daemon, wanted["cascade"], wanted["step"])
            return found[0] if found else {}

        try:
            wanted = json.loads(base64.b64decode(os.environ["HEELER_AGY_REQUEST"]))
            servers = daemons(wanted["pids"])
        except Exception:
            servers = []
        if not servers:
            done("MEMBERS_NO_SERVER")
        try:
            holder = None
            for daemon in servers:
                summary = summaries(daemon).get(wanted["cascade"])
                if isinstance(summary, dict):
                    if summary.get("killed") or str(summary.get("trajectoryId") or "") != wanted["trajectory"]:
                        done("MEMBERS_GONE")
                    holder = daemon
                    break
            if holder is None:
                done("MEMBERS_GONE")
            step = current(holder, wanted)
            wants = asked(step)
            if step.get("status") != WAITING or not wants or wants[0] != "permission" or mark(wants, step) != wanted["mark"]:
                done("MEMBERS_GONE")
        except Exception:
            done("MEMBERS_NOT_SENT")
        if time.monotonic() - started > 3:
            done("MEMBERS_NOT_SENT")
        print("HEELER_AGY_MEMBERS_SENDING", flush=True)
        refused = False
        try:
            call(holder, "HandleCascadeUserInteraction", {
                "cascadeId": wanted["cascade"],
                "interaction": {
                    "permission": {"allow": wanted["allow"], "scope": "PERMISSION_SCOPE_ONCE"},
                    "trajectoryId": wanted["trajectory"], "stepIndex": wanted["step"]}})
        except urllib.error.HTTPError:
            refused = True
        except Exception:
            done("MEMBERS_UNKNOWN")
        until = time.monotonic() + 1.5
        while True:
            try:
                step = current(holder, wanted)
            except Exception:
                step = {}
            if not step:
                done("MEMBERS_UNKNOWN")
            if step.get("status") != WAITING:
                done("MEMBERS_GONE" if refused or expired(step) else "MEMBERS_DELIVERED")
            if time.monotonic() > until:
                done("MEMBERS_UNKNOWN")
            time.sleep(0.2)
        """#
}
