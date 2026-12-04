import Foundation

package protocol DroidForegroundReading: Sendable {
    func foregroundDroid(pid: String, start: String, home: String, cwd: String) async throws -> DroidForegroundSession?
}

package extension DroidForegroundReading {
    func foregroundDroid(pid: String, start: String, home: String, cwd: String) async throws -> DroidForegroundSession? { nil }
}

package struct DroidForegroundSession: Decodable, Sendable {
    package let session, file, controller, controllerStart: String

    package init(session: String, file: String, controller: String, controllerStart: String) {
        self.session = session
        self.file = file
        self.controller = controller
        self.controllerStart = controllerStart
    }

    package static func script(pid: String, start: String, home: String, cwd: String) -> Data {
        let arguments = [pid, start, home, cwd].map(HostHelperScript.quote).joined(separator: " ")
        guard let url = Bundle.main.url(forResource: "foreground-session", withExtension: "py", subdirectory: "droid"),
              let python = try? String(contentsOf: url, encoding: .utf8) else { return Data() }
        return Data(("exec python3 - " + arguments + " <<'HEELER_DROID'\n" + python + "\nHEELER_DROID\n").utf8)
    }
}
