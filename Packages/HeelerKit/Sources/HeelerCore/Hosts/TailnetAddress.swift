import Foundation

package enum TailnetAddress {
    package static func matches(_ address: String) -> Bool {
        let address = address.trimmingCharacters(in: CharacterSet(charactersIn: "[]. ")).lowercased()
        if address.hasSuffix(".ts.net") || address.hasPrefix("fd7a:115c:a1e0:") { return true }
        let octets = address.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard octets.count == 4, octets.allSatisfy({ $0 != nil }), octets[0] == 100, let second = octets[1]
        else { return false }
        return (64...127).contains(second)
    }
}
