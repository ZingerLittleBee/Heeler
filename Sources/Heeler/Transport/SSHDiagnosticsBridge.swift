import Foundation
import HeelerCore
import HeelerSSH
import Synchronization

enum SSHDiagnosticsBridge {
    private static let token = Mutex<SSHDiagnostics.SinkToken?>(nil)

    static func install(into buffer: DiagnosticsRingBuffer = .shared) {
        token.withLock { current in
            guard current == nil else { return }
            current = SSHDiagnostics.addSink { message in
                buffer.record(rawMessage: message)
            }
        }
    }

    static func uninstall() {
        let removed = token.withLock { current -> SSHDiagnostics.SinkToken? in
            let existing = current
            current = nil
            return existing
        }
        if let removed {
            SSHDiagnostics.removeSink(removed)
        }
    }
}
