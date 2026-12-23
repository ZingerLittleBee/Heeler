import Foundation

package enum HostSwarmScan {
    package struct Cursor: Sendable, Equatable {
        package var next: UInt64
        package var modified: UInt32?
        package var anchor: Data?

        package init(next: UInt64, modified: UInt32?, anchor: Data?) {
            self.next = next
            self.modified = modified
            self.anchor = anchor
        }
    }

    package enum Entry: Sendable, Equatable {
        case roster(path: String, size: UInt64, modified: UInt32?, fingerprint: String?)
        case board(path: String, cursor: Cursor?, limit: Int, textCap: Int)
        case olderBoard(path: String, end: UInt64, limit: Int, textCap: Int)
        case events(path: String, cursor: Cursor?, limit: Int)
        case olderEvents(path: String, end: UInt64, limit: Int)
        case member(path: String, cursor: Cursor?, isCoordinator: Bool)
    }

    package struct Request: Sendable, Equatable {
        package var entries: [Entry]

        package init(entries: [Entry]) {
            self.entries = entries
        }

        package var hasOnlyAbsolutePaths: Bool {
            entries.allSatisfy { HostSwarmScan.path(of: $0).hasPrefix("/") }
        }
    }

    package struct Roster: Sendable, Equatable {
        package var size: UInt64
        package var modified: UInt32?
        package var fingerprint: String
        package var data: Data?

        package init(size: UInt64, modified: UInt32?, fingerprint: String, data: Data?) {
            self.size = size
            self.modified = modified
            self.fingerprint = fingerprint
            self.data = data
        }
    }

    package struct BoardLine: Sendable, Equatable {
        package var epoch: Int64?
        package var data: Data

        package init(epoch: Int64?, data: Data) {
            self.epoch = epoch
            self.data = data
        }
    }

    package struct Board: Sendable, Equatable {
        package var size: UInt64
        package var first: UInt64
        package var cursor: Cursor
        package var isWhole: Bool
        package var lines: [BoardLine]

        package init(size: UInt64, first: UInt64, cursor: Cursor, isWhole: Bool, lines: [BoardLine]) {
            self.size = size
            self.first = first
            self.cursor = cursor
            self.isWhole = isWhole
            self.lines = lines
        }
    }

    package struct Events: Sendable, Equatable {
        package var first: UInt64
        package var cursor: Cursor
        package var isWhole: Bool
        package var hasEarlier: Bool
        package var rows: [Data]

        package init(first: UInt64, cursor: Cursor, isWhole: Bool, hasEarlier: Bool, rows: [Data]) {
            self.first = first
            self.cursor = cursor
            self.isWhole = isWhole
            self.hasEarlier = hasEarlier
            self.rows = rows
        }
    }

    package struct Member: Sendable, Equatable {
        package var cursor: Cursor
        package var isWhole: Bool
        package var rows: [Data]

        package init(cursor: Cursor, isWhole: Bool, rows: [Data]) {
            self.cursor = cursor
            self.isWhole = isWhole
            self.rows = rows
        }
    }

    package enum Answer: Sendable, Equatable {
        case refused(code: Int32)
        case roster(Roster)
        case board(Board)
        case events(Events)
        case member(Member)
    }

    package struct Page: Sendable, Equatable {
        package var hostTime: Date
        package var answers: [Int: Answer]

        package init(hostTime: Date, answers: [Int: Answer]) {
            self.hostTime = hostTime
            self.answers = answers
        }
    }

    package enum Failure: Error, Equatable {
        case unusable
    }

    package static let missingCode: Int32 = 2
    package static let notPermittedCode: Int32 = 1
    package static let deniedCode: Int32 = 13
    package static let tooLargeCode: Int32 = 27
    package static let unavailableStatus: Int32 = 69
    package static let remoteSeconds: Int64 = 15
    package static let deadline: Duration = .seconds(25)
    package static let anchorLength = 64
    package static let maximumMembers = 64
    package static let rosterLimit = 1 << 20
    package static let memberGap = 256 << 10
    package static let lineCap = 256 << 10

    package static func script(_ request: Request) -> Data {
        var places = Places(request.entries.map(path(of:)))
        let entries = request.entries.map { "'\(argument($0)):\(places.field(for: path(of: $0)))'" }
        let arguments = (["'\(places.table)'"] + entries).joined(separator: " ")
        return Data(
            """
            LC_ALL=C
            export LC_ALL
            PATH=/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin:$PATH
            export PATH
            command -v perl >/dev/null 2>&1 || exit \(unavailableStatus)
            exec perl - \(arguments) <<'__HEELER_SWARM_PERL__'
            \(program)
            __HEELER_SWARM_PERL__

            """.utf8)
    }

    package static func parse(stdout: Data, request: Request) throws -> Page {
        var reader = Reader(data: stdout)
        guard let opening = reader.fields(), opening.count == 2, opening[0] == "HEELER-SWARM",
            let seconds = Int64(opening[1])
        else { throw Failure.unusable }
        var page = Page(hostTime: Date(timeIntervalSince1970: TimeInterval(seconds)), answers: [:])
        while true {
            guard let header = reader.fields(), let kind = header.first else { throw Failure.unusable }
            if kind == "HEELER-SWARM" {
                guard header.count == 2, header[1] == "END", reader.isAtEnd else { throw Failure.unusable }
                return page
            }
            guard header.count > 2, let index = Int(header[1]), request.entries.indices.contains(index),
                page.answers[index] == nil
            else { throw Failure.unusable }
            page.answers[index] = try answer(
                String(kind), Array(header.dropFirst(2)), to: request.entries[index], from: &reader)
        }
    }

    private static func answer(
        _ kind: String, _ fields: [Substring], to entry: Entry, from reader: inout Reader
    ) throws -> Answer {
        switch (kind, entry) {
        case ("X", _):
            guard fields.count == 1, let code = Int32(fields[0]) else { throw Failure.unusable }
            return .refused(code: code)
        case ("R", .roster):
            guard fields.count == 4, let size = UInt64(fields[0]) else { throw Failure.unusable }
            var data: Data?
            if fields[3] != "-" {
                guard let length = Int(fields[3]), length >= 0, let bytes = reader.bytes(length), reader.newline()
                else { throw Failure.unusable }
                data = bytes
            }
            return .roster(
                Roster(size: size, modified: UInt32(fields[1]), fingerprint: String(fields[2]), data: data))
        case ("B", .board), ("B", .olderBoard):
            guard fields.count == 7, let size = UInt64(fields[0]), let first = UInt64(fields[2]),
                let next = UInt64(fields[3]), let anchor = optionalHex(fields[5]), let count = Int(fields[6]),
                count >= 0, first <= next
            else { throw Failure.unusable }
            var lines: [BoardLine] = []
            lines.reserveCapacity(count)
            for _ in 0..<count {
                guard let row = reader.fields(), row.count == 3, let length = Int(row[2]), length >= 0,
                    let bytes = reader.bytes(length), reader.newline()
                else { throw Failure.unusable }
                lines.append(BoardLine(epoch: Int64(row[1]), data: bytes))
            }
            return .board(
                Board(
                    size: size, first: first,
                    cursor: Cursor(next: next, modified: UInt32(fields[1]), anchor: anchor),
                    isWhole: fields[4] == "1", lines: lines))
        case ("C", .events), ("C", .olderEvents):
            guard fields.count == 8, let first = UInt64(fields[2]), let next = UInt64(fields[3]),
                let anchor = optionalHex(fields[6]), let count = Int(fields[7]), count >= 0
            else { throw Failure.unusable }
            return .events(
                Events(
                    first: first, cursor: Cursor(next: next, modified: UInt32(fields[1]), anchor: anchor),
                    isWhole: fields[4] == "1", hasEarlier: fields[5] == "1", rows: try rows(count, from: &reader)))
        case ("M", .member):
            guard fields.count == 6, let next = UInt64(fields[2]), let anchor = optionalHex(fields[4]),
                let count = Int(fields[5]), count >= 0
            else { throw Failure.unusable }
            return .member(
                Member(
                    cursor: Cursor(next: next, modified: UInt32(fields[1]), anchor: anchor),
                    isWhole: fields[3] == "1", rows: try rows(count, from: &reader)))
        default:
            throw Failure.unusable
        }
    }

    private static func rows(_ count: Int, from reader: inout Reader) throws -> [Data] {
        var rows: [Data] = []
        rows.reserveCapacity(count)
        for _ in 0..<count {
            guard let row = reader.rawLine() else { throw Failure.unusable }
            rows.append(row)
        }
        return rows
    }

    private static func path(of entry: Entry) -> String {
        switch entry {
        case .roster(let path, _, _, _), .board(let path, _, _, _), .olderBoard(let path, _, _, _),
            .events(let path, _, _), .olderEvents(let path, _, _), .member(let path, _, _):
            path
        }
    }

    private static func argument(_ entry: Entry) -> String {
        switch entry {
        case .roster(_, let size, let modified, let fingerprint):
            fields("R", start: size, modified: modified, limit: rosterLimit, mark: fingerprint ?? "0")
        case .board(_, let cursor, let limit, let textCap):
            fields("B", cursor: cursor, limit: limit, mark: String(max(textCap, 64)))
        case .olderBoard(_, let end, let limit, let textCap):
            fields("B", end: end, limit: limit, mark: String(max(textCap, 64)))
        case .events(_, let cursor, let limit):
            fields("C", cursor: cursor, limit: limit)
        case .olderEvents(_, let end, let limit):
            fields("C", end: end, limit: limit)
        case .member(_, let cursor, let isCoordinator):
            fields("M", cursor: cursor, limit: memberGap, mark: isCoordinator ? "1" : "0")
        }
    }

    private static func fields(_ kind: String, cursor: Cursor?, limit: Int, mark: String = "0") -> String {
        fields(
            kind, start: cursor?.next ?? 0, modified: cursor?.modified, limit: limit, mark: mark,
            anchor: cursor?.anchor)
    }

    private static func fields(
        _ kind: String, start: UInt64 = 0, end: UInt64 = 0, modified: UInt32? = nil, limit: Int, mark: String = "0",
        anchor: Data? = nil
    ) -> String {
        [
            kind, String(start), String(end), String(modified ?? 0), String(max(limit, 1)), mark,
            anchor.map(hex) ?? "-",
        ].joined(separator: ":")
    }

    private struct Places {
        private let base: [UInt8]
        private var tails: [[UInt8]] = []

        init(_ paths: [String]) {
            var shared = Array((paths.first ?? "").utf8)
            for path in paths.dropFirst() {
                let common = zip(shared, path.utf8).prefix { $0 == $1 }.count
                shared.removeSubrange(common...)
            }
            base = shared.lastIndex(of: 0x2F).map { Array(shared[...$0]) } ?? []
        }

        var table: String {
            ([base] + tails).map { HostSwarmScan.hex(Data($0)) }.joined(separator: ":")
        }

        mutating func field(for path: String) -> String {
            let rest = Array(path.utf8.dropFirst(base.count))
            let name = rest.prefix { $0 != 0x2F }
            let tail = Array(rest[name.endIndex...])
            let place = tails.firstIndex(of: tail) ?? tails.count
            if place == tails.count { tails.append(tail) }
            let isPlain = name.allSatisfy(Self.isPlain)
            return "\(place):" + (isPlain ? String(decoding: name, as: UTF8.self) : "=" + HostSwarmScan.hex(Data(name)))
        }

        private static func isPlain(_ byte: UInt8) -> Bool {
            switch byte {
            case 0x2D, 0x2E, 0x30...0x39, 0x41...0x5A, 0x5F, 0x61...0x7A: true
            default: false
            }
        }
    }

    private static func hex(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var text: [UInt8] = []
        text.reserveCapacity(data.count * 2)
        for byte in data {
            text.append(digits[Int(byte >> 4)])
            text.append(digits[Int(byte & 15)])
        }
        return String(decoding: text, as: UTF8.self)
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

        mutating func rawLine() -> Data? {
            guard let newline = data[cursor...].firstIndex(of: 0x0A) else { return nil }
            let line = Data(data[cursor..<newline])
            cursor = data.index(after: newline)
            return line
        }

        mutating func fields() -> [Substring]? {
            guard let line = rawLine(), let text = String(data: line, encoding: .ascii) else { return nil }
            return text.split(separator: " ", omittingEmptySubsequences: false)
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

    private static let program = source.split(separator: "\n").map { $0.drop { $0 == " " } }.joined(separator: "\n")

    private static let source = #"""
        use strict;
        use warnings;
        use POSIX ();
        binmode STDOUT;
        my $body = qr/(?:(?:[^"\\]++|\\.){1,30000}+)*+/s;
        my %talk = map { $_ => 1 } qw(read_board swarm_wait post_message update_steps);
        my %shell = map { $_ => 1 } qw(run_command run_workflow);
        my %mute = map { $_ => 1 } qw(swarm manage_task schedule);
        my %rewinds = map { $_ => 1 } qw(USER_INPUT PLANNER_RESPONSE SYSTEM_MESSAGE CHECKPOINT ERROR_MESSAGE);
        my $restart = 'content=[Notice] All your subagents and background tasks have been stopped';
        my $begin = 'content=You have just started. Your assignment';
        sub cut {
            my ($text, $keep) = @_;
            return $text if length($text) <= $keep;
            my $s = substr($text, 0, $keep);
            $s =~ s/[\xC0-\xFF][\x80-\xBF]*\z// if $s =~ /[\x80-\xFF]\z/;
            if ($s =~ /(\\+)(u[0-9A-Fa-f]{0,3})?\z/ && length($1) % 2) {
                $s = substr($s, 0, length($s) - 1 - length($2 // ''));
            }
            $s =~ s/(?<!\\)((?:\\\\)*)\\u[dD][89abAB][0-9a-fA-F]{2}\z/$1/;
            return $s;
        }
        sub field {
            my $at = index($_[0], "\"$_[1]\":\"");
            return undef if $at < 0;
            my $part = substr($_[0], $at + length($_[1]) + 4, $_[2] + 12);
            return $part =~ /\A($body)/ ? cut($1, $_[2]) : undef;
        }
        sub calls {
            my $rich = $_[1];
            my $from = index($_[0], '"tool_calls":[');
            return ([], [], 0) if $from < 0;
            my $list = substr($_[0], $from);
            my (@heads, @names, @out, @open);
            while ($list =~ /\{"name":"([^"\\]+)"(?=,"args":|\})/g) {
                push @heads, [$1, pos($list), $-[0]];
            }
            my $wanted = 0;
            for my $i (0 .. $#heads) {
                my ($name, $start) = @{$heads[$i]};
                my $stop = $i < $#heads ? $heads[$i + 1][2] : length($list);
                my $args = substr($list, $start, $stop - $start);
                my @args;
                my $daemon = 0;
                my $keep = 0;
                my $works = !$talk{$name};
                my $told = $works && !$mute{$name};
                if ($name eq 'swarm') {
                    $works = 0;
                    for my $key ('action', 'name', 'fork') {
                        my $value = field($args, $key, 200);
                        $works = 1 if $key eq 'action' && defined $value && $value =~ /\A(?:\\")?(?:add|kill)\b/;
                        push @args, "\"$key\":\"$value\"" if defined $value;
                    }
                    $keep = 1;
                } elsif ($rich) {
                    my $path = field($args, 'Path', 1000) // field($args, 'TargetFile', 1000);
                    if (defined $path && $path =~ m{swarm/plan\.json\z}) {
                        my $content = field($args, 'Content', 65536) // field($args, 'CodeContent', 65536);
                        if (defined $content) {
                            push @args, "\"Path\":\"$path\"", "\"Content\":\"$content\"";
                            $keep = 1;
                        }
                    }
                } elsif (!$talk{$name}) {
                    my $summary = field($args, 'toolSummary', 240) // field($args, 'toolAction', 240);
                    if (defined $summary && length $summary) {
                        push @args, "\"toolSummary\":\"$summary\"";
                        $told = 1;
                    } elsif ($name eq 'search_web') {
                        my $value = field($args, 'query', 240);
                        push @args, "\"query\":\"$value\"" if defined $value;
                    } elsif ($shell{$name}) {
                        my $key = $name eq 'run_command' ? 'CommandLine' : 'Description';
                        my $value = field($args, $key, 160);
                        push @args, "\"$key\":\"$value\"" if defined $value;
                    } else {
                        for my $key ('Path', 'AbsolutePath', 'TargetFile') {
                            my $value = field($args, $key, 1000);
                            next unless defined $value;
                            $value =~ s/\A\\"//;
                            $value =~ s/\\"\z//;
                            $value =~ s{\A.*/(?=[^/])}{}s;
                            push @args, "\"Path\":\"" . cut($value, 240) . '"';
                            last;
                        }
                    }
                    if ($shell{$name} && $args =~ /"IsDaemon":"?true/) {
                        push @args, '"IsDaemon":true';
                        $daemon = 1;
                    }
                }
                $wanted = 1 if $keep;
                push @names, [$name, $daemon, $keep, $works, $told];
                push @out, "{\"name\":\"$name\"" . (@args ? ',"args":{' . join(',', @args) . '}' : '') . '}';
            }
            return (\@names, \@out, $wanted);
        }
        sub head {
            return $_[0] =~ /\A\{"step_index":(\d+),"source":"[^"]*","type":"([A-Z_]+)","status":"([A-Z_]+)"/
                ? ($1, $2, $3) : ();
        }
        sub stamp { return $_[0] =~ /"created_at":"([^"\\]+)"/ ? $1 : ''; }
        sub message {
            my $at = index($_[0], "<SYSTEM_MESSAGE>\\n");
            $at = $at < 0 ? index($_[0], '"content":"') + 11 : $at + 18;
            return '' if $at < 11;
            my $part = substr($_[0], $at, $_[1] + 12);
            return $part =~ /\A($body)/ ? cut($1, $_[1]) : '';
        }
        sub lead { return "{\"step_index\":$_[0],\"type\":\"$_[1]\",\"status\":\"$_[2]\",\"created_at\":\"$_[3]\""; }
        sub anchor {
            my ($fh, $at) = @_;
            my $from = $at > 64 ? $at - 64 : 0;
            my $bytes = '';
            seek($fh, $from, 0);
            read($fh, $bytes, $at - $from);
            return length($bytes) ? unpack('H*', $bytes) : '-';
        }
        sub roster {
            my ($i, $fh, $size, $time, $mark, $limit) = @_;
            if ($size > $limit) { print "X $i 27\n"; return }
            local $/;
            my $text = <$fh> // '';
            $text =~ s/"(?:last_[a-z_]+|wait_since|added_by|workspace|wake_mode)"\s*:\s*(?:"$body"|[-0-9.eE+]+|true|false|null)\s*,?\s*//g;
            $text =~ s/"(?:phase|desired_state)"\s*:\s*"(?!KILLED")$body"\s*,?\s*//g;
            $text =~ s/,(\s*\})/$1/g;
            my $hash = length($text);
            $hash = ($hash * 31 + $_) % 4294967291 for unpack('N*', $text . "\0\0\0");
            if ($hash eq $mark) { print "R $i $size $time $hash -\n"; return }
            print "R $i $size $time $hash ", length($text), "\n", $text, "\n";
        }
        sub board {
            my ($i, $fh, $size, $time, $start, $end, $limit, $cap) = @_;
            my $whole = $start == 0 && $end == 0 ? 1 : 0;
            my ($from, $stop) = ($start, $size);
            if ($whole || $end > 0) {
                $stop = $end if $end > 0;
                my $span = $limit;
                while (1) {
                    $from = $stop > $span ? $stop - $span : 0;
                    last if $from == 0;
                    my $byte = '';
                    seek($fh, $from - 1, 0);
                    read($fh, $byte, 1);
                    if ($byte ne "\n") {
                        my $skipped = <$fh>;
                        $from += length($skipped // '');
                    }
                    last if $from < $stop;
                    $span *= 2;
                }
            }
            seek($fh, $from, 0);
            my $at = $from;
            my @rows;
            while ($at < $stop) {
                my $line = <$fh>;
                last if !defined($line) || substr($line, -1) ne "\n";
                my $n = length($line);
                last if !$whole && $end == 0 && @rows && $at + $n - $from > $limit;
                my $epoch = '-';
                if ($line =~ /"time":"(\d{4})-(\d\d)-(\d\d)[ T](\d\d):(\d\d):(\d\d)"/) {
                    $epoch = POSIX::mktime($6, $5, $4, $3, $2 - 1, $1 - 1900, 0, 0, -1) // '-';
                }
                chop $line;
                if ($n > $cap) {
                    my $text = index($line, '"text":"');
                    if ($text >= 0) {
                        pos($line) = $text + 8;
                        if ($line =~ /\G($body)/g) {
                            my ($value, $after) = ($1, pos($line));
                            $line = substr($line, 0, $text + 8) . cut($value, $cap) . substr($line, $after);
                        }
                    }
                }
                push @rows, "$at $epoch " . length($line) . "\n$line\n";
                $at += $n;
            }
            print "B $i $size $time $from $at $whole ", ($end > 0 ? '-' : anchor($fh, $at)), ' ', scalar(@rows), "\n", @rows;
        }
        sub events {
            my ($i, $fh, $size, $time, $start, $end, $limit) = @_;
            my $whole = $start == 0 ? 1 : 0;
            seek($fh, $start, 0);
            my $at = $start;
            my (@rows, $planner, $names, $seen);
            my $max = -1;
            while (defined(my $line = <$fh>)) {
                last if substr($line, -1) ne "\n";
                my $from = $at;
                $at += length($line);
                my ($step, $type, $status) = head($line) or next;
                my $back = $rewinds{$type} && (!defined($seen) || $step <= $max);
                if ($rewinds{$type}) {
                    if ($whole && $step <= $max) {
                        pop @rows while @rows && $rows[-1][1] >= $step;
                        $max = $step;
                    }
                    $seen = 1;
                }
                $max = $step if $step > $max;
                my $row;
                if ($type eq 'USER_INPUT') {
                    $row = lead($step, $type, $status, stamp($line)) . ',"content":"' . (field($line, 'content', 3000) // '') . '"}';
                } elsif ($type eq 'PLANNER_RESPONSE') {
                    my ($list, $out, $wanted) = calls($line, 1);
                    ($planner, $names) = ($step, $list);
                    if (!@$list && $status !~ /\A(?:ERROR|INVALID)\z/) {
                        my $text = field($line, 'content', 4000);
                        $row = lead($step, $type, $status, stamp($line)) . ",\"content\":\"$text\"}" if defined $text && length $text;
                    } elsif ($wanted) {
                        $row = lead($step, $type, $status, stamp($line)) . ',"tool_calls":[' . join(',', @$out) . ']}';
                    }
                } elsif ($type eq 'GENERIC') {
                    if (!defined $planner) {
                        $row = "{\"step_index\":$step,\"type\":\"$type\",\"status\":\"$status\"}" unless $whole;
                    } else {
                        my $call = $step - $planner - 1;
                        $row = "{\"step_index\":$step,\"type\":\"$type\",\"status\":\"$status\"}"
                            if $call >= 0 && $call < @$names && $names->[$call][2];
                    }
                } elsif ($type eq 'SYSTEM_MESSAGE' && index($line, $restart) >= 0) {
                    $row = lead($step, $type, $status, stamp($line)) . ',"content":"' . message($line, 400) . '"}';
                }
                $row = "{\"step_index\":$step,\"type\":\"$type\",\"status\":\"$status\"}" if !defined($row) && $back && !$whole;
                push @rows, [$from, $step, $row] if defined $row;
            }
            my $last = scalar(@rows);
            if ($end > 0) { $last-- while $last > 0 && $rows[$last - 1][0] >= $end }
            my $first = $whole ? $last : 0;
            if ($whole) {
                my $left = $limit;
                while ($first > 0) {
                    my $cost = length($rows[$first - 1][2]) + 24;
                    last if $first < $last && $cost > $left;
                    $left -= $cost;
                    $first--;
                }
            }
            my $edge = $first < $last ? $rows[$first][0] : ($end > 0 ? 0 : $at);
            print "C $i $size $time $edge $at $whole ", ($first > 0 ? 1 : 0), ' ', ($end > 0 ? '-' : anchor($fh, $at)), ' ',
                $last - $first, "\n";
            print $rows[$_][2], "\n" for $first .. $last - 1;
        }
        sub member {
            my ($i, $fh, $size, $time, $start, $coordinator) = @_;
            my $whole = $start == 0 ? 1 : 0;
            seek($fh, $start, 0);
            my $at = $start;
            my @rows;
            my $max = -1;
            my ($names, $planner) = ([]);
            while (defined(my $line = <$fh>)) {
                last if substr($line, -1) ne "\n";
                $at += length($line);
                my ($step, $type, $status) = head($line) or next;
                if ($whole && $rewinds{$type} && $step <= $max) {
                    pop @rows while @rows && $rows[-1]{step} >= $step;
                    $max = $step;
                }
                $max = $step if $step > $max;
                my %row = (step => $step, type => $type, status => $status);
                my $json = lead($step, $type, $status, stamp($line));
                if ($status ne 'DONE' || $type eq 'ERROR_MESSAGE') {
                    my $error = field($line, 'error', 400);
                    if (defined $error && length $error) {
                        $json .= ",\"error\":\"$error\"";
                        $row{error} = 1;
                    }
                }
                if ($type eq 'PLANNER_RESPONSE') {
                    my $model = $line =~ /"model":"([^"\\]*)"/ ? $1 : '';
                    $json .= ",\"model\":\"$model\"" if length $model;
                    my ($list, $out) = calls($line, 0);
                    $json .= ',"tool_calls":[' . join(',', @$out) . ']' if @$out;
                    $row{calls} = $list;
                    $row{failed} = 1 if $status =~ /\A(?:ERROR|INVALID)\z/ || $row{error};
                    $row{kill} = 1 if grep { index($_, '"action":"kill"') >= 0 || index($_, '"action":"\"kill\""') >= 0 } @$out;
                } elsif ($type eq 'GENERIC') {
                    if ($status eq 'RUNNING' && $line =~ /background task with task id: ([^\s\\"]+)/) {
                        $row{task} = $1;
                        $json .= ",\"content\":\"background task with task id: $1\"";
                    }
                } elsif ($type eq 'SYSTEM_MESSAGE') {
                    my $text = message($line, 400);
                    if (index($text, $begin) >= 0) {
                        @rows = ();
                        $row{begin} = 1;
                    }
                    $row{ended} = $1 if $text =~ /(?:\A|content=)Task id \\"([^"\\]+)\\" (?:finished|was canceled)/;
                    $row{restart} = 1 if index($text, $restart) >= 0;
                    $json .= ",\"content\":\"$text\"";
                } elsif ($type eq 'ERROR_MESSAGE') {
                    $row{failed} = 1;
                }
                $row{json} = "$json}";
                push @rows, \%row;
            }
            my @chosen = 0 .. $#rows;
            if ($whole) {
                my (%keep, %open, $last, $calls, $work, $told, @park, $failed, @kills);
                for my $n (0 .. $#rows) {
                    my $row = $rows[$n];
                    my $type = $row->{type};
                    if ($row->{failed}) { $failed = $n unless defined $failed } else { $failed = undef }
                    if ($type eq 'PLANNER_RESPONSE') {
                        ($last, $calls) = ($n, $row->{calls});
                        push @kills, $n if !$coordinator && $row->{kill};
                        next if $row->{failed};
                        my @works = grep { $_->[3] && !($coordinator && $_->[0] eq 'swarm') } @$calls;
                        if (@works) {
                            $work = $n;
                            $told = $n if grep { $_->[4] } @works;
                            @park = ();
                        } elsif (!@$calls && !@park) {
                            @park = ($n);
                        }
                    } elsif ($type eq 'GENERIC' && defined $last) {
                        my $call = $row->{step} - $rows[$last]{step} - 1;
                        next if $call < 0 || $call >= @$calls;
                        my ($name, $daemon) = @{$calls->[$call]};
                        $open{$row->{task}} = [$last, $n] if defined $row->{task} && $shell{$name} && !$daemon;
                        @park = ($last, $n) if $name eq 'swarm_wait' && $row->{status} eq 'DONE' && !@park;
                    } elsif ($type eq 'SYSTEM_MESSAGE') {
                        delete $open{$row->{ended}} if defined $row->{ended};
                        %open = () if $row->{restart};
                    }
                }
                $keep{$_} = 1 for @park, @kills;
                $keep{$_} = 1 for grep { defined } $work, $told, $failed;
                $keep{$_} = 1 for map { @$_ } values %open;
                if (defined $last) {
                    $keep{$last} = 1;
                    for my $n ($last + 1 .. $#rows) { $keep{$n} = 1 if $rows[$n]{type} eq 'GENERIC' }
                }
                my $from = @rows > 24 ? @rows - 24 : 0;
                $keep{$_} = 1 for $from .. $#rows;
                @chosen = sort { $a <=> $b } keys %keep;
            }
            print "M $i $size $time $at $whole ", anchor($fh, $at), ' ', scalar(@chosen), "\n";
            print $rows[$_]{json}, "\n" for @chosen;
        }
        my ($base, @tails) = map { pack('H*', $_) } split /:/, shift(@ARGV), -1;
        print "HEELER-SWARM ", time, "\n";
        for my $i (0 .. $#ARGV) {
            my ($kind, $start, $end, $time, $limit, $mark, $anchor, $tail, $name) = split /:/, $ARGV[$i], -1;
            $name = pack('H*', $name) if $name =~ s/\A=//;
            my $path = $base . $name . $tails[$tail];
            my $fh;
            if (!open($fh, '<:raw', $path)) {
                print "X $i ", $! + 0, "\n";
                next;
            }
            my ($size, $now) = (stat($fh))[7, 9];
            if ($kind eq 'R') {
                next if $time && $size == $start && $now == $time;
                roster($i, $fh, $size, $now, $mark, $limit);
                next;
            }
            next if $end == 0 && $time && $size == $start && $now == $time;
            if ($start > 0) {
                if ($size < $start || ($anchor ne '-' && anchor($fh, $start) ne $anchor)) {
                    $start = 0;
                } elsif ($kind eq 'M' && $size - $start > $limit) {
                    $start = 0;
                }
            }
            if ($kind eq 'B') { board($i, $fh, $size, $now, $start, $end, $limit, $mark) }
            elsif ($kind eq 'C') { events($i, $fh, $size, $now, $start, $end, $limit) }
            else { member($i, $fh, $size, $now, $start, $mark) }
        }
        print "HEELER-SWARM END\n";
        """#
}
