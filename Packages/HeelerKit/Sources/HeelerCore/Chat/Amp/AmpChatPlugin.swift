import CryptoKit
import Foundation
import HeelerExtensionCore

/// The local Amp CLI's plugin protocol. Each load has a fresh instance and
/// each focus change advances the revision, even when returning to a thread.
package struct AmpPluginRecord: Codable, Equatable, Sendable {
    package let version: Int
    package var contentRevision: Int? = nil
    package let pid: Int
    package let start: String
    package let uid: UInt32
    package let instance: UUID

    package var socket: String { "/tmp/heeler-amp-\(uid)/\(instance.uuidString.lowercased()).sock" }

    package init(version: Int, contentRevision: Int? = nil, pid: Int, start: String, uid: UInt32, instance: UUID) {
        self.version = version
        self.contentRevision = contentRevision
        self.pid = pid
        self.start = start
        self.uid = uid
        self.instance = instance
    }
}

package struct AmpChatBinding: Codable, Equatable, Sendable {
    package let version: Int
    package let instance: UUID
    package let revision: Int
    package let thread: String?
    package let pid: Int
    package let start: String

    package init(version: Int, instance: UUID, revision: Int, thread: String?, pid: Int, start: String) {
        self.version = version
        self.instance = instance
        self.revision = revision
        self.thread = thread
        self.pid = pid
        self.start = start
    }
}

package struct AmpChatTarget: Equatable, Sendable {
    package let record: AmpPluginRecord
    package let binding: AmpChatBinding

    package init(record: AmpPluginRecord, binding: AmpChatBinding) {
        self.record = record
        self.binding = binding
    }
}

package struct AmpChatRequest: Encodable, Sendable {
    package var version = 1
    package let op: String
    package var instance: String?
    package var revision: Int?
    package var thread: String?
    package var offset: Int?
    package var limit: Int?
    package var fullText: Bool?
    package var expandedCall: String?
    package var requestID: UUID?
    package var text: String?

    package init(_ op: String, target: AmpChatTarget? = nil) {
        self.op = op
        instance = target?.record.instance.uuidString.lowercased()
        revision = target?.binding.revision
        thread = target?.binding.thread
    }
}

package struct AmpChatReply: Decodable, Sendable {
    package let binding: AmpChatBinding?
    package let page: AmpChatPage?
    package let sent: Bool?
    package let error: String?

    package init(binding: AmpChatBinding?, page: AmpChatPage?, sent: Bool?, error: String?) {
        self.binding = binding
        self.page = page
        self.sent = sent
        self.error = error
    }
}

package struct AmpChatPage: Decodable, Sendable {
    package let offset: Int
    package let total: Int
    package let rows: [Row]

    package struct Row: Codable, Equatable, Sendable {
        package let id: String
        package let role: String
        package let createdAt: String?
        package let end: String?
        package var blocks: [Block]

        package init(id: String, role: String, createdAt: String?, end: String?, blocks: [Block]) {
            self.id = id
            self.role = role
            self.createdAt = createdAt
            self.end = end
            self.blocks = blocks
        }
    }

    package struct Block: Codable, Equatable, Sendable {
        package let type: String
        package var text: String?
        package let call: String?
        package let name: String?
        package let status: String?
        package var truncated: Bool? = nil

        package var outputPreview: ChatToolPreview {
            var preview = ChatToolPreview(capping: text ?? "")
            if truncated == true { preview.isTruncated = true }
            return preview
        }

        package init(type: String, text: String? = nil, call: String?, name: String?, status: String?, truncated: Bool? = nil) {
            self.type = type
            self.text = text
            self.call = call
            self.name = name
            self.status = status
            self.truncated = truncated
        }
    }

    package init(offset: Int, total: Int, rows: [Row]) {
        self.offset = offset
        self.total = total
        self.rows = rows
    }
}

package enum AmpChatProblem: Error, Equatable, Sendable {
    case missing, update, reload, noThread, changed, incompatible, unidentified, conflict, unreachable, readOnly

    package var explanation: String {
        switch self {
        case .readOnly: String(localized: "Read this Amp thread in Chat. Use its terminal to send messages or answer requests.")
        case .missing: String(localized: "Install Heeler’s plugin on the Host to read the thread open in this Amp terminal.")
        case .update: String(localized: "Update Heeler’s Amp plugin on this Host to read complete messages and tool output.")
        case .reload: String(localized: "Make sure Heeler’s plugin is enabled in the Amp terminal. Press Ctrl+O, search for reload, choose Plugins › Reload, then check again here.")
        case .noThread: String(localized: "Start or open a thread in this Amp terminal. Chat will follow it here.")
        case .changed: String(localized: "The Amp terminal changed threads or reloaded its plugin. Check the current conversation before sending.")
        case .incompatible: String(localized: "This Amp plugin uses a different protocol version.")
        case .unidentified: String(localized: "Heeler could not identify the foreground Amp process and its configuration on this Host.")
        case .conflict: String(localized: "A different file already occupies the plugin path. Check it on the Host before installing.")
        case .unreachable: String(localized: "Heeler could not reach the Amp plugin over SSH. Check that Amp is running and the SSH server allows Unix socket forwarding.")
        }
    }
}

package protocol AmpChatHost: Sendable {
    func exchangeAmpChat(_ request: AmpChatRequest, record: AmpPluginRecord) async throws -> AmpChatReply
    func installAmpChatPlugin(in directory: String, replacing previous: Data?) async throws
}

package extension AmpChatHost {
    func exchangeAmpChat(_ request: AmpChatRequest, record: AmpPluginRecord) async throws -> AmpChatReply {
        throw AmpChatProblem.unreachable
    }
    func installAmpChatPlugin(in directory: String, replacing previous: Data?) async throws { throw AmpChatProblem.unreachable }
}

package struct AmpPluginLocation: Identifiable, Equatable, Sendable {
    package var id: String { [serverInstance, String(pid), start, directory].compactMap { $0 }.joined(separator: ":") }
    package let pid: Int
    package let start: String
    package let home: String
    package let directory: String
    package let serverInstance: String?
    package var recordPath: String { "\(home)/.local/state/heeler/amp/\(pid).json" }
    package var pluginPath: String { "\(directory)/heeler-chat.js" }

    package static func bundledContents() throws -> Data {
        guard let url = HeelerBundledScript.url(subdirectory: "amp", name: "heeler-chat", extension: "js") else {
            throw AmpChatProblem.incompatible
        }
        return try Data(contentsOf: url)
    }

    package static func foreground(_ info: PaneProcessInfo) -> Int? {
        let matches = (info.foregroundProcesses ?? []).filter {
            $0.pid > 0 && ($0.name == "amp" || $0.argv0?.split(separator: "/").last == "amp")
        }
        return matches.count == 1 ? matches.first?.pid : nil
    }

    package init?(pid: Int, facts: HostProcessReader.Facts, serverInstance: String? = nil) {
        guard case .value(let start) = facts.start,
            case .value(let home) = facts.variables["HOME"], RemoteFilePath.isAcceptable(home)
        else { return nil }
        let root: String
        switch facts.variables["XDG_CONFIG_HOME"] {
        case .unset, .value(""): root = home + "/.config"
        case .value(let path) where RemoteFilePath.isAcceptable(path): root = path
        default: return nil
        }
        self.pid = pid
        self.serverInstance = serverInstance
        self.start = start
        self.home = home
        directory = (root as NSString).appendingPathComponent("amp/plugins")
    }

    package static func installScript(directory: String, contents: String, replacing previous: Data? = nil) throws -> Data {
        guard RemoteFilePath.isAcceptable(directory), directory.hasSuffix("/amp/plugins"),
            !contents.isEmpty else { throw AmpChatProblem.unidentified }
        let update = previous.map { bytes in
            """
            if [ ! -L "$dest" ] && [ -f "$dest" ] && printf '%s' \(HostHelperScript.quote(String(decoding: bytes, as: UTF8.self))) | cmp -s - "$dest"; then
                mv -f "$tmp" "$dir/"
                exit 0
            fi
            """
        } ?? ""
        let script = """
            set -eu
            umask 077
            dir=\(HostHelperScript.quote(directory))
            dest="$dir/heeler-chat.js"
            mkdir -p "$dir"
            stage=$(mktemp -d "$dir/.heeler-chat.XXXXXXXX")
            tmp="$stage/heeler-chat.js"
            trap 'rm -f "$tmp"; rmdir "$stage"' EXIT
            printf '%s' \(HostHelperScript.quote(contents)) > "$tmp"
            if ln "$tmp" "$dir" 2>/dev/null; then exit 0; fi
            if [ ! -L "$dest" ] && [ -f "$dest" ] && cmp -s "$tmp" "$dest"; then exit 0; fi
            \(update)
            exit 73
            """
        return Data(script.utf8)
    }
}
