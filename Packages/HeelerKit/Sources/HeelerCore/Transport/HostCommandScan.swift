import Foundation

package enum HostCommandScan {
    package enum Request: Sendable, Equatable {
        case outputs(folder: String, known: [String], limit: Int, tailLength: Int)
        case launches(transcript: String, end: UInt64, length: Int, terms: [String])
    }

    package struct Output: Sendable, Equatable {
        package var taskID: String
        package var size: UInt64
        package var tail: Data

        package init(taskID: String, size: UInt64, tail: Data) {
            self.taskID = taskID
            self.size = size
            self.tail = tail
        }
    }

    package struct Line: Sendable, Equatable {
        package var offset: UInt64
        package var data: Data

        package init(offset: UInt64, data: Data) {
            self.offset = offset
            self.data = data
        }
    }

    package enum Answer: Sendable, Equatable {
        case outputs([Output])
        case launches(newestFirst: [Line], first: UInt64)
    }

    package enum Failure: Error, Equatable {
        case unusable
    }

    package static let unavailableStatus: Int32 = 69
    package static let remoteSeconds: Int64 = 15
    package static let deadline: Duration = .seconds(25)
    package static let answerLimit = 512 << 10

    package static func script(_ request: Request) -> Data {
        let arguments =
            switch request {
            case .outputs(let folder, let known, let limit, let tailLength):
                ["O", folder, String(limit), String(tailLength), known.joined(separator: "/")]
            case .launches(let transcript, let end, let length, let terms):
                ["L", transcript, String(end), String(length), terms.joined(separator: "/"), String(answerLimit)]
            }
        return Data(
            """
            LC_ALL=C
            export LC_ALL
            PATH=/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin:$PATH
            export PATH
            command -v perl >/dev/null 2>&1 || exit \(unavailableStatus)
            exec perl - \(arguments.map(quoted).joined(separator: " ")) <<'__HEELER_COMMANDS_PERL__'
            \(program)
            __HEELER_COMMANDS_PERL__

            """.utf8)
    }

    package static func parse(stdout: Data, request: Request) throws -> Answer {
        var cursor = stdout.startIndex
        func bytes(_ count: Int) throws -> Data {
            guard count >= 0, stdout.distance(from: cursor, to: stdout.endIndex) > count else { throw Failure.unusable }
            let end = stdout.index(cursor, offsetBy: count)
            guard stdout[end] == 0x0A else { throw Failure.unusable }
            defer { cursor = stdout.index(after: end) }
            return Data(stdout[cursor..<end])
        }
        func fields() throws -> [String] {
            guard let newline = stdout[cursor...].firstIndex(of: 0x0A) else { throw Failure.unusable }
            defer { cursor = stdout.index(after: newline) }
            return String(decoding: stdout[cursor..<newline], as: UTF8.self).components(separatedBy: " ")
        }
        guard try fields() == ["HEELER-COMMANDS"] else { throw Failure.unusable }
        var outputs: [Output] = []
        var lines: [Line] = []
        while true {
            let row = try fields()
            switch (row.first, request) {
            case ("F", .outputs):
                guard row.count == 4, let size = UInt64(row[2]), let count = Int(row[3]) else { throw Failure.unusable }
                outputs.append(Output(taskID: row[1], size: size, tail: try bytes(count)))
            case ("L", .launches):
                guard row.count == 3, let offset = UInt64(row[1]), let count = Int(row[2]) else {
                    throw Failure.unusable
                }
                lines.append(Line(offset: offset, data: try bytes(count)))
            case ("END", .outputs):
                return .outputs(outputs)
            case ("END", .launches(_, let end, _, _)):
                guard row.count == 2, let first = UInt64(row[1]), first < end else { throw Failure.unusable }
                return .launches(newestFirst: lines, first: first)
            default:
                throw Failure.unusable
            }
        }
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static let program = source.split(separator: "\n").map { $0.drop { $0 == " " } }.joined(separator: "\n")

    private static let source = #"""
        use strict;
        use warnings;
        binmode STDOUT;
        my $kind = shift @ARGV;
        my $answer = "HEELER-COMMANDS\n";
        sub finish { print $answer, $_[0], "\n"; exit 0; }
        sub part {
            my ($path, $start, $length) = @_;
            my $data = '';
            open(my $file, '<', $path) or exit 70;
            binmode $file;
            seek($file, $start, 0) or exit 70;
            defined(read($file, $data, $length)) or exit 70;
            return $data;
        }
        if ($kind eq 'O') {
            my ($folder, $limit, $length, $known) = @ARGV;
            opendir(my $directory, $folder) or $!{ENOENT} ? finish('END') : exit 70;
            my %known = map { $_ => 1 } split m{/}, $known;
            my @files;
            while (defined(my $name = readdir $directory)) {
                next unless $name =~ /\A(b[A-Za-z0-9_-]{0,127})\.output\z/;
                my $id = $1;
                next if $known{$id};
                my @status = lstat "$folder/$name";
                push @files, [$id, @status[7, 9]] if @status && -f _;
            }
            @files = sort { $b->[2] <=> $a->[2] || $b->[0] cmp $a->[0] } @files;
            splice(@files, $limit) if @files > $limit;
            for my $file (@files) {
                my ($id, $size) = @$file;
                my $start = $size > $length ? $size - $length : 0;
                my $tail = $size > 0 ? part("$folder/$id.output", $start, $size - $start) : '';
                $answer .= "F $id $size " . length($tail) . "\n$tail\n";
            }
            finish('END');
        }
        my ($path, $end, $length, $terms, $limit) = @ARGV;
        my $start = $end > $length ? $end - $length : 0;
        my $data = part($path, $start, $end - $start);
        exit 70 if length($data) != $end - $start || substr($data, -1) ne "\n";
        my %terms = map { $_ => 1 } grep { length } split m{/}, $terms;
        sub matcher { my $any = join '|', map { quotemeta } sort keys %terms; return qr/compact_boundary|$any/ }
        my ($match, $cursor, $first) = (matcher(), length($data), $start);
        while ($cursor > 0) {
            my $from = $cursor > 1 ? rindex($data, "\n", $cursor - 2) + 1 : 0;
            last if $from == 0 && $start > 0;
            my $line = substr($data, $from, $cursor - 1 - $from);
            $cursor = $from;
            next unless $line =~ $match;
            $answer .= 'L ' . ($start + $from) . ' ' . length($line) . "\n$line\n";
            my $known = keys %terms;
            $terms{$1} = 1 while $line =~ /"tool_use_id"\s*:\s*"([^"\\]{1,200})"/g;
            $match = matcher() if keys(%terms) > $known;
            my $boundary = $line =~ /"subtype"\s*:\s*"compact_boundary"/;
            next unless $boundary || length($answer) > $limit;
            $first = $start + $from;
            last;
        }
        finish("END $first");
        """#
}
