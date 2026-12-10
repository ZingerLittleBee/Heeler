import Foundation

package enum HostSystemMetricsProbe {
    package struct MalformedOutput: Error, Equatable {}

    private static let outputCap = 16_384

    package static func makeNonce() -> String {
        HostListeningPorts.makeNonce()
    }

    package static func beginMarker(_ nonce: String) -> String { "__HEELER_METRICS_BEGIN_\(nonce)" }
    package static func endMarker(_ nonce: String) -> String { "__HEELER_METRICS_END_\(nonce)" }

    package static func script(nonce: String) -> Data {
        let lines = [
            "LC_ALL=C",
            "PATH=$PATH:/usr/sbin:/sbin:/usr/bin:/bin",
            "export LC_ALL PATH",
            "exec 2>/dev/null",
            "{",
            "printf '%s\\n' '\(beginMarker(nonce))'",
            "case \"$(uname -s)\" in",
            "Linux)",
            "a=$(grep '^cpu ' /proc/stat)",
            "sleep 1",
            "b=$(grep '^cpu ' /proc/stat)",
            "printf 'stat %s\\n' \"$a\" \"$b\"",
            "grep -E '^(MemTotal|MemFree|MemAvailable|Buffers|Cached):' /proc/meminfo | sed 's/^/meminfo /'",
            "df -Pk / | sed -n '2,$s/^/df /p'",
            ";;",
            "Darwin)",
            "iostat -n 0 -c 2 -w 1 | sed 's/^/iostat /'",
            "vm_stat | sed 's/^/vm_stat /'",
            "printf 'memsize %s\\n' \"$(sysctl -n hw.memsize)\"",
            "v=/System/Volumes/Data",
            "[ -d \"$v\" ] || v=/",
            "df -Pk \"$v\" | sed -n '2,$s/^/df /p'",
            ";;",
            "esac",
            "printf '%s\\n' '\(endMarker(nonce))'",
            "} | head -c \(outputCap)",
        ]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    package static func windowsCommand(nonce: String) -> String {
        PowerShellCommand.encoded(HerdrCoreLocator.windowsPrelude + "\n" + """
            say \(PowerShellCommand.literal(beginMarker(nonce)))
            foreach ($p in @(Get-CimInstance Win32_Processor)) {
                if ($null -ne $p.LoadPercentage) { say ('load ' + $p.LoadPercentage) }
            }
            $os = Get-CimInstance Win32_OperatingSystem | Select-Object -First 1
            if ($os) { say ('winmem ' + $os.TotalVisibleMemorySize + ' ' + $os.FreePhysicalMemory) }
            $disk = Get-CimInstance Win32_LogicalDisk -Filter ("DeviceID='" + $env:SystemDrive + "'") | Select-Object -First 1
            if ($disk) { say ('disk ' + $disk.Size + ' ' + $disk.FreeSpace) }
            say \(PowerShellCommand.literal(endMarker(nonce)))
            exit 0
            """)
    }

    package static func parse(stdout: Data, nonce: String) throws -> HostSystemMetrics {
        let lines = String(decoding: stdout, as: UTF8.self)
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let begin = lines.firstIndex(where: { $0 == beginMarker(nonce) }),
            let end = lines[begin...].firstIndex(where: { $0 == endMarker(nonce) })
        else { throw MalformedOutput() }
        var readings: [Substring: [Substring]] = [:]
        for line in lines[(begin + 1)..<end] {
            guard let space = line.firstIndex(of: " ") else { continue }
            readings[line[..<space], default: []].append(line[line.index(after: space)...])
        }
        return HostSystemMetrics(
            cpu: clamped(cpu(readings)),
            memory: clamped(memory(readings)),
            disk: clamped(disk(readings)))
    }

    private static func clamped(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(max(value, 0), 1)
    }

    private static func share(used: Double, available: Double) -> Double? {
        let whole = used + available
        return whole > 0 ? used / whole : nil
    }

    private static func numbers(_ text: Substring) -> [Double]? {
        let fields = text.split(separator: " ")
        let values = fields.compactMap { Double($0) }
        return values.count == fields.count ? values : nil
    }

    private static func cpu(_ readings: [Substring: [Substring]]) -> Double? {
        if let samples = readings["stat"] {
            guard samples.count >= 2 else { return nil }
            return procStatBusy(from: samples[samples.count - 2], to: samples[samples.count - 1])
        }
        if let lines = readings["iostat"] {
            return iostatBusy(lines)
        }
        if let loads = readings["load"] {
            let values = loads.compactMap { Double($0) }
            guard !values.isEmpty else { return nil }
            return values.reduce(0, +) / Double(values.count) / 100
        }
        return nil
    }

    private static func procStatBusy(from first: Substring, to second: Substring) -> Double? {
        guard let before = procStatTicks(first), let after = procStatTicks(second) else { return nil }
        let total = after.total - before.total
        let idle = after.idle - before.idle
        guard total > 0 else { return nil }
        return (total - idle) / total
    }

    private static func procStatTicks(_ line: Substring) -> (total: Double, idle: Double)? {
        let fields = line.split(separator: " ")
        guard fields.first == "cpu" else { return nil }
        let counted = fields.dropFirst().prefix(8)
        let values = counted.compactMap { Double($0) }
        guard values.count == counted.count, values.count >= 4 else { return nil }
        let iowait = values.count > 4 ? values[4] : 0
        return (values.reduce(0, +), values[3] + iowait)
    }

    private static func iostatBusy(_ lines: [Substring]) -> Double? {
        var idleColumn: Int?
        var idleSamples: [Double] = []
        for line in lines {
            let fields = line.split(separator: " ")
            if fields.contains("us"), let column = fields.firstIndex(of: "id") {
                idleColumn = column
            } else if let column = idleColumn, column < fields.count, let idle = Double(fields[column]) {
                idleSamples.append(idle)
            }
        }
        guard idleSamples.count >= 2, let idle = idleSamples.last else { return nil }
        return (100 - idle) / 100
    }

    private static func memory(_ readings: [Substring: [Substring]]) -> Double? {
        if let lines = readings["meminfo"] {
            return meminfoUsed(lines)
        }
        if let lines = readings["vm_stat"] {
            return vmStatUsed(lines, memorySize: readings["memsize"]?.last.flatMap { Double($0) })
        }
        if let line = readings["winmem"]?.last, let values = numbers(line), values.count == 2 {
            return share(used: values[0] - values[1], available: values[1])
        }
        return nil
    }

    private static func meminfoUsed(_ lines: [Substring]) -> Double? {
        var kilobytes: [Substring: Double] = [:]
        for line in lines {
            let fields = line.split(separator: " ")
            guard fields.count >= 2, fields[0].hasSuffix(":"), let value = Double(fields[1]) else { continue }
            kilobytes[fields[0].dropLast()] = value
        }
        guard let total = kilobytes["MemTotal"], total > 0 else { return nil }
        let available: Double
        if let reported = kilobytes["MemAvailable"] {
            available = reported
        } else if let free = kilobytes["MemFree"] {
            available = free + (kilobytes["Buffers"] ?? 0) + (kilobytes["Cached"] ?? 0)
        } else {
            return nil
        }
        return (total - available) / total
    }

    private static func vmStatUsed(_ lines: [Substring], memorySize: Double?) -> Double? {
        var pageSize: Double?
        var pages: [Substring: Double] = [:]
        for line in lines {
            if let range = line.range(of: "page size of ") {
                pageSize = Double(line[range.upperBound...].prefix { $0.isASCII && $0.isNumber })
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            pages[line[..<colon]] = Double(value)
        }
        guard let pageSize, let memorySize, memorySize > 0,
            let anonymous = pages["Anonymous pages"],
            let wired = pages["Pages wired down"],
            let compressed = pages["Pages occupied by compressor"]
        else { return nil }
        let app = max(0, anonymous - (pages["Pages purgeable"] ?? 0))
        return (app + wired + compressed) * pageSize / memorySize
    }

    private static func disk(_ readings: [Substring: [Substring]]) -> Double? {
        if let line = readings["df"]?.last {
            let fields = line.split(separator: " ")
            guard fields.count >= 6,
                let used = Double(fields[fields.count - 4]),
                let available = Double(fields[fields.count - 3])
            else { return nil }
            return share(used: used, available: available)
        }
        if let line = readings["disk"]?.last, let values = numbers(line), values.count == 2 {
            return share(used: values[0] - values[1], available: values[1])
        }
        return nil
    }
}
