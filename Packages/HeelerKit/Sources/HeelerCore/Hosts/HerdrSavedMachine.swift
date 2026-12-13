import Foundation

package struct HerdrSavedMachine: Hashable, Codable, Identifiable, Sendable {
    package struct TargetEndpoint: Equatable, Sendable {
        package let user: String?
        package let host: String
        package let port: Int?

        package init(user: String?, host: String, port: Int?) {
            self.user = user
            self.host = host
            self.port = port
        }
    }

    package let id: String
    package let label: String
    package let target: String
    package let session: String?
    package let enabled: Bool

    package init(
        id: String,
        label: String,
        target: String,
        session: String? = nil,
        enabled: Bool = true
    ) {
        self.id = id
        self.label = label
        self.target = target
        self.session = Self.normalizedSession(session)
        self.enabled = enabled
    }

    package var displayName: String {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? target : trimmed
    }

    package var targetServerKey: HostServerKey {
        HostServerKey(kind: .herdrTUI, name: session ?? "")
    }

    package var parsedTargetEndpoint: TargetEndpoint? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("ssh://"),
            let components = URLComponents(string: trimmed),
            let host = components.host, !host.isEmpty
        {
            let normalizedHost = Self.strippingBrackets(host).lowercased()
            let user = components.user.flatMap { $0.isEmpty ? nil : $0 }
            let port = components.port.flatMap { (1...65535).contains($0) ? $0 : nil }
            return TargetEndpoint(user: user, host: normalizedHost, port: port)
        }
        let user: String?
        let hostPart: String
        if let atIndex = trimmed.lastIndex(of: "@") {
            let rawUser = String(trimmed[..<atIndex])
            user = rawUser.isEmpty ? nil : rawUser
            hostPart = String(trimmed[trimmed.index(after: atIndex)...])
        } else {
            user = nil
            hostPart = trimmed
        }
        let normalizedHost = Self.strippingBrackets(hostPart).lowercased()
        guard !normalizedHost.isEmpty else { return nil }
        return TargetEndpoint(user: user, host: normalizedHost, port: nil)
    }

    package static func decodeList(from data: Data) -> [HerdrSavedMachine] {
        guard let rawItems = try? JSONDecoder().decode([RawItem].self, from: data) else {
            return []
        }
        var seen: Set<String> = []
        var result: [HerdrSavedMachine] = []
        for item in rawItems {
            guard let machine = item.validated() else { continue }
            if seen.insert(machine.id).inserted {
                result.append(machine)
            }
        }
        return result
    }

    private struct RawItem: Decodable {
        let id: String?
        let label: String?
        let target: String?
        let session: String?
        let enabled: Bool?

        func validated() -> HerdrSavedMachine? {
            guard let rawTarget = target?.trimmingCharacters(in: .whitespacesAndNewlines),
                SSHConfigResolutionScript.isValidTarget(rawTarget)
            else {
                return nil
            }
            let rawLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let finalLabel = rawLabel.isEmpty ? rawTarget : rawLabel
            let normalizedSession = HerdrSavedMachine.normalizedSession(session)
            let rawID = id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let finalID = rawID.isEmpty ? "\(rawTarget)|\(normalizedSession ?? "")|\(finalLabel)" : rawID
            return HerdrSavedMachine(
                id: finalID,
                label: finalLabel,
                target: rawTarget,
                session: normalizedSession,
                enabled: enabled ?? true)
        }
    }

    private static func normalizedSession(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "default", HerdrSessionName.isValid(trimmed) else {
            return nil
        }
        return trimmed
    }

    private static func strippingBrackets(_ value: String) -> String {
        if value.hasPrefix("["), value.hasSuffix("]"), value.count >= 2 {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}
