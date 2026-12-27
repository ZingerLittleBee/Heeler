import Foundation
import HeelerExtensionCore
import HeelerCore

/// The spaces and tabs the Herdr desktop app keeps in the core document
/// `herdr-app`, in the order it shows them. Heeler only reads this document:
/// the desktop app answers a conflicting write by replacing its own layout
/// (ADR 0032). Every field may be missing, as the app itself reads them, and
/// anything else in the document is ignored.
package struct HerdrCoreDesktopDocument: Equatable, Sendable {
    package static let name = "herdr-app"

    package struct Tab: Equatable, Sendable {
        package let id: String
        /// Empty: the desktop app calls it by its place in the space.
        package let name: String
        /// Its Terminals in the tree's order. Labels, not this, place a Terminal.
        package let terminals: [String]
        package let frames: [String: CGRect]
    }

    package struct Space: Equatable, Sendable {
        package let id: String
        /// Empty: the desktop app names it after its first Terminal's checkout.
        package let name: String
        package let folder: String
        package let tabs: [Tab]
    }

    package let spaces: [Space]

    package var terminalFrames: [String: CGRect] {
        spaces.lazy.flatMap(\.tabs).reduce(into: [:]) { frames, tab in
            frames.merge(tab.frames) { first, _ in first }
        }
    }

    /// Nil for a document nobody wrote, or one the desktop app could not read either.
    package init?(value: JSONValue) {
        guard case .object = value else { return nil }
        guard let listed = value["spaces"] else {
            spaces = []
            return
        }
        guard case .array(let spaces) = listed else { return nil }
        self.spaces = spaces.map { space in
            Space(
                id: space["id"]?.stringValue ?? "", name: space["name"]?.stringValue ?? "",
                folder: space["folder"]?.stringValue ?? "",
                tabs: Self.elements(space["tabs"]).map { tab in
                    Tab(
                        id: tab["id"]?.stringValue ?? "", name: tab["name"]?.stringValue ?? "",
                        terminals: tab["root"].map(Self.terminals) ?? [],
                        frames: tab["root"].map {
                            Self.frames(in: $0, filling: CGRect(x: 0, y: 0, width: 1, height: 1))
                        } ?? [:])
                })
        }
    }

    private static func elements(_ value: JSONValue?) -> [JSONValue] {
        guard case .array(let elements)? = value else { return [] }
        return elements
    }

    private static func weight(of node: JSONValue) -> Double {
        let weight: Double? =
            switch node["size"]?["weight"] {
            case .number(let value)?: Double(value)
            default: nil
            }
        guard let weight, weight.isFinite, weight > 0 else { return 1 }
        return weight
    }

    private static func frames(in node: JSONValue, filling frame: CGRect) -> [String: CGRect] {
        if let terminal = node["content"]?["terminal"]?.stringValue { return [terminal: frame] }
        let children = elements(node["children"])
        let total = children.reduce(0) { $0 + weight(of: $1) }
        guard total > 0, total.isFinite else { return [:] }
        let isColumn = node["type"]?.stringValue == "column"
        var offset = 0.0
        return children.reduce(into: [:]) { result, child in
            let share = weight(of: child) / total
            let part = isColumn
                ? CGRect(
                    x: frame.minX, y: frame.minY + frame.height * offset,
                    width: frame.width, height: frame.height * share)
                : CGRect(
                    x: frame.minX + frame.width * offset, y: frame.minY,
                    width: frame.width * share, height: frame.height)
            offset += share
            result.merge(frames(in: child, filling: part)) { first, _ in first }
        }
    }

    private static func terminals(in node: JSONValue) -> [String] {
        if let terminal = node["content"]?["terminal"]?.stringValue { return [terminal] }
        return elements(node["children"]).flatMap(terminals)
    }
}

/// What `doc.get` answers. A name never written reads as version 0 and a null
/// value, and a deleted document keeps its version.
package struct HerdrCoreDesktopDocumentRead: Equatable, Sendable {
    package let document: HerdrCoreDesktopDocument?
    package let version: Int
}

extension HerdrCoreTransport {
    /// One read of the desktop app's document from this core. No code path
    /// writes it.
    package func readDesktopDocument() async throws -> HerdrCoreDesktopDocumentRead {
        let result = try await call(
            "doc.get", params: .object(["name": .string(HerdrCoreDesktopDocument.name)]),
            isMutation: false)
        guard let version = HerdrCoreWire.integer(result["version"]) else {
            throw TransportError.malformedResponse(String(localized: "Herdr Core: A document read has no version."))
        }
        return HerdrCoreDesktopDocumentRead(
            document: result["value"].flatMap(HerdrCoreDesktopDocument.init(value:)),
            version: version)
    }
}
