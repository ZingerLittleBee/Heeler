import Foundation
import HeelerCore

package extension DevinSession {
    static func target(root: String, members: [String], facts: [String: HostProcessReader.Facts],
                       directory: String, scope: String, files: ChatHostFiles) async throws -> DroidDialogTarget? {
        guard let client = facts[root], client.name == "devin", case .value(let birth) = client.start,
              case .value(let args) = client.arguments, args.isDisjoint(with: ["acp", "--cloud", "daemon", "--process-model=daemon"]),
              RemoteFilePath.isAcceptable(directory) else { return nil }
        let children = members.filter { facts[$0]?.parent == root && facts[$0]?.name == "devin" }
        let startup = DroidDialogTarget(scope: scope, pid: root, start: birth, directory: directory, sessionID: nil)
        guard !children.isEmpty else { return startup }
        guard children.count == 1, let pid = children.first, let writer = facts[pid],
              case .value(let arguments) = writer.arguments, arguments.contains("acp"), arguments.contains("--process-model=in-process"),
              case .value(let paths) = writer.openFiles, case .value(let writerBirth) = writer.start else { return nil }
        let locks = Set(paths.filter { $0.contains("/devin/cli/session_locks/") && $0.hasSuffix(".lock") })
        guard !locks.isEmpty else { return startup }
        guard locks.count == 1, let lock = locks.first, RemoteFilePath.isAcceptable(lock) else { return nil }
        let name = (lock as NSString).lastPathComponent
        let folder = (lock as NSString).deletingLastPathComponent
        guard folder.hasSuffix("/devin/cli/session_locks"), let session = id(String(name.dropLast(5))) else { return nil }
        let owner = try await files.read(.init(path: lock, offset: 0, maxBytes: 64))
        guard owner.data == Data((pid + "\n").utf8) else { return nil }
        return .init(scope: scope + "/" + root + "/" + birth, pid: pid, start: writerBirth, directory: directory,
                     sessionID: session, transcriptFolder: (folder as NSString).deletingLastPathComponent)
    }
}
