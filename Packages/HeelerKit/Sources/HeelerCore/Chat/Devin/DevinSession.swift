import Foundation

/// A Devin terminal starts an ACP child. Only its open lock, owned by that PID,
/// names what is open. Leftover locks and other sessions in the same cwd do not.
package enum DevinSession {
    package static let defaultRoot = ".local/share/devin/cli"

    package static func id(_ value: String) -> String? {
        guard (1...128).contains(value.utf8.count),
              value.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9_-]*/) != nil else { return nil }
        return value
    }

    /// New Agent can choose a dedicated writer on a POSIX Host. An explicit
    /// preset, command, environment or resume invocation belongs to its user.
    package static func localLaunch(_ request: AgentLaunchRequest, platform: HostPlatform?) -> AgentLaunchRequest {
        guard platform == .posix, request.kind == "devin", request.arguments.isEmpty,
              request.environment.isEmpty else { return request }
        var launch = request
        launch.arguments = ["--process-model=in-process"]
        return launch
    }

    package static let arguments = ["acp", "--process-model=in-process", "--cloud", "--process-model=daemon", "daemon"]
}

package struct DevinSessionQuery: Encodable, Sendable {
    package struct MessageText: Encodable, Sendable {
        package var id, sha256: String
        /// Offset in Unicode scalars, the unit of Python's string slices.
        package var start: Int

        package init(id: String, sha256: String, start: Int) {
            self.id = id
            self.sha256 = sha256
            self.start = start
        }
    }

    package var session: String
    package var root: String
    package var offset: Int?
    package var limit: Int
    package var expanded = false
    package var earlierWork = false
    package var messageText: MessageText?
    package var listing: Listing?

    package init(
        session: String,
        root: String,
        offset: Int? = nil,
        limit: Int,
        expanded: Bool = false,
        earlierWork: Bool = false,
        messageText: MessageText? = nil,
        listing: Listing? = nil
    ) {
        self.session = session
        self.root = root
        self.offset = offset
        self.limit = limit
        self.expanded = expanded
        self.earlierWork = earlierWork
        self.messageText = messageText
        self.listing = listing
    }

    package struct Listing: Encodable, Sendable {
        package var since: Int
        package var limit: Int
        package var directories: [String]
        package var beforeUpdated: Int?
        package var beforeID: String?

        package init(since: Int, limit: Int, directories: [String], beforeUpdated: Int? = nil, beforeID: String? = nil) {
            self.since = since
            self.limit = limit
            self.directories = directories
            self.beforeUpdated = beforeUpdated
            self.beforeID = beforeID
        }
    }

    package static func listing(
        root: String, since: Int, limit: Int, directories: [String] = [],
        beforeUpdated: Int? = nil, beforeID: String? = nil
    ) -> DevinSessionQuery {
        DevinSessionQuery(
            session: "", root: root, limit: limit,
            listing: Listing(
                since: since, limit: limit, directories: directories,
                beforeUpdated: beforeUpdated, beforeID: beforeID))
    }

    package func script() throws -> Data {
        guard listing != nil || DevinSession.id(session) != nil, RemoteFilePath.isAcceptable(root),
              root.hasSuffix("/devin/cli"),
              let file = HeelerBundledScript.url(subdirectory: "devin", name: "read-session", extension: "py")
        else { throw TransportError.hostStoreUnreadable(detail: "Invalid Devin session store") }
        let argument = try JSONEncoder().encode(self).base64EncodedString()
        var script = Data("python3 - '\(argument)' <<'HEELER_DEVIN_STORE'\n".utf8)
        script.append(try Data(contentsOf: file))
        script.append(Data("\nHEELER_DEVIN_STORE\n".utf8))
        return script
    }
}

package struct DevinSessionPage: Decodable, Sendable {
    package var offset, total: Int
    package var title, model: String?
    package var rows: [Row]
    package var textChunk: String?
    package var sessions: [ListedSession]?

    package struct ListedSession: Decodable, Equatable, Sendable {
        package var id: String
        package var title: String?
        package var directory: String?
        package var updated: Int

        package init(id: String, title: String? = nil, directory: String? = nil, updated: Int) {
            self.id = id
            self.title = title
            self.directory = directory
            self.updated = updated
        }
    }

    package struct EarlierWork: Codable, Equatable, Sendable {
        package var offset: UInt64
        package var row: Row

        package init(offset: UInt64, row: Row) {
            self.offset = offset
            self.row = row
        }
    }

    package struct Row: Codable, Equatable, Sendable {
        package struct FullText: Codable, Equatable, Sendable {
            package var length: Int
            package var sha256: String

            package init(length: Int, sha256: String) {
                self.length = length
                self.sha256 = sha256
            }
        }

        package struct ShellExit: Codable, Equatable, Sendable {
            package var code: Int
            /// Number of output scalars before Devin's final exit line.
            package var outputLength: Int

            package init(code: Int, outputLength: Int) {
                self.code = code
                self.outputLength = outputLength
            }
        }

        package var id, role, text: String
        package var truncated: Bool
        package var fullText: FullText?
        package var shellExit: ShellExit?
        package var calls: [Call]
        package var resultFor, finish, timestamp: String?
        package var title, model, agentID: String?
        package var success: Bool?
        package var isExecutionResult: Bool?
        package var childReports: [String: String]?
        package var earlierWork: [EarlierWork]?

        package init(id: String, role: String, text: String, truncated: Bool, fullText: FullText? = nil, shellExit: ShellExit? = nil, calls: [Call], resultFor: String? = nil, finish: String? = nil, timestamp: String? = nil, title: String? = nil, model: String? = nil, agentID: String? = nil, success: Bool? = nil, isExecutionResult: Bool? = nil, childReports: [String: String]? = nil, earlierWork: [EarlierWork]? = nil) {
            self.id = id
            self.role = role
            self.text = text
            self.truncated = truncated
            self.fullText = fullText
            self.shellExit = shellExit
            self.calls = calls
            self.resultFor = resultFor
            self.finish = finish
            self.timestamp = timestamp
            self.title = title
            self.model = model
            self.agentID = agentID
            self.success = success
            self.isExecutionResult = isExecutionResult
            self.childReports = childReports
            self.earlierWork = earlierWork
        }
    }

    package struct Call: Codable, Equatable, Sendable {
        package var id, name: String
        package var arguments: Arguments
        package var complete: Bool
        package var confirmedPlanFile: ChatPendingRequest.ConfirmedPlanFile?
        package var requestsAutomaticShell: Bool?

        package init(id: String, name: String, arguments: Arguments, complete: Bool, confirmedPlanFile: ChatPendingRequest.ConfirmedPlanFile? = nil, requestsAutomaticShell: Bool? = nil) {
            self.id = id
            self.name = name
            self.arguments = arguments
            self.complete = complete
            self.confirmedPlanFile = confirmedPlanFile
            self.requestsAutomaticShell = requestsAutomaticShell
        }
    }

    package struct Question: Codable, Equatable, Sendable {
        package struct Option: Codable, Equatable, Sendable {
            package var label: String
            package var description: String?

            package init(label: String, description: String? = nil) {
                self.label = label
                self.description = description
            }
        }
        package var header: String?
        package var question: String
        package var options: [Option]

        package init(header: String? = nil, question: String, options: [Option]) {
            self.header = header
            self.question = question
            self.options = options
        }
    }

    package struct Arguments: Codable, Equatable, Sendable {
        package var file_path, path, content, old_string, new_string, command, description, prompt, plan, subagent_type: String?
        package var questions: [Question]?
        package var shell_id, agent_id, task, title: String?
        package var is_background: Bool?
        package var timeout: Int?

        package init(file_path: String? = nil, path: String? = nil, content: String? = nil, old_string: String? = nil, new_string: String? = nil, command: String? = nil, description: String? = nil, prompt: String? = nil, plan: String? = nil, subagent_type: String? = nil, questions: [Question]? = nil, shell_id: String? = nil, agent_id: String? = nil, task: String? = nil, title: String? = nil, is_background: Bool? = nil, timeout: Int? = nil) {
            self.file_path = file_path
            self.path = path
            self.content = content
            self.old_string = old_string
            self.new_string = new_string
            self.command = command
            self.description = description
            self.prompt = prompt
            self.plan = plan
            self.subagent_type = subagent_type
            self.questions = questions
            self.shell_id = shell_id
            self.agent_id = agent_id
            self.task = task
            self.title = title
            self.is_background = is_background
            self.timeout = timeout
        }
    }

    package init(offset: Int, total: Int, title: String? = nil, model: String? = nil, rows: [Row], textChunk: String? = nil, sessions: [ListedSession]? = nil) {
        self.offset = offset
        self.total = total
        self.title = title
        self.model = model
        self.rows = rows
        self.textChunk = textChunk
        self.sessions = sessions
    }
}

package protocol DevinChatReading: Sendable {
    func queryDevin(_ query: DevinSessionQuery) async throws -> DevinSessionPage
}

package extension DevinChatReading {
    func queryDevin(_ query: DevinSessionQuery) async throws -> DevinSessionPage {
        throw TransportError.hostFeatureUnavailable(feature: String(localized: "Devin Chat"))
    }
}
