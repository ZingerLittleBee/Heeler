import Foundation
import Observation
import HeelerExtensionCore
import HeelerCore

package enum HerdrCoreWindowsExtensions {
    package static let fileName = "heeler-session.js"
    package static let bundlePath = "extensions/\(fileName)"

    package static func folders(home: String, profiles: [String]) -> [String] {
        let home = home.hasSuffix("\\") ? String(home.dropLast()) : home
        return [#"\.pi\agent\extensions"#, #"\.omp\agent\extensions"#].map { home + $0 }
            + profiles.sorted().map { home + #"\.omp\profiles\"# + $0 + #"\agent\extensions"# }
    }

    package static func isProfileName(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-z0-9][a-z0-9._-]{0,63}/) != nil && !name.hasSuffix(".") && name != "default"
    }

    package static func writeParams(folder: String, contents: Data) -> JSONValue {
        .object([
            "path": .string(folder + #"\"# + fileName),
            "data": .string(contents.base64EncodedString()),
        ])
    }
}

@MainActor
@Observable
package final class HeelersExtensionFlow: Identifiable {
    package enum Phase: Equatable {
        case locating
        case ready(folders: [String])
        case writing(folders: [String])
        case written(folders: [String])
        case failed(String)
    }

    package private(set) var phase = Phase.locating
    package let readyFooter: String?
    private let locate: @MainActor () async throws -> [String]
    private let write: @MainActor ([String]) async throws -> Void

    package init(
        readyFooter: String? = nil,
        locate: @escaping @MainActor () async throws -> [String],
        write: @escaping @MainActor ([String]) async throws -> Void
    ) {
        self.readyFooter = readyFooter
        self.locate = locate
        self.write = write
    }

    package func load() async {
        phase = .locating
        do {
            phase = .ready(folders: try await locate())
        } catch where HarnessConfigEditMessage.isCancellation(error) {
            phase = .locating
        } catch {
            phase = .failed(Self.message(for: error))
        }
    }

    package func confirm() async {
        guard case .ready(let folders) = phase else { return }
        phase = .writing(folders: folders)
        do {
            try await write(folders)
            phase = .written(folders: folders)
        } catch {
            phase = .failed(Self.message(for: error))
        }
    }

    private static func message(for error: any Error) -> String {
        (error as? TransportError)?.presentation.message ?? String(localized: "Heeler couldn't add the extension. Nothing more was written.")
    }
}

