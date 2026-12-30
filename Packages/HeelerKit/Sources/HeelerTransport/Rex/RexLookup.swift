import Foundation
import HeelerCore
import HeelerExtensionCore

package enum RexLookup {
    package static let label = "heeler-lookup"
    package static let newBlockMethod = "session.new_block"
    package static let closeBlockMethod = "block.close"
    package static let listDirectoryMethod = "com.superlogical.terminal.list_dir"
    package static let textMethod = "com.superlogical.terminal.format"
    static let answerTimeout: Duration = .seconds(20)
    static let pollInterval: Duration = .milliseconds(80)

    package struct Program: Sendable {
        let command: [String]
        let usesAccountShell: Bool

        static func waiting(onWindows: Bool) -> Program {
            let command =
                onWindows
                ? [HerdrCoreShellLaunch.windowsShell, "-NoProfile", "-Command", "Start-Sleep -Seconds 30"]
                : ["/bin/sh", "-c", "exec sleep 30"]
            return Program(command: command, usesAccountShell: false)
        }

        static func posix(_ script: String, arguments: [String] = [], usesAccountShell: Bool = false) -> Program {
            Program(
                command: ["/bin/sh", "-c", #"/bin/sh -c "$@"; exec sleep 10"#, "heeler", script, "heeler"] + arguments,
                usesAccountShell: usesAccountShell)
        }

        static func windows(_ commandLine: String) -> Program {
            Program(
                command: [
                    HerdrCoreShellLaunch.windowsShell, "-NoProfile", "-Command",
                    "\(commandLine); Start-Sleep -Seconds 10",
                ],
                usesAccountShell: false)
        }

        var block: [String: JSONValue] {
            var options: [String: JSONValue] = [
                "command": .array(command.map(JSONValue.string)),
                "login": .bool(false),
                "size": .object(["columns": .number(200), "rows": .number(50)]),
            ]
            if usesAccountShell {
                options["interactive"] = .bool(true)
            } else {
                options["shell"] = .string("none")
            }
            return [
                "flavor": .string(RexNewTerminal.shellFlavor), "label": .string(RexLookup.label),
                "options": .object(options),
            ]
        }
    }

    static func newBlockPayload(in sessionID: String, _ program: Program) -> JSONValue {
        .object(program.block.merging(["session_id": .string(sessionID)]) { _, session in session })
    }

    static func newSessionPayload(_ program: Program) -> JSONValue {
        .object([
            "label": .string(label),
            "initial_windows": .array([.object(["layout": .object(["block": .object(program.block)])])]),
        ])
    }

    static func blockPayload(_ address: RexPaneAddress, arguments: [String: JSONValue]? = nil) -> JSONValue {
        var payload: [String: JSONValue] = [
            "session_id": .string(address.sessionID), "block_id": .string(address.blockID),
        ]
        if let arguments { payload["args"] = .object(arguments) }
        return .object(payload)
    }

    static func text(
        of address: RexPaneAddress, on control: RexControlLink, through end: String
    ) async throws -> String {
        let deadline = ContinuousClock.now + answerTimeout
        let payload = blockPayload(
            address, arguments: ["format": .string("text"), "unwrap": .bool(true), "trim": .bool(true)])
        while ContinuousClock.now < deadline {
            let text =
                try await control.call(textMethod, payload: payload).result(JSONValue.self)["content"]?.stringValue ?? ""
            if text.split(separator: "\n").contains(Substring(end)) { return text }
            try await Task.sleep(for: pollInterval)
        }
        throw TransportError.timedOut
    }

    struct Directory: Sendable {
        enum Status: String {
            case ok, missing, denied
            case notDirectory = "not_dir"
        }

        let path: String
        let home: String
        let status: Status
        let listing: RemoteDirectoryListing

        init?(_ result: JSONValue) {
            guard let path = result["path"]?.stringValue,
                let status = result["status"]?.stringValue.flatMap(Status.init(rawValue:))
            else { return nil }
            self.path = path
            self.status = status
            home = result["home"]?.stringValue ?? ""
            var names: [String] = []
            var links: Set<String> = []
            if case .array(let entries)? = result["entries"] {
                for entry in entries {
                    guard let name = entry["name"]?.stringValue else { continue }
                    names.append(name)
                    if entry["symlink"] == .bool(true) { links.insert(name) }
                }
            }
            listing = RemoteDirectoryListing(
                directories: names.sorted(), truncated: result["truncated"] == .bool(true), symbolicLinks: links)
        }
    }
}

extension RexHostSession {
    package func homeDirectory(beside terminal: RexPaneAddress?, onWindows: Bool) async throws -> String {
        let answer = try await directory(at: "~", limit: 1, beside: terminal, onWindows: onWindows)
        return answer.home.isEmpty ? answer.path : answer.home
    }

    package func listDirectories(
        at path: String, beside terminal: RexPaneAddress?, onWindows: Bool
    ) async throws -> RemoteDirectoryListing {
        guard RemoteHostPath.isAbsolute(path) else { throw TransportError.invalidDirectoryPath(path: path) }
        let answer = try await directory(at: path, limit: nil, beside: terminal, onWindows: onWindows)
        switch answer.status {
        case .ok: return answer.listing
        case .missing, .notDirectory: throw TransportError.invalidDirectoryPath(path: path)
        case .denied:
            throw TransportError.rexRejected(
                code: "denied", message: String(localized: "The Host's account is not allowed to open this folder"))
        }
    }

    package func hasDirectory(at path: String, beside terminal: RexPaneAddress?, onWindows: Bool) async throws -> Bool {
        let status = try await directory(at: path, limit: 1, beside: terminal, onWindows: onWindows).status
        return status == .ok || status == .denied
    }

    package func makeDirectories(at path: String, beside terminal: RexPaneAddress?, onWindows: Bool) async throws {
        guard RemoteHostPath.isAbsolute(path) else { throw TransportError.invalidDirectoryPath(path: path) }
        let end = "__HEELER_FOLDER_END_\(HostProcessReader.makeNonce())"
        let program: RexLookup.Program
        if onWindows {
            program = .windows(
                PowerShellCommand.encoded(
                    """
                    New-Item -ItemType Directory -Force -Path \(PowerShellCommand.literal(path)) | Out-Null
                    [Console]::Out.WriteLine()
                    [Console]::Out.WriteLine(\(PowerShellCommand.literal(end)))
                    """))
        } else {
            program = .posix(#"mkdir -p -- "$1"; printf '\n%s\n' "$2""#, arguments: [path, end])
        }
        _ = try await output(of: program, until: end)
        guard try await directory(at: path, limit: 1, beside: terminal, onWindows: onWindows).status == .ok else {
            throw TransportError.invalidDirectoryPath(path: path)
        }
    }

    package func discoverAgents(onWindows: Bool) async throws -> HerdrCoreLaunch.InstalledAgents {
        let nonce = HostProcessReader.makeNonce()
        let executables = SupportedAgentKind.allCases.map(\.executable)
        let versioned = SupportedAgentKind.opencode.executable
        let program: RexLookup.Program =
            onWindows
            ? .windows(
                HerdrCoreShellLaunch.windowsDiscoveryCommand(
                    executables: executables, versionOf: versioned, nonce: nonce))
            : .posix(
                HerdrCoreShellLaunch.discoveryBody(executables: executables, versionOf: versioned, nonce: nonce),
                usesAccountShell: true)
        do {
            let text = try await output(of: program, until: HerdrCoreShellLaunch.endMarker(nonce))
            return try HerdrCoreLaunch.installedAgents(stdout: Data(text.utf8), nonce: nonce)
        } catch is HerdrCoreShellLaunch.MalformedOutput {
            throw TransportError.malformedResponse(String(localized: "The Host's shell did not finish looking for Agents."))
        } catch TransportError.timedOut {
            throw TransportError.malformedResponse(String(localized: "The Host's shell did not finish looking for Agents."))
        }
    }

    private func directory(
        at path: String, limit: Int?, beside terminal: RexPaneAddress?, onWindows: Bool
    ) async throws -> RexLookup.Directory {
        var arguments: [String: JSONValue] = ["path": .string(path)]
        if let limit { arguments["limit"] = .number(Double(limit)) }
        let answer: JSONValue
        if let terminal, let found = try await askTerminal(terminal, RexLookup.listDirectoryMethod, arguments: arguments) {
            answer = found
        } else {
            answer = try await withLookupBlock(.waiting(onWindows: onWindows)) { [arguments] control, address in
                try await control.call(
                    RexLookup.listDirectoryMethod, payload: RexLookup.blockPayload(address, arguments: arguments)
                ).result(JSONValue.self)
            }
        }
        guard let directory = RexLookup.Directory(answer) else {
            throw TransportError.rexAnswerUnreadable(String(localized: "Rex's folder listing could not be read."))
        }
        return directory
    }

    private func output(of program: RexLookup.Program, until end: String) async throws -> String {
        try await withLookupBlock(program) { control, address in
            try await RexLookup.text(of: address, on: control, through: end)
        }
    }
}
