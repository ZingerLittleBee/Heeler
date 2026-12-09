import Foundation

import HeelerCore
import HeelerChatCore
import HeelerTransport
import HeelerExtensionCore
#if canImport(HeelerCoreTestSupport)
import HeelerCoreTestSupport
#endif
#if canImport(HeelerChatCoreTestSupport)
import HeelerChatCoreTestSupport
#endif

package struct HostEvidenceFixture: Decodable, Sendable {
    package struct Row: Decodable, Sendable {
        package var pid: Int
        package var parent: Int
        package var name: String
        package var start: String
        package var argv: [String]
        package var environment: [String: String]
        package var files: [String]

        package var process: ScriptedProcessTable.Process {
            ScriptedProcessTable.Process(
                pid: pid, parent: parent, name: name, start: start, environment: environment, argv: argv,
                openFiles: files)
        }

        package init(
            pid: Int,
            parent: Int,
            name: String,
            start: String,
            argv: [String],
            environment: [String: String],
            files: [String]
        ) {
            self.pid = pid
            self.parent = parent
            self.name = name
            self.start = start
            self.argv = argv
            self.environment = environment
            self.files = files
        }
    }

    package struct Scene: Decodable, Sendable {
        package var name: String
        package var record: JSONValue?
        package var processes: [Row]?
        package var secondTerminal: [Row]?
        package var files: [String: String]?
        package var agentProcess: Int?
        package var heldByAgentProcess: [String]?

        package init(
            name: String,
            record: JSONValue? = nil,
            processes: [Row]? = nil,
            secondTerminal: [Row]? = nil,
            files: [String: String]? = nil,
            agentProcess: Int? = nil,
            heldByAgentProcess: [String]? = nil
        ) {
            self.name = name
            self.record = record
            self.processes = processes
            self.secondTerminal = secondTerminal
            self.files = files
            self.agentProcess = agentProcess
            self.heldByAgentProcess = heldByAgentProcess
        }
    }

    package var version: String
    package var scenes: [Scene]
    package var files: [String: String]?
    package var launchIds: [String: String]?

    package static func named(_ path: String) throws -> HostEvidenceFixture {
        try JSONDecoder().decode(Self.self, from: ChatFixture.data("host-evidence/\(path).json"))
    }

    package struct MissingScene: Error, CustomStringConvertible {
        package let name: String
        package var description: String { "No scene \(name) in the recording" }

        package init(
            name: String
        ) {
            self.name = name
        }
    }

    package func scene(_ name: String) throws -> Scene {
        guard let scene = scenes.first(where: { $0.name == name }) else { throw MissingScene(name: name) }
        return scene
    }

    package init(
        version: String,
        scenes: [Scene],
        files: [String: String]? = nil,
        launchIds: [String: String]? = nil
    ) {
        self.version = version
        self.scenes = scenes
        self.files = files
        self.launchIds = launchIds
    }
}
