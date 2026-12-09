import Foundation

package struct HerdrCoreSessionHint: Equatable, Sendable {
    package static let sessionLabel = "heeler.session"
    package static let pickLabel = "heeler.chat"

    package let session: String
    package let file: String?
    package let pid: Int
    package let start: String

    package init?(label: String) {
        guard let fields = try? JSONDecoder().decode(Fields.self, from: Data(label.utf8)), let start = fields.start
        else { return nil }
        session = fields.session
        file = fields.file
        pid = fields.pid
        self.start = start
    }

    private struct Fields: Decodable {
        let session: String
        let file: String?
        let pid: Int
        let start: String?
    }
}
