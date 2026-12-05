import Foundation

package enum AgentUsageHostHelperNeed: Error, Equatable, Sendable {
    case notInstalled
    case outdated
    case waitingForCore
    case waitingForTmux
    case waitingForRex
    case nodeGone
    case notOnWindows

    package var message: String {
        switch self {
        case .notInstalled: String(localized: "Usage needs the Host Helper. See this Host's details.")
        case .outdated: String(localized: "Usage needs a newer Host Helper. Update it from this Host's details.")
        case .waitingForCore:
            String(localized: "The Host Helper has not reached this session's core yet. Start the core if it is not running.")
        case .waitingForTmux:
            String(localized: "The Host Helper has not reached this Tmux server yet. Start Tmux if it is not running.")
        case .waitingForRex:
            String(localized: "The Host Helper has not reached Rex yet. Start Rex if it is not running.")
        case .nodeGone:
            String(localized: "The Node.js the Host Helper was set up with has gone from this Host. Repair it from this Host's details.")
        case .notOnWindows: String(localized: "Usage comes with the Host Helper, which is not available on native Windows yet.")
        }
    }
}

/// The small, bounded plugin response carried by one ordinary SSH exec.
/// Transcript paths and credentials never enter this protocol.
package enum AgentUsageProbe {
    package static func script(
        pluginRoot: String, timeZone: String, claudeLimits: Bool,
        codexLimits: Bool = true, agyLimits: Bool = true,
        nonce: String, launcher: HerdrLauncher?
    ) throws -> Data {
        guard isQueryableTimeZone(timeZone),
            pluginRoot.hasPrefix("/"), !pluginRoot.utf8.contains(0),
            !nonce.isEmpty, nonce.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0)
                    || (97...122).contains($0) || $0 == 45
            })
        else {
            throw TransportError.malformedResponse(String(localized: "The Usage query arguments are invalid."))
        }
        let configCommand: String
        let environment: String
        if let launcher,
            let executable = RemoteShellPath.quotedAbsolute(launcher.executablePath),
            let socket = RemoteShellPath.quotedAbsolute(launcher.socketPath)
        {
            environment = "export HERDR_SOCKET_PATH=\(socket)"
            configCommand = "\(executable) plugin config-dir heeler"
        } else {
            environment = HerdrHostPath.pathExport
            configCommand = "herdr plugin config-dir heeler"
        }
        let query = GitProbe.singleQuoted(pluginRoot + "/src/usage-query.js")
        let flags = (claudeLimits ? " --claude-limits" : "") + (agyLimits ? "" : " --no-agy-limits")
        let invoke: String =
            if codexLimits {
                "\"$node\" \(query) --tz '\(timeZone)'\(flags)"
            } else {
                // Plugins installed before `--no-codex-limits` reject unknown CLI options.
                """
                if grep -q 'no-codex-limits' \(query) 2>/dev/null; then
                      "$node" \(query) --tz '\(timeZone)'\(flags) --no-codex-limits
                    else
                      "$node" \(query) --tz '\(timeZone)'\(flags)
                    fi
                """
            }
        // Cap the entire framed response. Truncation removes the end marker,
        // so a plausible JSON prefix can never become a successful read.
        let script = """
            export LC_ALL=C
            (
              printf '%s\\n' '__HEELER_USAGE_BEGIN_\(nonce)'
              \(environment)
              usage_read() {
                config=$(\(configCommand)) || return $?
                case "$config" in /*) ;; *) return 1 ;; esac
                export HERDR_PLUGIN_CONFIG_DIR="$config"
                if ! IFS= read -r node < "$config/runtime-node"; then
                  printf '%s' '{"version":1,"runtime":"missing"}'
                  return 0
                fi
                case "$node" in
                  /*) ;;
                  *) printf '%s' '{"version":1,"runtime":"missing"}'; return 0 ;;
                esac
                \(invoke)
                result=$?
                case "$result" in
                  126|127) printf '%s' '{"version":1,"runtime":"missing"}'; return 0 ;;
                  *) return "$result" ;;
                esac
              }
              usage_read
              result=$?
              printf '\\n%s:%s\\n' '__HEELER_USAGE_END_\(nonce)' "$result"
            ) | head -c 1048576
            """
        return Data((script + "\n").utf8)
    }

    /// `knownTimeZoneIdentifiers` omits identifiers iOS itself reports, such
    /// as `Asia/Kolkata` and `US/Pacific`, so the check asks Foundation to
    /// resolve the identifier. The character grammar is the plugin's own and
    /// keeps the single-quoted shell argument safe on its own.
    package static func isQueryableTimeZone(_ identifier: String) -> Bool {
        let segments = identifier.split(separator: "/", omittingEmptySubsequences: false)
        let grammar = segments.enumerated().allSatisfy { index, segment in
            !segment.isEmpty && segment.utf8.allSatisfy { byte in
                (65...90).contains(byte) || (97...122).contains(byte)
                    || byte == 95 || byte == 43 || byte == 45
                    || (index > 0 && (48...57).contains(byte))
            }
        }
        return grammar && TimeZone(identifier: identifier) != nil
    }

    package static func parse(stdout: Data, nonce: String) throws -> AgentUsageReport {
        try AgentUsageReport.decode(try framedBody(stdout: stdout, nonce: nonce))
    }

    /// What the Host Helper's Usage script prints: a report, or a word saying
    /// the Helper cannot answer yet.
    package static func parseHelper(stdout: Data, nonce: String) throws -> AgentUsageReport {
        let body = try framedBody(stdout: stdout, nonce: nonce)
        switch String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "helper-absent": throw AgentUsageHostHelperNeed.notInstalled
        case "helper-outdated": throw AgentUsageHostHelperNeed.outdated
        case HostHelperScript.serviceNodeGoneLine: throw AgentUsageHostHelperNeed.nodeGone
        default: return try AgentUsageReport.decode(body).readThroughHostHelper()
        }
    }

    private static func framedBody(stdout: Data, nonce: String) throws -> Data {
        let beginBytes = Data("__HEELER_USAGE_BEGIN_\(nonce)\n".utf8)
        let endBytes = Data("\n__HEELER_USAGE_END_\(nonce):".utf8)
        guard let begin = stdout.range(of: beginBytes),
            let end = stdout.range(of: endBytes, options: .backwards, in: begin.upperBound..<stdout.endIndex),
            let statusEnd = stdout[end.upperBound...].firstIndex(of: 10),
            String(decoding: stdout[end.upperBound..<statusEnd], as: UTF8.self) == "0"
        else {
            throw TransportError.malformedResponse(String(localized: "The Host did not finish its Usage response."))
        }
        return stdout[begin.upperBound..<end.lowerBound]
    }
}
