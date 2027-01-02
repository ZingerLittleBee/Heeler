import HeelerExtensionCore

package struct GrokStoreValue: Sendable, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByDictionaryLiteral
{
    package let json: JSONValue

    package init(_ json: JSONValue) { self.json = json }

    package init(stringLiteral value: String) { json = .string(value) }

    package init(booleanLiteral value: Bool) { json = .bool(value) }

    package init(dictionaryLiteral elements: (String, GrokStoreValue)...) {
        json = .object(Dictionary(elements.map { ($0, $1.json) }, uniquingKeysWith: { $1 }))
    }

    package static func string(_ value: String) -> Self { Self(.string(value)) }
    package static func bool(_ value: Bool) -> Self { Self(.bool(value)) }
    package static func number(_ value: some BinaryInteger) -> Self { Self(.number(Double(value))) }
    package static func array(_ values: [Self]) -> Self { Self(.array(values.map(\.json))) }
    package static func object(_ fields: [String: Self]) -> Self { Self(.object(fields.mapValues(\.json))) }
}
