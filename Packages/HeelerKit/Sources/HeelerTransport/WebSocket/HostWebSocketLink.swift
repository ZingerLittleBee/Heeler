import Foundation
import HeelerCore

struct HostWebSocketLink: HostWebSocket {
    let link: WebSocketLink

    func send(_ text: String) async throws {
        try await link.send(text: text, priority: .interactive)
    }

    func receive() async throws -> String {
        while true {
            if case .text(let text) = try await link.receive() { return text }
        }
    }

    func close() async {
        await link.disconnect()
    }
}
