import Foundation
import HeelerCore

package enum SSHConfigResolver {
    package static func resolve(
        target: String,
        over connection: any ServerKindDetectionConnection,
        nonce: String = UUID().uuidString
    ) async throws -> SSHConfigResolution {
        let platform = try await connection.corePlatform()
        let result: GitExecResult
        if platform == .nativeWindows {
            let command = try SSHConfigResolutionScript.windowsCommand(target: target, nonce: nonce)
            result = try await connection.runWindowsCommand(command, for: .serverKindDetection)
        } else {
            let script = try SSHConfigResolutionScript.script(target: target, nonce: nonce)
            result = try await connection.runServerKindDetection(script)
        }
        guard result.exitStatus == 0 else {
            throw SSHConfigResolutionError.commandFailed(exitStatus: result.exitStatus)
        }
        return try SSHConfigResolutionScript.parse(stdout: result.stdout, nonce: nonce)
    }
}
