import Foundation

package enum HostTranscriptSkim {
    package struct Profile: Sendable, Equatable {
        package var detailCap: Int
        package var bulkCap: Int
        package var wholeLines: [String]
        package var detailLines: [String]
        package var keptLines: [String]
        package var bulkLines: [String]
        package var stubLines: [String]
        package var exemptKeys: [String]
        package var discardKeys: [String]
        package var pageScale: Int
        package var maximumPage: Int
        package var search: Int
        package var outputLimit: Int
        package var tailOutputLimit: Int
        package var firstLineLength: Int

        package init(
            detailCap: Int, bulkCap: Int, wholeLines: [String], detailLines: [String], keptLines: [String],
            bulkLines: [String], stubLines: [String] = [], exemptKeys: [String], discardKeys: [String],
            pageScale: Int = 8, maximumPage: Int = 16 << 20, search: Int = 64 << 20, outputLimit: Int = 1 << 20,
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
            wholeLines: [
                #"[{,]"type":"(?:create|queued_command|queue-operation)""#,
                #""file_path":"[^"]*/\.claude/plans/"#,
            ],
            detailLines: [
                #"[{,]"type":"(?:tool_result|tool_use|server_tool_use|thinking|redacted_thinking|task_status)""#
            ],
            keptLines: [#"[{,]"type":"(?:user|assistant|system)""#],
            bulkLines: [#"[{,]"type":"(?:attachment|progress)""#],
            stubLines: [#"\A\{[^{]*"type":"(?:api-request[a-z-]*|file-history-[a-z]+)""#],
            exemptKeys: ["thinking", "plan", "command", "question", "preview", "label", "header", "description"],
            discardKeys: ["signature", "data", "base64"])

        package static let codex = Profile(
            detailCap: 1 << 10,
            bulkCap: 256,
            wholeLines: [
                #"\A\{[^{]*"type":"(?:session_meta|turn_context|retained_context)""#,
                #"\A\{[^{]*"payload":\{"type":"function_call_output"[^{]*"output":"\{\\"answers\\""#,
                #"\A\{[^{]*"payload":\{"type":"(?:message|function_call|custom_tool_call|local_shell_call|user_message|agent_message|agent_reasoning|agent_reasoning_raw_content|patch_apply_begin|patch_apply_end|task_complete|turn_aborted)""#,
            ],
            detailLines: [
                #"\A\{[^{]*"payload":\{"type":"item_completed"[^{]*"item":\{"type":"(?:CommandExecution|McpToolCall|DynamicToolCall|Extension|WebSearch)""#
            ],
            keptLines: [#"\A\{[^{]*"payload":\{"type":"item_completed""#],
            bulkLines: [
                #"\A\{[^{]*"type":"compacted""#,
                #"\A\{[^{]*"payload":\{"type":"(?:additional_tools|custom_tool_call_output)""#,
            ],
            stubLines: [
                #"\A\{[^{]*"type":"(?:world_state|token_usage_record|security_risk_score)","payload":\{"#,
                #"\A\{[^{]*"type":"event_msg","payload":\{"type":"token_count""#,
            ],
            exemptKeys: ["arguments", "command", "cmd", "name", "path", "call_id"],
            discardKeys: ["encrypted_content", "image_url", "signature", "data", "base64"],
            firstLineLength: 1 << 20)

        package static let agy = Profile(
            detailCap: 1 << 10,
            bulkCap: 256,
            wholeLines: [#"\A\{[^{]*"type":"(?:USER_INPUT|PLANNER_RESPONSE|ERROR_MESSAGE|CHECKPOINT)""#],
            detailLines: [#"\A\{[^{]*"type":"(?:GENERIC|SYSTEM_MESSAGE)""#],
            keptLines: [],
            bulkLines: [],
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
        package var lookup: Lookup?
        package var continuation: Continuation?

        package init(
            path: String, start: UInt64, end: UInt64, profile: Profile, isTail: Bool = false, anchorLength: Int = 0,
            headLength: Int = 0, lookup: Lookup? = nil, continuation: Continuation? = nil
        ) {
            self.path = path
            self.start = start
            self.end = end
            self.profile = profile
            self.isTail = isTail
            self.anchorLength = anchorLength
            self.headLength = headLength
            self.lookup = lookup
            self.continuation = continuation
        }
    }

    package struct Continuation: Sendable, Equatable {
        package var anchor: Data
        package var anchorEnd: UInt64

        package init(anchor: Data, anchorEnd: UInt64) {
            self.anchor = anchor
            self.anchorEnd = anchorEnd
        }
    }

    package struct Lookup: Sendable, Equatable {
        package var alternatives: [String]
        package var region: UInt64
        package var probe: String
        package var probeLimit: Int
        package var knownSize: UInt64?

        package init(
            alternatives: [String], region: UInt64, probe: String, probeLimit: Int, knownSize: UInt64? = nil
        ) {
            self.alternatives = alternatives
            self.region = region
            self.probe = probe
            self.probeLimit = probeLimit
            self.knownSize = knownSize
        }
    }

    package struct Found: Sendable, Equatable {
        package var index: Int
        package var size: UInt64
        package var modificationTime: UInt32?
        package var probe: Data?

        package init(index: Int, size: UInt64, modificationTime: UInt32?, probe: Data?) {
            self.index = index
            self.size = size
            self.modificationTime = modificationTime
            self.probe = probe
        }
    }

    package struct Window: Sendable, Equatable {
        package var first: UInt64
        package var end: UInt64
        package var lines: [ChatLine]
        package var anchor: Data?
        package var head: Data?
        package var firstLine: Data?
        package var found: Found?

        package init(
            first: UInt64, end: UInt64, lines: [ChatLine], anchor: Data? = nil, head: Data? = nil,
            firstLine: Data? = nil, found: Found? = nil
        ) {
            self.first = first
            self.end = end
            self.lines = lines
            self.anchor = anchor
            self.head = head
            self.firstLine = firstLine
            self.found = found
        }
    }

    package enum Page: Sendable, Equatable {
        case lines(Window)
        case noLineStart
        case rewritten
        case missing
    }

    package enum Failure: Error, Equatable {
        case unusable
    }

    package static let unavailableStatus: Int32 = 69
    package static let remoteSeconds: Int64 = 40
    package static let deadline: Duration = .seconds(60)
    package static let unknownKey = "?"
    package static let arrayElementKey = "[]"
    package static let encodedKey = "~"
    package static let encodedLength = 4 << 10

    package static func script(_ request: Request) -> Data {
        let profile = request.profile
        let arguments = [
            hex(request.path), hex(profile.wholeLines.joined(separator: "\n")),
            hex(profile.detailLines.joined(separator: "\n")), hex(profile.keptLines.joined(separator: "\n")),
            hex(profile.bulkLines.joined(separator: "\n")), hex(profile.exemptKeys.joined(separator: ",")),
            hex(profile.discardKeys.joined(separator: ",")), String(request.start), String(request.end),
            String(max(profile.detailCap, 64)), String(max(profile.bulkCap, 64)), String(max(profile.outputLimit, 1)),
            request.isTail ? "1" : "0", String(max(request.anchorLength, 0)), String(max(request.headLength, 0)),
            String(request.isTail ? max(profile.firstLineLength, 0) : 0),
            hex(profile.stubLines.joined(separator: "\n")), String(request.lookup?.region ?? 0),
            hex(request.lookup?.probe ?? ""), String(max(request.lookup?.probeLimit ?? 0, 0)),
            (request.lookup?.alternatives ?? []).map(hex).joined(separator: ","),
            String(request.lookup?.knownSize ?? 0), String(request.continuation == nil ? 0 : encodedLength),
            String(request.continuation?.anchorEnd ?? 0), hex(request.continuation?.anchor ?? Data()),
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
        guard let header = reader.line() else { throw Failure.unusable }
        switch header {
        case "HEELER-SKIM MISSING": return .missing
        case "HEELER-SKIM REWRITTEN": return .rewritten
        default: break
        }
        let fields = header.split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 4, fields[0] == "HEELER-SKIM", fields[1] == "LINES",
            let first = Int64(fields[2]), let count = Int(fields[3]), count >= 0
        else { throw Failure.unusable }
        var lines: [ChatLine] = []
        lines.reserveCapacity(count)
        var expectedOffset: UInt64?
        for _ in 0..<count {
            guard let recordHeader = reader.line() else { throw Failure.unusable }
            let parts = recordHeader.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 4, let offset = UInt64(parts[0]), let length = Int(parts[1]),
                let bodyLength = Int(parts[2]), length >= 0, bodyLength >= 0,
                let body = reader.bytes(bodyLength), reader.newline()
            else { throw Failure.unusable }
            if let expectedOffset, expectedOffset != offset { throw Failure.unusable }
            let keys: Set<String>? = parts[3] == "=" ? nil : Set(parts[3].split(separator: ",").map(String.init))
            if keys == nil, body.count != length { throw Failure.unusable }
            if let keys, keys.isEmpty { throw Failure.unusable }
            let line = ChatLine(offset: offset, length: length, data: body, shortenedKeys: keys)
            guard request.lookup != nil || (line.offset >= request.start && line.end <= request.end) else {
                throw Failure.unusable
            }
            expectedOffset = line.end
            lines.append(line)
        }
        guard let footer = reader.line(), reader.isAtEnd else { throw Failure.unusable }
        let ending = footer.split(separator: " ", omittingEmptySubsequences: false)
        guard ending.count == (request.lookup == nil ? 6 : 10), ending[0] == "HEELER-SKIM", ending[1] == "END",
            let end = UInt64(ending[2]), let anchor = optionalHex(ending[3]), let head = optionalHex(ending[4]),
            let skimmedFirstLine = optionalHex(ending[5])
        else { throw Failure.unusable }
        var found: Found?
        var lower = request.start
        var upper = request.end
        if let lookup = request.lookup {
            guard request.isTail, let index = Int(ending[6]), (0...lookup.alternatives.count).contains(index),
                let size = UInt64(ending[7]), let modified = Int64(ending[8]), let probe = optionalHex(ending[9])
            else { throw Failure.unusable }
            found = Found(index: index, size: size, modificationTime: UInt32(exactly: modified), probe: probe)
            lower = size > lookup.region ? size - lookup.region : 0
            upper = size
        }
        guard let firstLine = lines.first else {
            guard first == -1 else { throw Failure.unusable }
            if let found, let known = request.lookup?.knownSize, found.size == known, end == known {
                return .lines(
                    Window(
                        first: end, end: end, lines: [], anchor: anchor, head: head, firstLine: skimmedFirstLine,
                        found: found))
            }
            return .noLineStart
        }
        guard first >= 0, UInt64(first) == firstLine.offset, lines.last?.end == end,
            firstLine.offset >= lower, end <= upper, request.isTail || end == request.end
        else {
            throw Failure.unusable
        }
        return .lines(
            Window(
                first: firstLine.offset, end: end, lines: lines, anchor: anchor, head: head,
                firstLine: skimmedFirstLine, found: found))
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
        hex(Data(text.utf8))
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private static let program = #"""
        use strict;
        use warnings;
        binmode STDOUT;
        my ($path, $whole, $detail, $kept, $bulk, $exempt, $discard) = map { pack("H*", $_) } @ARGV[0 .. 6];
        my ($start, $end, $detailCap, $bulkCap, $limit, $tail, $anchorLength, $headLength, $firstLength) = @ARGV[7 .. 15];
        my $gate = $bulkCap < $detailCap ? $bulkCap : $detailCap;
        my $stub = pack("H*", $ARGV[16]);
        my ($region, $probe, $probeLimit) = ($ARGV[17], pack("H*", $ARGV[18]), $ARGV[19]);
        my @paths = ($path, map { pack("H*", $_) } split(/,/, $ARGV[20]));
        my $known = $ARGV[21] // 0;
        my ($encoded, $proofEnd, $proof) = ($ARGV[22] // 0, $ARGV[23] // 0, pack("H*", $ARGV[24] // ''));
        my @patterns = map { [map { qr/$_/ } split /\n/] } ($stub, $whole, $detail, $bulk, $kept);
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
        sub skeleton {
            my ($line) = @_;
            return '' unless $line =~ /\A\s*\{/;
            my ($depth, $top, $pay, $item, $ans) = (0);
            my (@expect, @key);
            my ($in_pay, $in_item) = (0, 0);
            while ($line =~ /("(?:(?:[^"\\]++|\\.){1,30000}+)*+"|[{\[\]}:,])/g) {
                my $t = $1;
                if ($t eq '{' || $t eq '[') {
                    if ($depth == 1 && defined($expect[1]) && $expect[1] eq 'v' && defined($key[1]) && $key[1] eq '"payload"' && $t eq '{') {
                        $in_pay = 1;
                    } elsif ($in_pay && $depth == 2 && defined($expect[2]) && $expect[2] eq 'v' && defined($key[2]) && $key[2] eq '"item"' && $t eq '{') {
                        $in_item = 1;
                    }
                    $expect[$depth] = ',' if $depth > 0 && (!defined($expect[$depth]) || $expect[$depth] ne 'a');
                    $depth++;
                    $expect[$depth] = ($t eq '{') ? 'k' : 'a';
                    $key[$depth] = '';
                } elsif ($t eq '}' || $t eq ']') {
                    $in_pay = 0 if $depth == 2;
                    $in_item = 0 if $depth == 3;
                    $depth--;
                    last if $depth <= 0;
                } elsif ($t eq ':') {
                    $expect[$depth] = 'v' if defined($expect[$depth]) && $expect[$depth] eq ':';
                } elsif ($t eq ',') {
                    $expect[$depth] = (defined($expect[$depth]) && $expect[$depth] eq 'a') ? 'a' : 'k';
                    $key[$depth] = '';
                } else {
                    my $st = defined($expect[$depth]) ? $expect[$depth] : '';
                    if ($st eq 'k') {
                        $key[$depth] = $t;
                        $expect[$depth] = ':';
                    } elsif ($st eq 'v') {
                        my $k = defined($key[$depth]) ? $key[$depth] : '';
                        if ($depth == 1 && $k eq '"type"') {
                            $top = $t unless defined $top;
                        } elsif ($in_pay && $depth == 2) {
                            $pay = $t if $k eq '"type"' && !defined $pay;
                            $ans = 1 if $k eq '"output"' && $t =~ /\A"\{\\"answers\\"/;
                        } elsif ($in_item && $depth == 3 && $k eq '"type"') {
                            $item = $t unless defined $item;
                        }
                        $expect[$depth] = ',';
                    }
                }
            }
            my @p;
            push @p, '"type":' . $top if defined $top;
            if (defined $pay || defined $item || $ans) {
                my @pp;
                push @pp, '"type":' . $pay if defined $pay;
                push @pp, '"output":"{\\"answers\\""' if $ans;
                push @pp, '"item":{"type":' . $item . '}' if defined $item;
                push @p, '"payload":{' . join(',', @pp) . '}';
            }
            return '{' . join(',', @p) . '}';
        }
        sub matched {
            for my $pattern (@{$_[1]}) {
                return $+[0] if $_[0] =~ $pattern;
            }
            return 0;
        }
        sub mode {
            my ($line) = @_;
            for my $i (0 .. $#patterns) {
                next unless matched($line, $patterns[$i]);
                if ($i == 4 && $detail =~ /\A\\A\\\{/) {
                    my $skel = skeleton($line);
                    return $modes[2] if length($skel) && matched($skel, $patterns[2]);
                }
                return $modes[$i];
            }
            my $skel = skeleton($line);
            if (length($skel)) {
                for my $i (1 .. $#patterns) {
                    return $modes[$i] if matched($skel, $patterns[$i]);
                }
            }
            return 1;
        }
        sub shorten {
            my ($line, $mode) = @_;
            my %cut;
            $line =~ s{(?:("(?:(?:[^"\\]++|\\.){1,30000}+)*+")(\s*:\s*))?"((?:(?:[^"\\]++|\\.){1,30000}+)*+)"}{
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
        sub strip {
            my ($line) = @_;
            my $cut = 0;
            $line =~ s{(?:("(?:(?:[^"\\]++|\\.){1,30000}+)*+")(\s*:\s*))?"((?:(?:[^"\\]++|\\.){1,30000}+)*+)"}{
                my ($k, $sep, $v) = ($1, $2, $3);
                my $lead = defined($k) ? $k . $sep : '';
                my $strip = length($v) > $encoded && defined($k) && $discard{substr($k, 1, -1)}
                    && $v !~ m{[^A-Za-z0-9+/=_:;,.-]};
                $cut = 1 if $strip;
                $lead . '"' . ($strip ? '' : $v) . '"';
            }ge;
            return ($line, $cut ? '~' : '=');
        }
        sub finish { print $_[0]; exit 0; }
        my ($fh, $index);
        for my $i (0 .. ($region > 0 ? $#paths : 0)) {
            open(my $candidate, '<:raw', $paths[$i]) or next;
            next if $region > 0 && !(-f $candidate && -s _);
            ($fh, $index) = ($candidate, $i);
            last;
        }
        finish("HEELER-SKIM MISSING\n") unless defined $fh;
        my $size = -s $fh;
        ($start, $end) = ($size > $region ? $size - $region : 0, $size) if $region > 0;
        ($start, $end) = ($size, $size) if $region > 0 && $known > 0 && $size == $known;
        finish("HEELER-SKIM REWRITTEN\n") if !defined($size) || $size < $end;
        my $byte;
        if (length($proof)) {
            my $bytes = '';
            seek($fh, $proofEnd - length($proof), 0) or exit 70;
            defined(read($fh, $bytes, length($proof))) or exit 70;
            finish("HEELER-SKIM REWRITTEN\n") if $bytes ne $proof;
        }
        if ($end > 0 && !$tail) {
            seek($fh, $end - 1, 0) or exit 70;
            (read($fh, $byte, 1) // 0) == 1 or exit 70;
            finish("HEELER-SKIM REWRITTEN\n") if $byte ne "\n";
        }
        my $off = $start;
        seek($fh, $start, 0) or exit 70;
        if ($start > 0 && $start < $size) {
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
            push @rows, [$off, $n - 1, '=', $line];
            $off += $n;
        }
        my $from = scalar(@rows);
        my $budget = $limit;
        while ($from > 0) {
            my $row = $rows[$from - 1];
            my $line = $row->[3];
            if ($encoded > 0) {
                @$row[3, 2] = strip($line) if length($line) > $encoded;
            } elsif (length($line) > $gate) {
                my $mode = mode($line);
                if ($mode == 3) {
                    my $prefix = substr($line, 0, matched($line, $patterns[0]));
                    my $open = () = $prefix =~ /\{/g;
                    @$row[3, 2] = ($prefix . ('}' x $open), '?');
                } else {
                    @$row[3, 2] = shorten($line, $mode);
                }
            }
            my $cost = length($row->[3]) + 64;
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
        my $found = '';
        if ($region > 0) {
            my $proof = '-';
            if (length($probe) && $probeLimit > $headLength) {
                my $bytes = '';
                seek($fh, 0, 0) or exit 70;
                defined(read($fh, $bytes, $probeLimit)) or exit 70;
                my $at = 0;
                while ((my $newline = index($bytes, "\n", $at)) >= 0) {
                    if (substr($bytes, $at, $newline - $at) =~ /$probe/) {
                        $proof = unpack('H*', substr($bytes, 0, $newline + 1)) if $newline + 1 > $headLength;
                        last;
                    }
                    $at = $newline + 1;
                }
            }
            $found = join(' ', '', $index, $size, (stat($fh))[9] // -1, $proof);
        }
        print "HEELER-SKIM END $stop $anchor $head $firstLine$found\n";
        """#
}
