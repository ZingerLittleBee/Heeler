import Foundation

package enum HostTranscriptSkim {
    package struct Profile: Sendable, Equatable {
        package var detailCap: Int
        package var bulkCap: Int
        package var wholeLines: String
        package var detailLines: String
        package var keptLines: String
        package var bulkLines: String
        package var stubLines: String
        package var exemptKeys: [String]
        package var discardKeys: [String]
        package var pageScale: Int
        package var maximumPage: Int
        package var search: Int
        package var outputLimit: Int
        package var tailOutputLimit: Int
        package var firstLineLength: Int

        package init(
            detailCap: Int, bulkCap: Int, wholeLines: String, detailLines: String, keptLines: String,
            bulkLines: String, stubLines: String = "", exemptKeys: [String], discardKeys: [String], pageScale: Int = 8,
            maximumPage: Int = 16 << 20, search: Int = 64 << 20, outputLimit: Int = 1 << 20,
            tailOutputLimit: Int = 256 << 10, firstLineLength: Int = 0
        ) {
            self.detailCap = detailCap
            self.bulkCap = bulkCap
            self.wholeLines = wholeLines
            self.detailLines = detailLines
            self.keptLines = keptLines
            self.bulkLines = bulkLines
            self.stubLines = stubLines
            self.exemptKeys = exemptKeys
            self.discardKeys = discardKeys
            self.pageScale = pageScale
            self.maximumPage = maximumPage
            self.search = search
            self.outputLimit = outputLimit
            self.tailOutputLimit = tailOutputLimit
            self.firstLineLength = firstLineLength
        }

        package static let claude = Profile(
            detailCap: 1 << 10,
            bulkCap: 256,
            wholeLines: #"[{,]"type":"(?:create|queued_command|queue-operation)"|"file_path":"[^"]*/\.claude/plans/"#,
            detailLines: #"[{,]"type":"(?:tool_result|tool_use|server_tool_use|thinking|redacted_thinking|task_status)""#,
            keptLines: #"[{,]"type":"(?:user|assistant|system)""#,
            bulkLines: #"[{,]"type":"(?:attachment|progress)""#,
            stubLines: #"\A\{[^{]*"type":"(?:api-request[a-z-]*|file-history-[a-z]+)""#,
            exemptKeys: ["thinking", "plan", "command", "question", "preview", "label", "header", "description"],
            discardKeys: ["signature", "data", "base64"])

        package static let codex = Profile(
            detailCap: 1 << 10,
            bulkCap: 256,
            wholeLines: #"\A\{[^{]*"type":"(?:session_meta|turn_context|retained_context)"|\A\{[^{]*"payload":\{"type":"function_call_output"[^{]*"output":"\{\\"answers\\"|\A\{[^{]*"payload":\{"type":"(?:message|function_call|custom_tool_call|local_shell_call|user_message|agent_message|agent_reasoning|agent_reasoning_raw_content|patch_apply_begin|patch_apply_end|task_complete|turn_aborted)""#,
            detailLines: #"\A\{[^{]*"payload":\{"type":"item_completed"[^{]*"item":\{"type":"(?:CommandExecution|McpToolCall|DynamicToolCall|Extension|WebSearch)""#,
            keptLines: #"\A\{[^{]*"payload":\{"type":"item_completed""#,
            bulkLines: #"\A\{[^{]*"type":"compacted"|\A\{[^{]*"payload":\{"type":"(?:additional_tools|custom_tool_call_output)""#,
            stubLines: #"\A\{[^{]*"type":"(?:world_state|token_usage_record|security_risk_score)","payload":\{|\A\{[^{]*"type":"event_msg","payload":\{"type":"token_count""#,
            exemptKeys: ["arguments", "command", "cmd", "name", "path", "call_id"],
            discardKeys: ["encrypted_content", "image_url", "signature", "data", "base64"],
            firstLineLength: 1 << 20)

        package static let agy = Profile(
            detailCap: 1 << 10,
            bulkCap: 256,
            wholeLines: #"\A\{[^{]*"type":"(?:USER_INPUT|PLANNER_RESPONSE|ERROR_MESSAGE|CHECKPOINT)""#,
            detailLines: "",
            keptLines: "",
            bulkLines: "",
            exemptKeys: ["error", "uri", "mime_type"],
            discardKeys: ["data", "base64"])
    }

    package struct Request: Sendable, Equatable {
        package var path: String
        package var start: UInt64
        package var end: UInt64
        package var profile: Profile
        package var isTail: Bool
        package var anchorLength: Int
        package var headLength: Int

        package init(
            path: String, start: UInt64, end: UInt64, profile: Profile, isTail: Bool = false, anchorLength: Int = 0,
            headLength: Int = 0
        ) {
            self.path = path
            self.start = start
            self.end = end
            self.profile = profile
            self.isTail = isTail
            self.anchorLength = anchorLength
            self.headLength = headLength
        }
    }

    package struct Window: Sendable, Equatable {
        package var first: UInt64
        package var end: UInt64
        package var lines: [ChatLine]
        package var anchor: Data?
        package var head: Data?
        package var firstLine: Data?

        package init(
            first: UInt64, end: UInt64, lines: [ChatLine], anchor: Data? = nil, head: Data? = nil,
            firstLine: Data? = nil
        ) {
            self.first = first
            self.end = end
            self.lines = lines
            self.anchor = anchor
            self.head = head
            self.firstLine = firstLine
        }
    }

    package enum Page: Sendable, Equatable {
        case lines(Window)
        case noLineStart
        case rewritten
        case missing
    }

    package enum Failure: Error, Equatable {
        case unavailable
        case malformed
    }

    package static let unavailableStatus: Int32 = 69
    package static let remoteSeconds: Int64 = 40
    package static let deadline: Duration = .seconds(60)
    package static let unknownKey = "?"
    package static let arrayElementKey = "[]"

    package static func script(_ request: Request) -> Data {
        let profile = request.profile
        let arguments = [
            hex(request.path), hex(profile.wholeLines), hex(profile.detailLines), hex(profile.keptLines),
            hex(profile.bulkLines), hex(profile.exemptKeys.joined(separator: ",")),
            hex(profile.discardKeys.joined(separator: ",")), String(request.start), String(request.end),
            String(max(profile.detailCap, 64)), String(max(profile.bulkCap, 64)), String(max(profile.outputLimit, 1)),
            request.isTail ? "1" : "0", String(max(request.anchorLength, 0)), String(max(request.headLength, 0)),
            String(request.isTail ? max(profile.firstLineLength, 0) : 0), hex(profile.stubLines),
        ].map { "'\($0)'" }.joined(separator: " ")
        return Data(
            """
            LC_ALL=C
            export LC_ALL
            PATH=/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin:$PATH
            export PATH
            command -v perl >/dev/null 2>&1 || exit \(unavailableStatus)
            exec perl - \(arguments) <<'__HEELER_SKIM_PERL__'
            \(program)
            __HEELER_SKIM_PERL__

            """.utf8)
    }

    package static func parse(stdout: Data, request: Request) throws -> Page {
        var reader = Reader(data: stdout)
        guard let header = reader.line() else { throw Failure.malformed }
        switch header {
        case "HEELER-SKIM MISSING": return .missing
        case "HEELER-SKIM REWRITTEN": return .rewritten
        default: break
        }
        let fields = header.split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0] == "HEELER-SKIM", fields[1] == "LINES",
            let first = Int64(fields[2]), let count = Int(fields[3]), count >= 0
        else { throw Failure.malformed }
        var lines: [ChatLine] = []
        lines.reserveCapacity(count)
        var expectedOffset: UInt64?
        for _ in 0..<count {
            guard let recordHeader = reader.line() else { throw Failure.malformed }
            let parts = recordHeader.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 4, let offset = UInt64(parts[0]), let length = Int(parts[1]),
                let bodyLength = Int(parts[2]), length >= 0, bodyLength >= 0,
                let body = reader.bytes(bodyLength), reader.newline()
            else { throw Failure.malformed }
            if let expectedOffset, expectedOffset != offset { throw Failure.malformed }
            let keys: Set<String>? = parts[3] == "=" ? nil : Set(parts[3].split(separator: ",").map(String.init))
            if keys == nil, body.count != length { throw Failure.malformed }
            if let keys, keys.isEmpty { throw Failure.malformed }
            let line = ChatLine(offset: offset, length: length, data: body, shortenedKeys: keys)
            guard line.offset >= request.start, line.end <= request.end else { throw Failure.malformed }
            expectedOffset = line.end
            lines.append(line)
        }
        guard let footer = reader.line(), reader.isAtEnd else { throw Failure.malformed }
        let ending = footer.split(separator: " ", omittingEmptySubsequences: false)
        guard ending.count == 6, ending[0] == "HEELER-SKIM", ending[1] == "END", let end = UInt64(ending[2]),
            let anchor = optionalHex(ending[3]), let head = optionalHex(ending[4]),
            let skimmedFirstLine = optionalHex(ending[5])
        else { throw Failure.malformed }
        guard let firstLine = lines.first else {
            guard first == -1 else { throw Failure.malformed }
            return .noLineStart
        }
        guard first >= 0, UInt64(first) == firstLine.offset, lines.last?.end == end, end <= request.end,
            request.isTail || end == request.end
        else {
            throw Failure.malformed
        }
        return .lines(
            Window(
                first: firstLine.offset, end: end, lines: lines, anchor: anchor, head: head,
                firstLine: skimmedFirstLine))
    }

    private static func optionalHex(_ field: Substring) -> Data?? {
        guard field != "-" else { return .some(nil) }
        guard field.utf8.count.isMultiple(of: 2) else { return nil }
        var data = Data(capacity: field.utf8.count / 2)
        var high: UInt8?
        for byte in field.utf8 {
            let value: UInt8
            switch byte {
            case 0x30...0x39: value = byte - 0x30
            case 0x61...0x66: value = byte - 0x61 + 10
            default: return nil
            }
            if let pending = high {
                data.append(pending << 4 | value)
                high = nil
            } else {
                high = value
            }
        }
        return .some(data)
    }

    private struct Reader {
        let data: Data
        var cursor: Data.Index

        init(data: Data) {
            self.data = data
            cursor = data.startIndex
        }

        var isAtEnd: Bool { cursor == data.endIndex }

        mutating func line() -> String? {
            guard let newline = data[cursor...].firstIndex(of: 0x0A) else { return nil }
            let text = String(data: data[cursor..<newline], encoding: .ascii)
            cursor = data.index(after: newline)
            return text
        }

        mutating func bytes(_ count: Int) -> Data? {
            guard data.distance(from: cursor, to: data.endIndex) >= count else { return nil }
            let end = data.index(cursor, offsetBy: count)
            let slice = Data(data[cursor..<end])
            cursor = end
            return slice
        }

        mutating func newline() -> Bool {
            guard cursor < data.endIndex, data[cursor] == 0x0A else { return false }
            cursor = data.index(after: cursor)
            return true
        }
    }

    private static func hex(_ text: String) -> String {
        Data(text.utf8).map { String(format: "%02x", $0) }.joined()
    }

    private static let program = #"""
        use strict;
        use warnings;
        binmode STDOUT;
        my ($path, $whole, $detail, $kept, $bulk, $exempt, $discard) = map { pack("H*", $_) } @ARGV[0 .. 6];
        my ($start, $end, $detailCap, $bulkCap, $limit, $tail, $anchorLength, $headLength, $firstLength) = @ARGV[7 .. 15];
        my $gate = $bulkCap < $detailCap ? $bulkCap : $detailCap;
        my $stub = pack("H*", $ARGV[16]);
        my @patterns = map { length($_) ? qr/$_/ : undef } ($stub, $whole, $detail, $bulk, $kept);
        my @modes = (3, 0, 1, 2, 0);
        my %exempt = map { $_ => 1 } grep { length } split /,/, $exempt;
        my %discard = map { $_ => 1 } grep { length } split /,/, $discard;
        sub cut {
            my ($text, $keep) = @_;
            my $s = substr($text, 0, $keep);
            $s =~ s/[\xC0-\xFF][\x80-\xBF]*\z// if $s =~ /[\x80-\xFF]\z/;
            if ($s =~ /(\\+)(u[0-9A-Fa-f]{0,3})?\z/ && length($1) % 2) {
                $s = substr($s, 0, length($s) - 1 - length($2 // ''));
            }
            $s =~ s/(?<!\\)((?:\\\\)*)\\u[dD][89abAB][0-9a-fA-F]{2}\z/$1/;
            return $s;
        }
        sub mode {
            for my $i (0 .. $#patterns) {
                return $modes[$i] if defined($patterns[$i]) && $_[0] =~ $patterns[$i];
            }
            return 1;
        }
        sub shorten {
            my ($line, $mode) = @_;
            my %cut;
            $line =~ s{(?:("(?:[^"\\]++|\\.)*+")(\s*:\s*))?"((?:[^"\\]++|\\.)*+)"}{
                my ($k, $sep, $v) = ($1, $2, $3);
                my $name = defined($k) ? substr($k, 1, -1) : '[]';
                my $lead = defined($k) ? $k . $sep : '';
                my $keep = $discard{$name} ? 0
                    : $mode == 0 ? -1
                    : $mode == 1 ? ($exempt{$name} ? -1 : $detailCap)
                    : $bulkCap;
                my $shorten = $keep >= 0 && length($v) > $keep;
                $cut{($name =~ /\A[A-Za-z0-9_\[\]-]+\z/) ? $name : '?'} = 1 if $shorten;
                $lead . '"' . ($shorten ? cut($v, $keep) : $v) . '"';
            }ge;
            return ($line, %cut ? join(',', sort keys %cut) : '=');
        }
        sub finish { print $_[0]; exit 0; }
        open(my $fh, '<:raw', $path) or finish("HEELER-SKIM MISSING\n");
        my $size = -s $fh;
        finish("HEELER-SKIM REWRITTEN\n") if !defined($size) || $size < $end;
        my $byte;
        if ($end > 0 && !$tail) {
            seek($fh, $end - 1, 0) or exit 70;
            (read($fh, $byte, 1) // 0) == 1 or exit 70;
            finish("HEELER-SKIM REWRITTEN\n") if $byte ne "\n";
        }
        my $off = $start;
        seek($fh, $start, 0) or exit 70;
        if ($start > 0) {
            seek($fh, $start - 1, 0) or exit 70;
            (read($fh, $byte, 1) // 0) == 1 or exit 70;
            if ($byte ne "\n") {
                my $skip = <$fh>;
                finish("HEELER-SKIM REWRITTEN\n") unless defined $skip;
                $off += length($skip);
            }
        }
        my @rows;
        while ($off < $end) {
            my $line = <$fh>;
            if (!defined $line) {
                last if $tail;
                finish("HEELER-SKIM REWRITTEN\n");
            }
            my $n = length($line);
            if ($off + $n > $end || substr($line, -1) ne "\n") {
                last if $tail;
                finish("HEELER-SKIM REWRITTEN\n");
            }
            chop $line;
            my $keys = '=';
            if (length($line) > $gate) {
                my $mode = mode($line);
                if ($mode == 3 && $line =~ $patterns[0]) {
                    my $prefix = substr($line, 0, $+[0]);
                    my $open = () = $prefix =~ /\{/g;
                    ($line, $keys) = ($prefix . ('}' x $open), '?');
                } else {
                    ($line, $keys) = shorten($line, $mode);
                }
            }
            push @rows, [$off, $n - 1, $keys, $line];
            $off += $n;
        }
        my $from = scalar(@rows);
        my $budget = $limit;
        while ($from > 0) {
            my $cost = length($rows[$from - 1][3]) + 64;
            last if $from < scalar(@rows) && $cost > $budget;
            $budget -= $cost;
            $from--;
        }
        my $first = $from < scalar(@rows) ? $rows[$from][0] : -1;
        my $stop = scalar(@rows) ? $rows[-1][0] + $rows[-1][1] + 1 : $off;
        my ($anchor, $head) = ('-', '-');
        if ($anchorLength > 0 && $stop > 0) {
            my $at = $stop > $anchorLength ? $stop - $anchorLength : 0;
            my $bytes = '';
            seek($fh, $at, 0) or exit 70;
            read($fh, $bytes, $stop - $at) == $stop - $at or exit 70;
            $anchor = unpack('H*', $bytes);
        }
        if ($headLength > 0) {
            my $bytes = '';
            seek($fh, 0, 0) or exit 70;
            defined(read($fh, $bytes, $headLength)) or exit 70;
            $head = length($bytes) ? unpack('H*', $bytes) : '';
        }
        my $firstLine = '-';
        if ($firstLength > 0 && $first != 0) {
            my $bytes = '';
            seek($fh, 0, 0) or exit 70;
            defined(read($fh, $bytes, $firstLength)) or exit 70;
            my $newline = index($bytes, "\n");
            if ($newline >= 0) {
                my ($text) = shorten(substr($bytes, 0, $newline), 1);
                $firstLine = unpack('H*', $text);
            }
        }
        print "HEELER-SKIM LINES $first ", scalar(@rows) - $from, "\n";
        for my $row (@rows[$from .. $#rows]) {
            print $row->[0], ' ', $row->[1], ' ', length($row->[3]), ' ', $row->[2], "\n", $row->[3], "\n";
        }
        print "HEELER-SKIM END $stop $anchor $head $firstLine\n";
        """#
}
