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

package struct PiHostEvidence: Decodable {
    package struct Process: Decodable {
        package let pid: Int
        package let parent: Int
        package let name: String
        package let start: String
        package let environment: [String: String]
        package let files: [String]

        package init(
            pid: Int,
            parent: Int,
            name: String,
            start: String,
            environment: [String: String],
            files: [String]
        ) {
            self.pid = pid
            self.parent = parent
            self.name = name
            self.start = start
            self.environment = environment
            self.files = files
        }
    }

    package struct Scene: Decodable {
        package let name: String
        package let processes: [Process]

        package init(
            name: String,
            processes: [Process]
        ) {
            self.name = name
            self.processes = processes
        }
    }

    package struct Breadcrumb: Decodable {
        package let name: String
        package let text: String

        package init(
            name: String,
            text: String
        ) {
            self.name = name
            self.text = text
        }
    }

    package struct Breadcrumbs: Decodable {
        package let terminal: String
        package let states: [Breadcrumb]

        package init(
            terminal: String,
            states: [Breadcrumb]
        ) {
            self.terminal = terminal
            self.states = states
        }
    }

    package let scenes: [Scene]
    package let launchId: String?
    package let breadcrumbs: Breadcrumbs?
    package let sessionFiles: [String: SessionFile]

    package struct SessionFile: Decodable {
        package struct Header: Decodable {
            package let id: String
            package let cwd: String

            package init(
                id: String,
                cwd: String
            ) {
                self.id = id
                self.cwd = cwd
            }
        }

        package let header: Header

        package init(
            header: Header
        ) {
            self.header = header
        }
    }

    package func sessionFile(id: String) -> String? {
        sessionFiles.first { $0.value.header.id == id }?.key
    }

    package static func load(_ path: String) throws -> PiHostEvidence {
        try JSONDecoder().decode(PiHostEvidence.self, from: ChatFixture.data("host-evidence/\(path)"))
    }

    package func scene(_ name: String) throws -> Scene {
        guard let scene = scenes.first(where: { $0.name == name }) else {
            throw ChatFixture.Missing(path: "scene \(name)")
        }
        return scene
    }

    package func breadcrumb(_ name: String) throws -> Data {
        guard let state = breadcrumbs?.states.first(where: { $0.name == name }) else {
            throw ChatFixture.Missing(path: "breadcrumb \(name)")
        }
        return Data(state.text.utf8)
    }

    package static func terminal(
        events path: String, foregroundPid pid: Int, argv: [String]? = nil, labels: [String: String] = [:]
    ) throws -> HerdrCoreTerminalRecord {
        let lines = try ChatFixture.text("host-evidence/\(path)").split(separator: "\n")
        let events = try lines.map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
        func data(ofType type: String, where matches: (JSONValue) -> Bool = { _ in true }) throws -> JSONValue {
            for event in events {
                guard event["params"]?["type"]?.stringValue == type, let data = event["params"]?["data"], matches(data)
                else { continue }
                return data
            }
            throw ChatFixture.Missing(path: "\(type) event in \(path)")
        }
        guard case .object(var fields) = try data(ofType: "created") else {
            throw ChatFixture.Missing(path: "created event's fields in \(path)")
        }
        fields["pid"] = .number(Double(pid))
        fields["labels"] = .object(labels.mapValues(JSONValue.string))
        if let argv { fields["argv"] = .array(argv.map(JSONValue.string)) }
        fields["foreground"] = try data(ofType: "foreground") { $0["pid"] == .number(Double(pid)) }
        return try JSONDecoder().decode(HerdrCoreTerminalRecord.self, from: JSONEncoder().encode(JSONValue.object(fields)))
    }

    package init(
        scenes: [Scene],
        launchId: String?,
        breadcrumbs: Breadcrumbs?,
        sessionFiles: [String: SessionFile]
    ) {
        self.scenes = scenes
        self.launchId = launchId
        self.breadcrumbs = breadcrumbs
        self.sessionFiles = sessionFiles
    }
}
