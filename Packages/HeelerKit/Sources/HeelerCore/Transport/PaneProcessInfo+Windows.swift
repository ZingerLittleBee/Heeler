import Foundation
import HeelerExtensionCore

package extension PaneProcessInfo {
    var namingWindowsPrograms: PaneProcessInfo {
        PaneProcessInfo(
            paneID: paneID,
            foregroundProcessGroupID: foregroundProcessGroupID,
            foregroundProcesses: foregroundProcesses?.map { process in
                PaneProcessInfoProcess(
                    name: HostProcessReader.windowsProgramName(process.name),
                    pid: process.pid,
                    argv: process.argv.map { $0.prefix(1).map(Self.programPath) + $0.dropFirst() },
                    argv0: process.argv0.map(Self.programPath),
                    cmdline: process.cmdline,
                    cwd: process.cwd)
            },
            shellPid: shellPid,
            tty: tty)
    }

    private static func programPath(_ path: String) -> String {
        HostProcessReader.windowsProgramName(path.replacingOccurrences(of: "\\", with: "/"))
    }
}
