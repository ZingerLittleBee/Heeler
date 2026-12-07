import Foundation

package enum HostTranscriptSkim {
    package struct Profile: Sendable, Equatable {
        package var detailCap: Int
        package var bulkCap: Int
        package var wholeLines: String
        package var detailLines: String
        package var keptLines: String
        package var bulkLines: String
        package var exemptKeys: [String]
        package var discardKeys: [String]
        package var pageScale: Int
        package var maximumPage: Int
        package var search: Int
        package var outputLimit: Int

        package init(
            detailCap: Int, bulkCap: Int, wholeLines: String, detailLines: String, keptLines: String,
            bulkLines: String, exemptKeys: [String], discardKeys: [String], pageScale: Int = 8,
            maximumPage: Int = 16 << 20, search: Int = 64 << 20, outputLimit: Int = 1 << 20
        ) {
            self.detailCap = detailCap
            self.bulkCap = bulkCap
            self.wholeLines = wholeLines
            self.detailLines = detailLines
            self.keptLines = keptLines
            self.bulkLines = bulkLines
            self.exemptKeys = exemptKeys
            self.discardKeys = discardKeys
            self.pageScale = pageScale
            self.maximumPage = maximumPage
            self.search = search
            self.outputLimit = outputLimit
        }

        package static let claude = Profile(
            detailCap: 1 << 10,
            bulkCap: 256,
            wholeLines: #"[{,]"type":"(?:create|queued_command|queue-operation)""#,
            detailLines: #"[{,]"type":"(?:tool_result|tool_use|server_tool_use|thinking|redacted_thinking)""#,
            keptLines: #"[{,]"type":"(?:user|assistant|system)""#,
            bulkLines: #"[{,]"type":"(?:attachment|progress|api-request[a-z-]*|file-history-[a-z]+)""#,
            exemptKeys: ["thinking", "plan", "command", "question", "preview", "label", "header", "description"],
            discardKeys: ["signature", "data", "base64"])

        package static let ignoredKeys: Set<String> = ["signature", "data", "base64"]
    }

    package struct Request: Sendable, Equatable {
        package var path: String
        package var start: UInt64
        package var end: UInt64
        package var profile: Profile

        package init(path: String, start: UInt64, end: UInt64, profile: Profile) {
            self.path = path
            self.start = start
            self.end = end
            self.profile = profile
        }
    }

    package enum Page: Sendable, Equatable {
        case lines(first: UInt64, [ChatLine])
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
        guard reader.line() == "HEELER-SKIM END", reader.isAtEnd else { throw Failure.malformed }
        guard let firstLine = lines.first else {
            guard first == -1 else { throw Failure.malformed }
            return .noLineStart
        }
        guard first >= 0, UInt64(first) == firstLine.offset, lines.last?.end == request.end else {
            throw Failure.malformed
        }
        return .lines(first: firstLine.offset, lines)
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
        my ($start, $end, $detailCap, $bulkCap, $limit) = @ARGV[7 .. 11];
        my $gate = $bulkCap < $detailCap ? $bulkCap : $detailCap;
        my @patterns = map { length($_) ? qr/$_/ : undef } ($whole, $detail, $bulk, $kept);
        my @modes = (0, 1, 2, 0);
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
        sub finish { print $_[0]; exit 0; }
        open(my $fh, '<:raw', $path) or finish("HEELER-SKIM MISSING\n");
        my $size = -s $fh;
        finish("HEELER-SKIM REWRITTEN\n") if !defined($size) || $size < $end;
        my $byte;
        if ($end > 0) {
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
            finish("HEELER-SKIM REWRITTEN\n") unless defined $line;
            my $n = length($line);
            finish("HEELER-SKIM REWRITTEN\n") if $off + $n > $end || substr($line, -1) ne "\n";
            chop $line;
            my %cut;
            if (length($line) > $gate) {
                my $mode = mode($line);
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
            }
            push @rows, [$off, $n - 1, (%cut ? join(',', sort keys %cut) : '='), $line];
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
        print "HEELER-SKIM LINES $first ", scalar(@rows) - $from, "\n";
        for my $row (@rows[$from .. $#rows]) {
            print $row->[0], ' ', $row->[1], ' ', length($row->[3]), ' ', $row->[2], "\n", $row->[3], "\n";
        }
        print "HEELER-SKIM END\n";
        """#
}
