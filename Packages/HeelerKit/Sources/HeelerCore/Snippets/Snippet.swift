import Foundation

package enum SnippetValidationError: Error, Equatable {
    case emptyBody
    case bodyTooLong(limit: Int)
    case unsupportedControlCharacters
}

/// A phrase the user writes once and reuses. `title` is optional: most
/// Snippets are short enough to be their own name, and only long templates
/// need one.
package struct Snippet: Identifiable, Hashable, Codable, Sendable {
    package static let bodyCharacterLimit = 4_000

    package let id: UUID
    package var title: String
    package var body: String

    private init(id: UUID, title: String, body: String) {
        self.id = id
        self.title = title
        self.body = body
    }

    /// The only way to build a Snippet. Normalisation and the character
    /// policy live here rather than at send time, so a Snippet that exists is
    /// a Snippet that is safe to send — the user finds out at the editor,
    /// where they can still fix it, not at the moment they tap it.
    package static func make(id: UUID = UUID(), title: String, body: String) throws -> Snippet {
        let normalizedBody = TerminalTextSafety.normalizingNewlines(body)
        guard !normalizedBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SnippetValidationError.emptyBody
        }
        guard normalizedBody.count <= bodyCharacterLimit else {
            throw SnippetValidationError.bodyTooLong(limit: bodyCharacterLimit)
        }
        guard TerminalTextSafety.containsOnlySafeScalars(normalizedBody) else {
            throw SnippetValidationError.unsupportedControlCharacters
        }
        return Snippet(
            id: id,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            body: normalizedBody)
    }

    package var displayTitle: String {
        Self.collapsedForDisplay(title.isEmpty ? body : title)
    }

    package var displaySubtitle: String? {
        title.isEmpty ? nil : Self.collapsedForDisplay(body)
    }

    private static func collapsedForDisplay(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
