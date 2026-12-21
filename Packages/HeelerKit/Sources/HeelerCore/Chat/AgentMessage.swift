import Foundation

package enum AgentMessage {
    package static let minimumClaudeVersion = "2.1.224"
    package static let senderAddressPlaceholder = "@@HEELER_SENDER_ADDRESS@@"

    package static func typedText(_ body: String, from sender: String, to target: String) -> String {
        "\(body)\n(from \(sender) to \(target))"
    }

    package static func permissionClass(forClaudeMode mode: String?) -> String? {
        guard let mode, !mode.isEmpty else { return nil }
        return mode == "bypassPermissions" ? "bypass" : "prompting"
    }

    package static func heelerAddress(name: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return "heeler:" + (name.addingPercentEncoding(withAllowedCharacters: allowed) ?? "agent")
    }

    package static func escapedBody(_ body: String) -> String {
        body.replacingOccurrences(
            of: "</cross-session-message>", with: "<\\/cross-session-message>")
    }

    package static func bodyExcerpt(for body: String) -> String {
        String(escapedBody(body).prefix(60))
    }

    package static func nativeLine(
        body: String, senderAddress: String, senderName: String, permissionClass: String?, messageID: UUID
    ) -> String {
        var attributes = "from=\"\(attribute(senderAddress))\" from-name=\"\(attribute(senderName))\""
        if let permissionClass { attributes += " from-mode=\"\(permissionClass)\"" }
        let safeBody = escapedBody(body)
        let content = "<cross-session-message \(attributes)>\n\(safeBody)\n</cross-session-message>"
        return "{\"msgV\":1,\"msg_id\":\(json(messageID.uuidString.lowercased())),\"type\":\"user\","
            + "\"message\":{\"role\":\"user\",\"content\":\(json(content))},\"priority\":\"next\","
            + "\"from\":\(json(senderAddress))}"
    }

    private static func attribute(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "'")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "<", with: "(").replacingOccurrences(of: ">", with: ")")
    }

    private static func json(_ value: String) -> String {
        guard let data = try? JSONSerialization.data(
            withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        else { return "\"\"" }
        return String(decoding: data, as: UTF8.self)
    }

    package enum NativeOutcome: Equatable, Sendable {
        case delivered
        case held
        case noTarget
        case tooOld(version: String)
        case refused(detail: String)
        case noRuntime
        case unknown
    }

    package static func deliveryScript(
        targetSessionID: String, senderSessionID: String?, line: String, messageID: UUID,
        fallbackAddress: String, bodyExcerpt: String
    ) -> Data {
        let payload: [String: Any] = [
            "target": targetSessionID, "sender": senderSessionID ?? "", "line": line,
            "id": messageID.uuidString.lowercased(), "fallback": fallbackAddress,
            "placeholder": senderAddressPlaceholder, "minimum": minimumClaudeVersion,
            "excerpt": escapedBody(bodyExcerpt),
        ]
        let encoded = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]))?
            .base64EncodedString() ?? ""
        return Data("""
            command -v python3 >/dev/null 2>&1 || { echo HEELER_MSG_NO_RUNTIME; exit 0; }
            python3 - <<'HEELER_PY'
            P = '\(encoded)'
            \(pythonBody)
            HEELER_PY

            """.utf8)
    }

    private static let pythonBody = #"""
        import base64, glob, json, os, re, socket, time
        P = json.loads(base64.b64decode(P))
        def sessions():
            dirs = set(glob.glob(os.path.expanduser('~/.claude*')))
            if os.environ.get('CLAUDE_CONFIG_DIR'):
                dirs.add(os.path.expanduser(os.environ['CLAUDE_CONFIG_DIR']))
            for d in sorted(dirs):
                for f in glob.glob(os.path.join(d, 'sessions', '*.json')):
                    try:
                        yield d, json.load(open(f))
                    except Exception:
                        pass
        def find(sid):
            if not sid:
                return None, None
            for d, i in sessions():
                if i.get('sessionId') != sid:
                    continue
                try:
                    os.kill(int(i.get('pid')), 0)
                except Exception:
                    continue
                return d, i
            return None, None
        def version(v):
            return tuple(int(x) for x in re.findall(r'\d+', str(v))[:3])
        d, info = find(P['target'])
        if not info or not info.get('messagingSocketPath'):
            print('HEELER_MSG_NO_TARGET')
            raise SystemExit
        if version(info.get('version')) < version(P['minimum']):
            print('HEELER_MSG_TOO_OLD ' + str(info.get('version')))
            raise SystemExit
        _, own = find(P['sender'])
        address = ('uds:' + own['messagingSocketPath']) if own and own.get('messagingSocketPath') else P['fallback']
        line = P['line'].replace(P['placeholder'], address.replace('\\', '\\\\').replace('"', '\\"'))
        try:
            s = socket.socket(socket.AF_UNIX)
            s.settimeout(3)
            s.connect(info['messagingSocketPath'])
            s.sendall((line + '\n').encode())
            s.close()
        except Exception as e:
            print('HEELER_MSG_REFUSED ' + str(e).replace('\n', ' ')[:120])
            raise SystemExit
        def delivered(tail):
            if P['id'] in tail:
                return True
            ex = P['excerpt']
            if not ex:
                return False
            if ex in tail or json.dumps(ex, ensure_ascii=False)[1:-1] in tail or json.dumps(ex, ensure_ascii=True)[1:-1] in tail:
                return True
            for raw in tail.splitlines():
                try:
                    obj = json.loads(raw)
                except Exception:
                    continue
                msg = obj.get('message') if isinstance(obj, dict) else None
                content = msg.get('content') if isinstance(msg, dict) else None
                if isinstance(content, str) and ex in content:
                    return True
                if isinstance(content, list):
                    for part in content:
                        if isinstance(part, dict) and isinstance(part.get('text'), str) and ex in part['text']:
                            return True
            return False
        for _ in range(24):
            time.sleep(0.25)
            files = glob.glob(os.path.join(d, 'projects', '*', P['target'] + '.jsonl'))
            for f in files:
                try:
                    with open(f, 'rb') as h:
                        h.seek(0, 2)
                        h.seek(max(0, h.tell() - 262144))
                        tail = h.read().decode('utf-8', 'replace')
                except Exception:
                    continue
                if delivered(tail):
                    print('HEELER_MSG_DELIVERED')
                    raise SystemExit
        print('HEELER_MSG_HELD')
        """#

    package static func outcome(stdout: String) -> NativeOutcome {
        for line in stdout.split(separator: "\n", omittingEmptySubsequences: true).map(String.init) {
            switch line {
            case "HEELER_MSG_DELIVERED": return .delivered
            case "HEELER_MSG_HELD": return .held
            case "HEELER_MSG_NO_TARGET": return .noTarget
            case "HEELER_MSG_NO_RUNTIME": return .noRuntime
            default:
                if line.hasPrefix("HEELER_MSG_TOO_OLD ") {
                    return .tooOld(version: String(line.dropFirst("HEELER_MSG_TOO_OLD ".count)))
                }
                if line.hasPrefix("HEELER_MSG_REFUSED") {
                    return .refused(detail: String(line.dropFirst("HEELER_MSG_REFUSED".count))
                        .trimmingCharacters(in: .whitespaces))
                }
            }
        }
        return .unknown
    }
}
