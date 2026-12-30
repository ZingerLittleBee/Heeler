import Foundation

package struct RexEndpoint: Hashable, Sendable {
    package enum Scheme: String, Codable, Hashable, Sendable {
        case https
        case http

        package var defaultPort: Int {
            switch self {
            case .https: 443
            case .http: 80
            }
        }
    }

    package static let rexPort = 7297

    package let scheme: Scheme
    package let host: String
    package let port: Int

    package init(scheme: Scheme, host: String, port: Int) {
        self.scheme = scheme
        self.host = host
        self.port = port
    }

    package var authority: String {
        let host = host.contains(":") ? "[\(host)]" : host
        return port == scheme.defaultPort ? host : "\(host):\(port)"
    }

    package var editableAddress: String {
        scheme == .https ? authority : "http://\(authority)"
    }

    package var hasFullName: Bool {
        !host.contains(":") && host.contains(".") && host.contains(where: \.isLetter)
    }

    package var machineLabel: String {
        guard !host.contains(":"), host.contains(where: \.isLetter) else { return host }
        return host.split(separator: ".").first.map(String.init) ?? host
    }

    package static func scanned(_ text: String, tailnetDomains: [String]) -> RexEndpoint? {
        let isLink = text.lowercased().hasPrefix("https://")
        guard isLink || !text.contains("://"), let endpoint = candidates(for: text).first else { return nil }
        let isOnTailnet = TailnetAddress.matches(endpoint.host)
            || tailnetDomains.contains { endpoint.host.hasSuffix(".\($0.lowercased())") }
        return isOnTailnet ? endpoint : nil
    }

    package static func candidates(for text: String) -> [RexEndpoint] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else { return [] }
        let hasScheme = text.contains("://")
        guard let components = URLComponents(string: hasScheme ? text : "https://\(text)"),
            let scheme = components.scheme.flatMap({ Scheme(rawValue: $0.lowercased()) }),
            components.user == nil, components.password == nil,
            components.query == nil, components.fragment == nil,
            components.path.isEmpty || components.path == "/",
            var host = components.host?.lowercased()
        else { return [] }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { return [] }
        if let port = components.port {
            guard (1...65535).contains(port) else { return [] }
            let schemes: [Scheme] = hasScheme ? [scheme] : [.https, .http]
            return schemes.map { RexEndpoint(scheme: $0, host: host, port: port) }
        }
        if hasScheme {
            return [RexEndpoint(scheme: scheme, host: host, port: scheme.defaultPort)]
        }
        return [
            RexEndpoint(scheme: .https, host: host, port: Scheme.https.defaultPort),
            RexEndpoint(scheme: .https, host: host, port: rexPort),
            RexEndpoint(scheme: .http, host: host, port: rexPort),
        ]
    }
}
