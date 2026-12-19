import Foundation

package protocol HostWebSocket: Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close() async
}
