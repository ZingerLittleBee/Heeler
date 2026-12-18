import Foundation

/// Answers Antigravity CLI through the local server its terminal runs. Anything
/// but `.delivered` or `.unknown` sends nothing, so the card types the keys.
package enum AgyAnswer {
    package enum Request: Equatable, Sendable {
        case questions([Question])
        case command(String, allow: Bool)
    }

    package struct Question: Equatable, Sendable {
        package let text: String
        package let selected: [Int]

        package init(text: String, selected: [Int]) {
            self.text = text
            self.selected = selected
        }
    }

    package enum Outcome: Equatable, Sendable {
        case delivered
        case absent
        case unknown
    }

    /// Nil when an answer is typed or skipped, which only the keys can send.
    package static func request(questions: [String], answers: [QuestionFormAnswer]) -> Request? {
        guard questions.count == answers.count, !answers.isEmpty else { return nil }
        var result: [Question] = []
        for (text, answer) in zip(questions, answers) {
            switch answer {
            case .option(let option):
                result.append(Question(text: text, selected: [option]))
            case .options(let options, let typed) where (typed ?? "").isEmpty && !options.isEmpty:
                result.append(Question(text: text, selected: options.sorted()))
            default:
                return nil
            }
        }
        return .questions(result)
    }

    /// One tap on a single-choice question, or a command's Yes or No.
    package static func request(choosing ordinal: Int, on dialog: BlockedDialog) -> Request? {
        guard let option = dialog.option(ordinal) else { return nil }
        switch dialog.kind {
        case .agyQuestion where option.role == .answer && option.isChecked == nil && dialog.progress == "Question 1/1":
            return .questions([Question(text: dialog.title, selected: [ordinal - 1])])
        case .agyCommand where option.role == .approve || option.role == .decline:
            return dialog.subject.command.map { .command($0, allow: option.role == .approve) }
        default:
            return nil
        }
    }

    package static func deliveryScript(processIDs: [Int], request: Request) -> Data {
        var object: [String: Any] = ["pids": processIDs]
        switch request {
        case .questions(let questions):
            object["questions"] = questions.map { ["text": $0.text, "selected": $0.selected] as [String: Any] }
        case .command(let command, let allow):
            object["command"] = command
            object["allow"] = allow
        }
        let json = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        let script = """
            command -v python3 >/dev/null 2>&1 || { echo HEELER_AGY_ABSENT; exit 0; }
            HEELER_AGY_REQUEST='\(json.base64EncodedString())' exec python3 - <<'HEELER_AGY'
            \(python)
            HEELER_AGY

            """
        return Data(script.utf8)
    }

    package static func outcome(stdout: String) -> Outcome {
        let lines = stdout.split(whereSeparator: \.isNewline)
        if lines.contains("HEELER_AGY_DELIVERED") { return .delivered }
        if lines.contains("HEELER_AGY_ABSENT") { return .absent }
        return .unknown
    }

    // The port and token are in a file only the Host user can read: one per
    // session on macOS, or the shared server's, for a pane attached to it. A step is
    // answered only when exactly one waits and it asks what the card shows.
    private static let python = #"""
        import base64, json, os, subprocess, sys, urllib.request

        def done(word):
            print("HEELER_AGY_" + word)
            sys.exit(0)

        def squash(text):
            return "".join(str(text).split())

        def attached(pid):
            args = subprocess.run(["ps", "-o", "args=", "-p", str(int(pid))], capture_output=True, text=True).stdout.split()
            return "--server" in args or "agentview" in args

        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

        def call(daemon, method, body):
            request = urllib.request.Request(
                "http://127.0.0.1:%d/exa.language_server_pb.LanguageServerService/%s" % (int(daemon.get("httpPort") or daemon["port"]), method),
                json.dumps(body).encode(),
                {"content-type": "application/json", "x-codeium-csrf-token": daemon["csrfToken"]})
            with opener.open(request, timeout=2) as response:
                return json.load(response)

        def interaction(wanted, asked):
            if "command" in wanted:
                resource = asked.get("permission", {}).get("resource", {})
                if resource.get("action") != "command" or squash(resource.get("target")) != squash(wanted["command"]):
                    return None
                return {"permission": {"allow": wanted["allow"], "scope": "PERMISSION_SCOPE_ONCE"}}
            questions = asked.get("askQuestion", {}).get("questions", [])
            if [squash(q.get("question")) for q in questions] != [squash(q["text"]) for q in wanted["questions"]]:
                return None
            responses = []
            for question, answer in zip(questions, wanted["questions"]):
                options = question.get("options", [])
                if not all(0 <= index < len(options) for index in answer["selected"]):
                    return None
                responses.append({"question": question["question"],
                                  "selectedOptionIds": [options[index]["id"] for index in answer["selected"]]})
            return {"askQuestion": {"responses": responses}}

        try:
            wanted = json.loads(base64.b64decode(os.environ["HEELER_AGY_REQUEST"]))
            folder = os.path.expanduser("~/.gemini/antigravity-cli/daemon")
            matches = []
            for name in os.listdir(folder):
                shared = name == "cli-server.json"
                if not (shared or name.startswith("cli_") and name.endswith(".json")):
                    continue
                try:
                    with open(os.path.join(folder, name)) as handle:
                        daemon = json.load(handle)
                    mine = any(map(attached, wanted["pids"])) if shared else daemon.get("pid") in wanted["pids"]
                    if not mine:
                        continue
                    summaries = call(daemon, "GetAllCascadeTrajectories", {}).get("trajectorySummaries", {})
                    for cascade, summary in summaries.items():
                        offset = max(0, summary.get("stepCount", 0) - 10)
                        steps = call(daemon, "GetCascadeTrajectorySteps",
                                     {"cascadeId": cascade, "stepOffset": offset}).get("steps", [])
                        for index, step in enumerate(steps):
                            if step.get("status") != "CORTEX_STEP_STATUS_WAITING":
                                continue
                            answer = interaction(wanted, step.get("requestedInteraction", {}))
                            if answer:
                                answer.update(trajectoryId=summary["trajectoryId"], stepIndex=offset + index)
                                matches.append((daemon, {"cascadeId": cascade, "interaction": answer}))
                except Exception:
                    continue
            if len(matches) != 1:
                done("ABSENT")
        except Exception:
            done("ABSENT")
        try:
            call(matches[0][0], "HandleCascadeUserInteraction", matches[0][1])
        except urllib.error.HTTPError:
            done("ABSENT")
        except Exception:
            done("UNKNOWN")
        done("DELIVERED")
        """#
}
