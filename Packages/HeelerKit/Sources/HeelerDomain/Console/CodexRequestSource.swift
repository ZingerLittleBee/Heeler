import Foundation
import HeelerChatCore
import HeelerCore

package enum CodexRequestSource {
    package struct Hosting: Sendable {
        package var isNativeWindows: @Sendable () async -> Bool
        package var followed: @Sendable () async -> ConversationReference?
        package var isBlocked: @Sendable () async -> Bool
        package var socketPath: @Sendable () async throws -> String?
        package var openSocket: @Sendable (_ path: String) async throws -> any HostWebSocket

        package init(
            isNativeWindows: @escaping @Sendable () async -> Bool,
            followed: @escaping @Sendable () async -> ConversationReference?,
            isBlocked: @escaping @Sendable () async -> Bool = { false },
            socketPath: @escaping @Sendable () async throws -> String?,
            openSocket: @escaping @Sendable (_ path: String) async throws -> any HostWebSocket
        ) {
            self.isNativeWindows = isNativeWindows
            self.followed = followed
            self.isBlocked = isBlocked
            self.socketPath = socketPath
            self.openSocket = openSocket
        }
    }

    package static func reader(
        _ hosting: Hosting, retryAfter: Duration = .seconds(10), pathMaxAge: Duration = .seconds(30)
    ) -> @Sendable () async throws -> [AgentRequest.Open] {
        let path = AgentRequest.Remembered<String>()
        let availability = AgentRequest.Availability(retryAfter: retryAfter)
        return {
            guard await !hosting.isNativeWindows() else { return [] }
            let followed = await hosting.followed()
            if let followed {
                guard followed.program == .codex else { return [] }
            } else {
                guard await hosting.isBlocked() else { return [] }
            }
            if await availability.skips { throw TransportError.cancelled }
            do {
                guard let socketPath = try await path.value(maxAge: pathMaxAge, load: { try await hosting.socketPath() })
                else { return [] }
                let socket = try await hosting.openSocket(socketPath)
                let open = try await CodexRequest.open(thread: followed?.sessionID.lowercased(), over: socket)
                if followed == nil, open.isEmpty { await availability.noteOff() }
                return open
            } catch {
                if !Task.isCancelled { await availability.noteOff() }
                throw error
            }
        }
    }
}
