import Foundation
import Synchronization

package struct SSHDiagnosticEvent: Codable, Sendable, Equatable, Identifiable {
    package let id: UInt64
    package let timestamp: Date
    package let message: String

    package init(id: UInt64, timestamp: Date, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.message = message
    }
}

package enum SSHDiagnosticRedactor {
    private struct Rule: Sendable {
        let regex: NSRegularExpression
        let template: String
    }

    private static let rules: [Rule] = {
        let specs: [(String, String)] = [
            (
                #"(?i)(Host command budget\s+[^\n:]+?\s+expired:\s*).+"#,
                "$1<redacted-command>"
            ),
            (
                #"-----BEGIN [A-Z0-9 ]+-----[\s\S]*?-----END [A-Z0-9 ]+-----"#,
                "<redacted-key>"
            ),
            (
                #"\b(?:ssh-(?:rsa|ed25519|dss)|ecdsa-sha2-nistp(?:256|384|521)|sk-(?:ssh-ed25519|ecdsa-sha2-nistp256)@openssh\.com)\s+[A-Za-z0-9+/=]{16,}(?:\s+[^\s,;\]\)]+)?"#,
                "<redacted-key>"
            ),
            (
                #"\b(?:ssh|sftp|https?|wss?|tcp|udp)://[^\s,;\]\)'"]+"#,
                "<redacted-url>"
            ),
            (
                #"(handshake with\s+)(?:\[[^\]]+\]|[^\s,;\]\):]+)(:\d+)?"#,
                "$1<redacted-host>$2"
            ),
            (
                #"(direct-tcpip(?:\s+stream)?\s+open to\s+)(?:\[[^\]]+\]|[^\s,;\]\):]+)(:\d+)?"#,
                "$1<redacted-host>$2"
            ),
            (
                #"(\bover\s+overlay\s+)[^,\[\n]+?(?=\s*(?:\[|,|\s+failed\b|\s+timed out\b|$))"#,
                "$1<redacted-network>"
            ),
            (
                #"(stream-local\s+(?:exchange|open)\s+on\s+)[^\s,;\]\)]+(?:\s+[^\s,;\]\)]+)*?(?=\s*(?:,|\[|\s+failed\b|\s+timed out\b|$))"#,
                "$1<redacted-path>"
            ),
            (
                #"(?i)\b(Bearer|Basic)\s+[A-Za-z0-9._~+/=-]+"#,
                "$1 <redacted-token>"
            ),
            (
                #"(?i)\b(password|passphrase|secret|token|api[_-]?key|auth(?:orization)?|private[_-]?key|credential|user(?:name)?|host(?:name)?|identity(?:file)?)\s*([=:])\s*(?:"[^"]*"|'[^']*'|[^\s,;\]\)]+)"#,
                "$1$2<redacted>"
            ),
            (
                #"\b(?:ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9_]{12,}\b"#,
                "<redacted-token>"
            ),
            (
                #"\bgithub_pat_[A-Za-z0-9_]{12,}\b"#,
                "<redacted-token>"
            ),
            (
                #"\btskey-[A-Za-z0-9-]{8,}\b"#,
                "<redacted-token>"
            ),
            (
                #"\bsk-[A-Za-z0-9_-]{12,}\b"#,
                "<redacted-token>"
            ),
            (
                #"\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#,
                "<redacted-token>"
            ),
            (
                #"(?<!negotiated_hostkey=)(?<!negotiated_kex=)\b[A-Za-z0-9._%+-]+@(?!openssh\.com\b)[A-Za-z0-9][A-Za-z0-9.-]*\b"#,
                "<redacted-user>@<redacted-host>"
            ),
            (
                #"\[(?:[0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}(?:%[A-Za-z0-9._-]+)?\]"#,
                "[<redacted-ip>]"
            ),
            (
                #"(?<![A-Za-z0-9:])(?:[0-9A-Fa-f]{1,4}:)*::(?:[0-9A-Fa-f]{1,4}:)*[0-9A-Fa-f]{0,4}(?![A-Za-z0-9:])"#,
                "<redacted-ip>"
            ),
            (
                #"(?<![A-Za-z0-9:])(?:[0-9A-Fa-f]{1,4}:){3,7}[0-9A-Fa-f]{1,4}(?![A-Za-z0-9:])"#,
                "<redacted-ip>"
            ),
            (
                #"(?<![0-9.])(?:\d{1,3}\.){3}\d{1,3}(?![0-9.])"#,
                "<redacted-ip>"
            ),
            (
                #"(?<![A-Za-z0-9_])~/[^\s,;\]\)'"]+"#,
                "<redacted-path>"
            ),
            (
                #"\b[A-Za-z]:\\[^\s,;\]\)'"]+"#,
                "<redacted-path>"
            ),
            (
                #"(?<=^|[\s"'=(:,])/(?:Users|home|var|private|tmp|etc|opt|root|Volumes|mnt|srv|run|Library|Applications|System)/[^\s,;\]\)'"]*"#,
                "<redacted-path>"
            ),
            (
                #"(?<=^|[\s"'=(:,])/(?:[A-Za-z0-9._-]+/)+[A-Za-z0-9._-]+"#,
                "<redacted-path>"
            ),
        ]
        return specs.compactMap { pattern, template in
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            return Rule(regex: regex, template: template)
        }
    }()

    package static func redact(_ message: String, maxLength: Int = 2048) -> String {
        var result = message
        for rule in rules {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = rule.regex.stringByReplacingMatches(
                in: result, options: [], range: range, withTemplate: rule.template)
        }
        result = result
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let limit = max(32, maxLength)
        if result.count > limit {
            let suffix = "...<truncated>"
            let prefixCount = max(0, limit - suffix.count)
            result = String(result.prefix(prefixCount)) + suffix
        }
        return result
    }

    package static func redactJSONData(_ data: Data) -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return data
        }
        let redacted = redactJSONValue(object)
        guard JSONSerialization.isValidJSONObject(redacted),
              let encoded = try? JSONSerialization.data(
                withJSONObject: redacted, options: [.sortedKeys, .withoutEscapingSlashes])
        else {
            return data
        }
        return encoded
    }

    private static func redactJSONValue(_ value: Any) -> Any {
        if let string = value as? String {
            return redact(string, maxLength: 16_384)
        }
        if let array = value as? [Any] {
            return array.map(redactJSONValue)
        }
        if let dictionary = value as? [String: Any] {
            var copy: [String: Any] = Dictionary(minimumCapacity: dictionary.count)
            for (key, item) in dictionary {
                copy[key] = redactJSONValue(item)
            }
            return copy
        }
        return value
    }
}

package final class DiagnosticsRingBuffer: Sendable {
    package static let defaultCapacity = 500
    package static let shared = DiagnosticsRingBuffer()

    private struct State: Sendable {
        var storage: [SSHDiagnosticEvent?]
        var head: Int = 0
        var count: Int = 0
        var nextID: UInt64 = 1
        var totalRecorded: UInt64 = 0

        init(capacity: Int) {
            self.storage = Array(repeating: nil, count: capacity)
        }
    }

    package let capacity: Int
    private let state: Mutex<State>
    private let now: @Sendable () -> Date

    package init(
        capacity: Int = DiagnosticsRingBuffer.defaultCapacity,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        let clamped = max(1, capacity)
        self.capacity = clamped
        self.state = Mutex(State(capacity: clamped))
        self.now = now
    }

    @discardableResult
    package func record(rawMessage: String, at timestamp: Date? = nil) -> SSHDiagnosticEvent {
        let redacted = SSHDiagnosticRedactor.redact(rawMessage)
        let eventTime = timestamp ?? now()
        return state.withLock { state in
            let event = SSHDiagnosticEvent(id: state.nextID, timestamp: eventTime, message: redacted)
            state.nextID &+= 1
            state.totalRecorded &+= 1
            if state.count < capacity {
                let writeIndex = (state.head + state.count) % capacity
                state.storage[writeIndex] = event
                state.count += 1
            } else {
                state.storage[state.head] = event
                state.head = (state.head + 1) % capacity
            }
            return event
        }
    }

    package func snapshot() -> [SSHDiagnosticEvent] {
        state.withLock { state in
            guard state.count > 0 else { return [] }
            var events: [SSHDiagnosticEvent] = []
            events.reserveCapacity(state.count)
            for offset in 0..<state.count {
                let index = (state.head + offset) % capacity
                if let event = state.storage[index] {
                    events.append(event)
                }
            }
            return events
        }
    }

    package var count: Int {
        state.withLock { $0.count }
    }

    package var totalRecorded: UInt64 {
        state.withLock { $0.totalRecorded }
    }

    package var droppedCount: UInt64 {
        state.withLock { state in
            let retained = UInt64(state.count)
            return state.totalRecorded >= retained ? state.totalRecorded - retained : 0
        }
    }

    package func clear() {
        state.withLock { state in
            state.storage = Array(repeating: nil, count: capacity)
            state.head = 0
            state.count = 0
            state.totalRecorded = 0
        }
    }

    package func formattedText() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return snapshot()
            .map { "[\(formatter.string(from: $0.timestamp))] #\($0.id) \($0.message)" }
            .joined(separator: "\n")
    }
}
