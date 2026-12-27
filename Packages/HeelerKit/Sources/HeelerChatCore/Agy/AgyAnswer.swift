import Foundation

package enum AgyAnswer {
    package enum Request: Equatable, Sendable {
        case questions([Question])
        case command(String, allow: Bool)
        case file(String, allow: Bool)
    }

    package struct Question: Equatable, Sendable {
        package let text: String
        package let selected: [Int]
        package let typed: String?

        package init(text: String, selected: [Int], typed: String? = nil) {
            self.text = text
            self.selected = selected
            self.typed = typed
        }
    }

    package enum Outcome: Equatable, Sendable {
        case delivered
        case absent
        case unknown
    }

    package static func request(questions: [String], answers: [QuestionFormAnswer]) -> Request? {
        guard questions.count == answers.count, !answers.isEmpty else { return nil }
        var result: [Question] = []
        for (text, answer) in zip(questions, answers) {
            switch answer {
            case .option(let option):
                result.append(Question(text: text, selected: [option]))
            case .options(let options, let typed):
                let typed = written(typed)
                guard !options.isEmpty || typed != nil else { return nil }
                result.append(Question(text: text, selected: options.sorted(), typed: typed))
            case .text(let typed):
                guard let typed = written(typed) else { return nil }
                result.append(Question(text: text, selected: [], typed: typed))
            case .skipped:
                return nil
            }
        }
        return .questions(result)
    }

    package static func request(_ action: DialogAction, on dialog: BlockedDialog) -> Request? {
        switch dialog.kind {
        case .agyQuestion where dialog.progress == "Question 1/1":
            return answer(action, on: dialog).map { .questions([$0]) }
        case .agyCommand, .agyFileEdit, .agyFileCreate:
            guard case .choose(let ordinal) = action, !dialog.subject.isRequestCut,
                let role = dialog.option(ordinal)?.role, role == .approve || role == .decline
            else { return nil }
            if dialog.kind == .agyCommand {
                return dialog.subject.command.map { .command($0, allow: role == .approve) }
            }
            return dialog.subject.filePath.map { .file($0, allow: role == .approve) }
        default:
            return nil
        }
    }

    private static func answer(_ action: DialogAction, on dialog: BlockedDialog) -> Question? {
        switch action {
        case .choose(let ordinal):
            guard let option = dialog.option(ordinal), option.role == .answer, option.isChecked == nil else { return nil }
            return Question(text: dialog.title, selected: [ordinal - 1])
        case .respond(let ordinal, let text):
            guard dialog.option(ordinal)?.role == .otherText, let typed = written(text) else { return nil }
            return Question(text: dialog.title, selected: [], typed: typed)
        case .submitSelection(let ordinals, let text):
            guard ordinals.allSatisfy({ dialog.option($0)?.role == .answer }) else { return nil }
            let typed = written(text)
            guard !ordinals.isEmpty || typed != nil else { return nil }
            return Question(text: dialog.title, selected: ordinals.map { $0 - 1 }.sorted(), typed: typed)
        default:
            return nil
        }
    }

    private static func written(_ text: String?) -> String? {
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }

    package static func deliveryScript(processIDs: [Int], request: Request, conversation: String? = nil) -> Data {
        var object: [String: Any] = ["pids": processIDs]
        object["conversation"] = conversation
        switch request {
        case .questions(let questions):
            object["questions"] = questions.map { question in
                var entry: [String: Any] = ["text": question.text, "selected": question.selected]
                entry["typed"] = question.typed
                return entry
            }
        case .command(let command, let allow):
            object["command"] = command
            object["allow"] = allow
        case .file(let path, let allow):
            object["file"] = path
            object["allow"] = allow
        }
        return script(running: python, request: object)
    }

    static func script(running body: String, request: [String: Any]) -> Data {
        let json = (try? JSONSerialization.data(withJSONObject: request, options: [.sortedKeys])) ?? Data("{}".utf8)
        let script = """
            command -v python3 >/dev/null 2>&1 || { echo HEELER_AGY_ABSENT; exit 0; }
            if [ "$(command -v python3)" = /usr/bin/python3 ] && [ "$(uname -s)" = Darwin ] &&
                ! xcode-select -p >/dev/null 2>&1; then
                echo HEELER_AGY_ABSENT
                exit 0
            fi
            HEELER_AGY_REQUEST='\(json.base64EncodedString())' exec python3 - <<'HEELER_AGY'
            \(prelude)

            \(body)
            HEELER_AGY

            """
        return Data(script.utf8)
    }

    package static func outcome(stdout: String) -> Outcome {
        let lines = stdout.split(whereSeparator: \.isNewline)
        if lines.contains("HEELER_AGY_DELIVERED") { return .delivered }
        if lines.contains("HEELER_AGY_ABSENT") { return .absent }
        if lines.contains("HEELER_AGY_UNKNOWN") || lines.contains("HEELER_AGY_SENDING") { return .unknown }
        return .absent
    }

    private static let prelude = #"""
        import base64, json, os, sys, urllib.error, urllib.request

        def done(word):
            print("HEELER_AGY_" + word)
            sys.exit(0)

        def squash(text):
            return "".join(str(text).split())

        opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

        def call(daemon, method, body):
            request = urllib.request.Request(
                "http://127.0.0.1:%d/exa.language_server_pb.LanguageServerService/%s" % (int(daemon.get("httpPort") or daemon["port"]), method),
                json.dumps(body).encode(),
                {"content-type": "application/json", "x-codeium-csrf-token": daemon["csrfToken"]})
            with opener.open(request, timeout=2) as response:
                return json.load(response)

        def daemons(pids):
            folder = os.path.expanduser("~/.gemini/antigravity-cli/daemon")
            found = []
            for name in os.listdir(folder):
                if not (name.startswith("cli_") and name.endswith(".json")):
                    continue
                try:
                    with open(os.path.join(folder, name)) as handle:
                        daemon = json.load(handle)
                except Exception:
                    continue
                if isinstance(daemon, dict) and type(daemon.get("pid")) is int and daemon["pid"] in pids:
                    found.append(daemon)
            return found
        """#

    private static let python = #"""
        def interaction(wanted, asked):
            if "allow" in wanted:
                resource = asked.get("permission", {}).get("resource", {})
                target = squash(resource.get("target"))
                if "command" in wanted:
                    same = resource.get("action") == "command" and target == squash(wanted["command"])
                else:
                    shown = squash(wanted["file"])
                    shown = shown[2:] if shown.startswith("~/") else shown
                    same = resource.get("action") == "write_file" and (target == shown or target.endswith("/" + shown))
                if not same:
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
                response = {"question": question["question"],
                            "selectedOptionIds": [options[index]["id"] for index in answer["selected"]]}
                if answer.get("typed"):
                    response["writeInResponse"] = answer["typed"]
                responses.append(response)
            return {"askQuestion": {"responses": responses}}

        try:
            wanted = json.loads(base64.b64decode(os.environ["HEELER_AGY_REQUEST"]))
            conversation = wanted.get("conversation")
            matches = []
            for daemon in daemons(wanted["pids"]):
                summaries = call(daemon, "GetAllCascadeTrajectories", {}).get("trajectorySummaries", {})
                for cascade, summary in summaries.items():
                    if conversation and cascade != conversation:
                        continue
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
            if len(matches) != 1:
                done("ABSENT")
        except Exception:
            done("ABSENT")
        print("HEELER_AGY_SENDING", flush=True)
        try:
            call(matches[0][0], "HandleCascadeUserInteraction", matches[0][1])
        except urllib.error.HTTPError:
            done("ABSENT")
        except Exception:
            done("UNKNOWN")
        done("DELIVERED")
        """#
}
