import Foundation
import HeelerChatCore
import HeelerCore

package enum CodexRequestSource {
    package struct Hosting: Sendable {
        package var isNativeWindows: @Sendable () async -> Bool
        package var followed: @Sendable () async -> ConversationReference?
        package var socketPath: @Sendable () async throws -> String?
        package var openSocket: @Sendable (_ path: String) async throws -> any HostWebSocket

        package init(
            isNativeWindows: @escaping @Sendable () async -> Bool,
            followed: @escaping @Sendable () async -> ConversationReference?,
            socketPath: @escaping @Sendable () async throws -> String?,
            openSocket: @escaping @Sendable (_ path: String) async throws -> any HostWebSocket
        ) {
            self.isNativeWindows = isNativeWindows
            self.followed = followed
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
            guard await !hosting.isNativeWindows(), let followed = await hosting.followed(),
                followed.program == .codex
            else { return [] }
            if await availability.skips { throw TransportError.cancelled }
            do {
                guard let socketPath = try await path.value(maxAge: pathMaxAge, load: { try await hosting.socketPath() })
                else { return [] }
                let socket = try await hosting.openSocket(socketPath)
                return try await CodexRequest.open(thread: followed.sessionID.lowercased(), over: socket)
            } catch {
                if !Task.isCancelled { await availability.noteOff() }
                throw error
            }
        }
    }
}
