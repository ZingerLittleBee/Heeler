import Foundation
import HeelerCore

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
    package static let limitsSnapshotFileName = "limits-snapshot.json"
    package static var limitsOnlyUnsupportedLine: String { HostHelperScript.limitsOnlyUnsupportedLine }

    package static func script(
        pluginRoot: String, timeZone: String, claudeLimits: Bool,
        codexLimits: Bool = true, agyLimits: Bool = true,
        nonce: String, launcher: HerdrLauncher?,
        configDirectory: String? = nil,
        forceRefresh: Bool = false,
        supportsNoCodexLimits: Bool? = nil,
        supportsRefreshFlag: Bool? = nil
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
        let configSetup: String
        let environment: String
        if let configDirectory,
            let quotedConfig = RemoteShellPath.quotedAbsolute(configDirectory)
        {
            if let launcher, let socket = RemoteShellPath.quotedAbsolute(launcher.socketPath) {
                environment = "export HERDR_SOCKET_PATH=\(socket)"
            } else {
                environment = HerdrHostPath.pathExport
            }
            configSetup = "config=\(quotedConfig)"
        } else if let launcher,
            let executable = RemoteShellPath.quotedAbsolute(launcher.executablePath),
            let socket = RemoteShellPath.quotedAbsolute(launcher.socketPath)
        {
            environment = "export HERDR_SOCKET_PATH=\(socket)"
            configSetup = "config=$(\(executable) plugin config-dir heeler) || return $?"
        } else {
            environment = HerdrHostPath.pathExport
            configSetup = "config=$(herdr plugin config-dir heeler) || return $?"
        }
        let query = GitProbe.singleQuoted(pluginRoot + "/src/usage-query.js")
        var flags = (claudeLimits ? " --claude-limits" : "") + (agyLimits ? "" : " --no-agy-limits")
        var extraProbe = ""
        if !codexLimits {
            if supportsNoCodexLimits == true {
                flags += " --no-codex-limits"
            } else {
                extraProbe += "if grep -q 'no-codex-limits' \(query) 2>/dev/null; then extra=\"$extra --no-codex-limits\"; fi\n    "
            }
        }
        if forceRefresh {
            if supportsRefreshFlag == true {
                flags += " --refresh"
            } else {
                extraProbe += "if grep -q 'limits-only' \(query) 2>/dev/null; then extra=\"$extra --refresh\"; fi\n    "
            }
        }
        let invoke: String =
            if extraProbe.isEmpty {
                "\"$node\" \(query) --tz '\(timeZone)'\(flags)"
            } else {
                """
                extra=''
                    \(extraProbe)"$node" \(query) --tz '\(timeZone)'\(flags)$extra
                """
            }
        let dirTrailer = configDirectory == nil
            ? "\n  if [ -n \"$HERDR_PLUGIN_CONFIG_DIR\" ]; then printf '%s:%s\\n' '__HEELER_USAGE_DIR_\(nonce)' \"$HERDR_PLUGIN_CONFIG_DIR\"; fi"
            : ""
        let script = """
            export LC_ALL=C
            (
              printf '%s\\n' '__HEELER_USAGE_BEGIN_\(nonce)'
              \(environment)
              usage_read() {
                \(configSetup)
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
              printf '\\n%s:%s\\n' '__HEELER_USAGE_END_\(nonce)' "$result"\(dirTrailer)
            ) | head -c 1048576
            """
        return Data((script + "\n").utf8)
    }

    package static func limitsScript(
        pluginRoot: String, timeZone: String, claudeLimits: Bool,
        codexLimits: Bool = true, agyLimits: Bool = true,
        forceRefresh: Bool = false,
        nonce: String, launcher: HerdrLauncher?,
        configDirectory: String? = nil,
        skipFlagProbes: Bool = false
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
        let configSetup: String
        let environment: String
        if let configDirectory,
            let quotedConfig = RemoteShellPath.quotedAbsolute(configDirectory)
        {
            if let launcher, let socket = RemoteShellPath.quotedAbsolute(launcher.socketPath) {
                environment = "export HERDR_SOCKET_PATH=\(socket)"
            } else {
                environment = HerdrHostPath.pathExport
            }
            configSetup = "config=\(quotedConfig)"
        } else if let launcher,
            let executable = RemoteShellPath.quotedAbsolute(launcher.executablePath),
            let socket = RemoteShellPath.quotedAbsolute(launcher.socketPath)
        {
            environment = "export HERDR_SOCKET_PATH=\(socket)"
            configSetup = "config=$(\(executable) plugin config-dir heeler) || return $?"
        } else {
            environment = HerdrHostPath.pathExport
            configSetup = "config=$(herdr plugin config-dir heeler) || return $?"
        }
        let query = GitProbe.singleQuoted(pluginRoot + "/src/usage-query.js")
        let flags = " --limits-only"
            + (claudeLimits ? " --claude-limits" : "")
            + (codexLimits ? "" : " --no-codex-limits")
            + (agyLimits ? "" : " --no-agy-limits")
            + (forceRefresh ? " --refresh" : "")
        let supportGate = skipFlagProbes
            ? ""
            : "    grep -q 'limits-only' \(query) 2>/dev/null || { printf '\(limitsOnlyUnsupportedLine)\\n'; return 0; }\n"
        let dirTrailer = configDirectory == nil
            ? "\n  if [ -n \"$HERDR_PLUGIN_CONFIG_DIR\" ]; then printf '%s:%s\\n' '__HEELER_USAGE_DIR_\(nonce)' \"$HERDR_PLUGIN_CONFIG_DIR\"; fi"
            : ""
        let script = """
            export LC_ALL=C
            (
              printf '%s\\n' '__HEELER_USAGE_BEGIN_\(nonce)'
              \(environment)
              usage_read() {
                \(configSetup)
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
            \(supportGate)    "$node" \(query) --tz '\(timeZone)'\(flags)
                result=$?
                case "$result" in
                  126|127) printf '%s' '{"version":1,"runtime":"missing"}'; return 0 ;;
                  *) return "$result" ;;
                esac
              }
              usage_read
              result=$?
              printf '\\n%s:%s\\n' '__HEELER_USAGE_END_\(nonce)' "$result"\(dirTrailer)
            ) | head -c 1048576
            """
        return Data((script + "\n").utf8)
    }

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

    package static func parseLimits(stdout: Data, nonce: String) throws -> AgentUsageLimitsSnapshot? {
        let body = try framedBody(stdout: stdout, nonce: nonce)
        let trimmed = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == limitsOnlyUnsupportedLine { return nil }
        return try AgentUsageLimitsSnapshot.decode(body)
    }

    package static func parseHelper(stdout: Data, nonce: String) throws -> AgentUsageReport {
        let body = try framedBody(stdout: stdout, nonce: nonce)
        switch String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "helper-absent": throw AgentUsageHostHelperNeed.notInstalled
        case "helper-outdated": throw AgentUsageHostHelperNeed.outdated
        case HostHelperScript.serviceNodeGoneLine: throw AgentUsageHostHelperNeed.nodeGone
        default: return try AgentUsageReport.decode(body).readThroughHostHelper()
        }
    }

    package static func parseHelperLimits(stdout: Data, nonce: String) throws -> AgentUsageLimitsSnapshot? {
        let body = try framedBody(stdout: stdout, nonce: nonce)
        switch String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) {
        case "helper-absent": throw AgentUsageHostHelperNeed.notInstalled
        case "helper-outdated": throw AgentUsageHostHelperNeed.outdated
        case HostHelperScript.serviceNodeGoneLine: throw AgentUsageHostHelperNeed.nodeGone
        case limitsOnlyUnsupportedLine: return nil
        default: return try AgentUsageLimitsSnapshot.decode(body).readThroughHostHelper()
        }
    }

    package static func parseDirectory(stdout: Data, nonce: String) -> String? {
        let prefix = Data("__HEELER_USAGE_DIR_\(nonce):".utf8)
        guard let start = stdout.range(of: prefix) else { return nil }
        let rest = stdout[start.upperBound...]
        let end = rest.firstIndex(of: 10) ?? rest.endIndex
        let path = String(decoding: rest[..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return RemoteShellPath.isQuotableAbsolute(path) ? path : nil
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
