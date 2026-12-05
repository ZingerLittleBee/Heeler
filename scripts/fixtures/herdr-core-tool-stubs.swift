// What the Windows branches of the herdr-core scripts need from the app's transport
// sources, for tool tests that compile those scripts with no app around them. These
// tests run only the POSIX forms; the Windows ones are tested in the app.

package enum HostPlatform: Sendable, Equatable {
    case posix
    case nativeWindows
}

package enum PowerShellCommand {
    package static let streamMarker = "__HEELER_STREAM_READY__"
    package static func encoded(_ script: String, loadingProfile: Bool = false) -> String { script }
    package static func literal(_ value: String) -> String { value }
}

package enum RemoteHostPath {
    package static func isWindowsAbsolute(_ path: String) -> Bool { false }
}
