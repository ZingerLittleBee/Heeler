import Foundation

package struct SSHConfigResolution: Equatable, Sendable {
    package let hostname: String
    package let port: Int
    package let user: String
    package let proxyJump: String?
    package let proxyCommand: String?

    package init(
        hostname: String,
        port: Int = 22,
        user: String = "",
        proxyJump: String? = nil,
        proxyCommand: String? = nil
    ) {
        self.hostname = hostname
        self.port = port
        self.user = user
        self.proxyJump = proxyJump
        self.proxyCommand = proxyCommand
    }
}

package enum SSHConfigResolutionError: Error, Equatable, Sendable {
    case invalidTarget
    case sshNotAvailable
    case commandFailed(exitStatus: Int32)
    case malformedOutput
    case missingHostname
}

package enum SSHConfigResolutionScript {
    package static func isValidTarget(_ target: String) -> Bool {
        guard !target.isEmpty, !target.hasPrefix("-") else { return false }
        return target.unicodeScalars.allSatisfy { scalar in
            scalar.value > 0x20 && scalar.value != 0x7F
        }
    }

    package static func script(target: String, nonce: String) throws -> Data {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidTarget(trimmed) else { throw SSHConfigResolutionError.invalidTarget }
        let quotedTarget = posixSingleQuoted(trimmed)
        let body = """
            printf '\\n%s ssh-config begin\\n' '\(nonce)'
            if command -v ssh >/dev/null 2>&1; then
            ssh -G -- \(quotedTarget) </dev/null 2>/dev/null
            _heeler_ssh_status=$?
            else
            _heeler_ssh_status=127
            fi
            printf '\\n%s ssh-config status %s\\n' '\(nonce)' "$_heeler_ssh_status"
            exit 0

            """
        return Data(body.utf8)
    }

    package static func windowsCommand(target: String, nonce: String) throws -> String {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidTarget(trimmed) else { throw SSHConfigResolutionError.invalidTarget }
        let script = HerdrCoreLocator.windowsPrelude + "\n" + """
            say ''
            say \(PowerShellCommand.literal("\(nonce) ssh-config begin"))
            $c = 127
            if (Get-Command ssh.exe -ErrorAction SilentlyContinue) {
                $o = & ssh.exe -G -- \(PowerShellCommand.literal(trimmed)) 2>$null
                $c = $LASTEXITCODE
                if ($o) { say ($o -join "`n") }
            }
            say ''
            say (\(PowerShellCommand.literal("\(nonce) ssh-config status ")) + $c)
            exit 0
            """
        return PowerShellCommand.encoded(script)
    }

    package static func parse(stdout: Data, nonce: String) throws -> SSHConfigResolution {
        let rawLines = stdout.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        let lines = rawLines.map { line -> Data in
            if line.last == UInt8(ascii: "\r") {
                return Data(line.dropLast())
            }
            return Data(line)
        }
        let beginMarker = Data("\(nonce) ssh-config begin".utf8)
        let statusPrefix = Data("\(nonce) ssh-config status ".utf8)
        guard let begin = lines.firstIndex(where: { $0 == beginMarker }),
            let statusLine = lines.lastIndex(where: { $0.starts(with: statusPrefix) }),
            begin < statusLine,
            let status = Int32(String(decoding: lines[statusLine].dropFirst(statusPrefix.count), as: UTF8.self))
        else {
            throw SSHConfigResolutionError.malformedOutput
        }
        if status == 127 {
            throw SSHConfigResolutionError.sshNotAvailable
        }
        guard status == 0 else {
            throw SSHConfigResolutionError.commandFailed(exitStatus: status)
        }

        var hostname = ""
        var port = 22
        var user = ""
        var proxyJump: String?
        var proxyCommand: String?

        for lineData in lines[(begin + 1)..<statusLine] {
            let line = String(decoding: lineData, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, let separator = line.firstIndex(where: { $0 == " " || $0 == "\t" }) else {
                continue
            }
            let key = line[..<separator].lowercased()
            let value = line[separator...].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            switch key {
            case "hostname":
                if hostname.isEmpty { hostname = value }
            case "port":
                if let parsed = Int(value), (1...65535).contains(parsed) {
                    port = parsed
                }
            case "user":
                if user.isEmpty { user = value }
            case "proxyjump":
                if proxyJump == nil, value.lowercased() != "none" {
                    proxyJump = value
                }
            case "proxycommand":
                if proxyCommand == nil, value.lowercased() != "none" {
                    proxyCommand = value
                }
            default:
                break
            }
        }

        guard !hostname.isEmpty else {
            throw SSHConfigResolutionError.missingHostname
        }
        return SSHConfigResolution(
            hostname: hostname,
            port: port,
            user: user,
            proxyJump: proxyJump,
            proxyCommand: proxyCommand)
    }

    private static func posixSingleQuoted(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
