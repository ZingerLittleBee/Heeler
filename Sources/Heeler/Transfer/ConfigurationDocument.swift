import Foundation
import SwiftUI
import UniformTypeIdentifiers
import HeelerDomain

extension UTType {
    static let heelerConfiguration = UTType(
        exportedAs: ConfigurationSnapshot.contentTypeIdentifier,
        conformingTo: .json)
}

struct ConfigurationDocument: FileDocument, Sendable {
    static let readableContentTypes: [UTType] = [.heelerConfiguration, .json]

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw ConfigurationTransferError.malformedData
        }
        guard data.count <= ConfigurationSnapshot.maximumFileBytes else {
            throw ConfigurationTransferError.fileTooLarge(limitBytes: ConfigurationSnapshot.maximumFileBytes)
        }
        self.data = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }

    static func suggestedFilename(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "heeler-settings-\(formatter.string(from: date)).\(ConfigurationSnapshot.fileExtension)"
    }
}
