import Foundation

package enum HostConversationScan {
    package enum Program: String, CaseIterable, Sendable {
        case claude
        case codex
        case agy
        case pi
        case omp
        case grok
        case droid
        case amp
    }

    package struct Cursor: Sendable, Equatable, Hashable {
        package let modified: UInt32
        package let key: String

        package init(modified: UInt32, key: String) {
            self.modified = modified
            self.key = key
        }
    }

    package struct Request: Sendable, Equatable {
        package var roots: [Program: [String]]
        package var windowDays: Int
        package var transcriptLimit: Int
        package var headBudget: Int
        package var claudeHeadBytes: Int
        package var claudeTailBytes: Int
        package var codexHeadBytes: Int
        package var codexIndexTailBytes: Int
        package var agyHeadBytes: Int
        package var piHeadBytes: Int
        package var grokSummaryBytes: Int
        package var droidHeadBytes: Int
        package var annotationBytes: Int
        package var nonce: String
        package var cursors: [Program: Cursor]
        package var cutoff: UInt32?
        package var ampLimit: Int?

        package init(roots: [Program: [String]], windowDays: Int, transcriptLimit: Int, headBudget: Int, claudeHeadBytes: Int, claudeTailBytes: Int, codexHeadBytes: Int, codexIndexTailBytes: Int, agyHeadBytes: Int, piHeadBytes: Int, grokSummaryBytes: Int, droidHeadBytes: Int, annotationBytes: Int, nonce: String, cursors: [Program: Cursor] = [:], cutoff: UInt32? = nil, ampLimit: Int? = nil) {
            self.roots = roots
            self.windowDays = windowDays
            self.transcriptLimit = transcriptLimit
            self.headBudget = headBudget
            self.claudeHeadBytes = claudeHeadBytes
            self.claudeTailBytes = claudeTailBytes
            self.codexHeadBytes = codexHeadBytes
            self.codexIndexTailBytes = codexIndexTailBytes
            self.agyHeadBytes = agyHeadBytes
            self.piHeadBytes = piHeadBytes
            self.grokSummaryBytes = grokSummaryBytes
            self.droidHeadBytes = droidHeadBytes
            self.annotationBytes = annotationBytes
            self.nonce = nonce
            self.cursors = cursors
            self.cutoff = cutoff
            self.ampLimit = ampLimit
        }
    }

    package enum Annotation: Sendable, Equatable {
        case contents(Data)
        case tooLarge
    }

    package struct Entry: Sendable, Equatable {
        package let modified: UInt32
        package let name: String
        package var lines: [Data] = []
        package var hasTranscript = false
        package var annotation: Annotation?
        package var folder: String?
    }

    package struct Section: Sendable, Equatable {
        package let root: String
        package var isUnreadable = false
        package var hasMore = false
        package var entries: [Entry] = []
        package var indexLines: [Data] = []
        package var output: [Data] = []
        package var errors: [Data] = []
        package var exitStatus: Int32?
    }

    package typealias Listing = [Program: [Section]]

    package enum Failure: Error, Equatable {
        case root(String)
        case malformed
    }

    package static let remoteSeconds: Int64 = 20
    package static let deadline: Duration = .seconds(30)
    package static let outputCap = 1_048_576
    package static let longStringBytes = 1_024
    package static let metadataLineBytes = 16_384
    package static let indexLineBytes = 4_096
    package static let agyLineBytes = 4_096
    package static let claudeDirectoryLines = 3
    package static let ampSeconds = 10
    package static let ampOutputBytes = 262_144
    package static let ampErrorBytes = 2_048

    private static let uuidGlob = "????????-????-????-????-????????????"

    package static func makeNonce() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<12).map { _ in
            String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator))
        }.joined()
    }

    package static func beginMarker(_ nonce: String) -> String { "__HEELER_RESUME_BEGIN_\(nonce)" }
    package static func endMarker(_ nonce: String) -> String { "__HEELER_RESUME_END_\(nonce)" }
    package static func splitMarker(_ nonce: String) -> String { "__HEELER_RESUME_SPLIT_\(nonce)" }

    package static func script(_ request: Request) throws -> Data {
        guard request.nonce.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }), !request.nonce.isEmpty else {
            throw Failure.malformed
        }
        for root in request.roots.values.joined() where !RemoteFilePath.isAcceptable(root) {
            throw Failure.root(root)
        }
        for cursor in request.cursors.values {
            guard !cursor.key.isEmpty,
                cursor.key.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ".") })
            else {
                throw Failure.malformed
            }
        }
        let days = max(1, request.windowDays) + 2
        let cutoff = request.cutoff ?? 0
        let ampLimit = max(1, request.ampLimit ?? request.transcriptLimit)
        var calls: [String] = []
        var ampCalls: [String] = []
        var scans: [String] = []
        for program in Program.allCases {
            guard let roots = request.roots[program] else { continue }
            let cursor = request.cursors[program]
            let beforeModified = cursor.map { String($0.modified) } ?? ""
            let beforeKey = cursor.map { $0.key.lowercased() } ?? ""
            for (index, root) in roots.enumerated() {
                let target =
                    switch program {
                    case .claude: RemoteFilePath.join(root, "projects")
                    case .codex, .agy, .grok: root
                    case .pi, .omp, .droid: RemoteFilePath.join(root, "sessions")
                    case .amp: root
                    }
                let begin = "printf 'P \(program.rawValue) \(index)\\n'"
                let end = "printf 'E \(program.rawValue) \(index)\\n'"
                if program == .amp {
                    ampCalls += [begin, "scan_amp \(quoted(target))", end]
                } else {
                    let arguments = "\(quoted(target)) \(quoted(beforeModified)) \(quoted(beforeKey))"
                    calls += [begin, "scan_\(program.rawValue) \(arguments)", end]
                    scans.append("\(program.rawValue) \(index) \(arguments)")
                }
            }
        }
        if !calls.isEmpty {
            calls = ["perl -C0 -e \"$PL\" \(scans.joined(separator: " ")) || {"] + calls + ["}"]
        }
        let body = #"""
            LC_ALL=C
            export LC_ALL
            PATH=/usr/bin:/bin:/usr/sbin:/sbin:$PATH
            export PATH
            exec 2>/dev/null
            set -f
            if stat -L -c %Y / >/dev/null; then
                SF=-c
                FM='%Y %s %n'
            elif stat -L -f %m / >/dev/null; then
                SF=-f
                FM='%m %z %N'
            else
                exit 3
            fi
            CF=\#(cutoff)
            M='\#(splitMarker(request.nonce))'
            SH='\#(shrinkFunction)'
            CLF='\#(claudeFilterProgram)'
            PIF='\#(piFilterProgram)'
            GRN='\#(grokNewestProgram)'
            DRF='\#(droidFilterProgram)'
            CN='\#(codexNewestProgram)'
            CA=$SH'\#(claudeProgram)'
            CO=$SH'\#(codexProgram)'
            IX='\#(indexProgram)'
            AM='\#(agyNewestProgram)'
            AG='\#(agyHeadProgram)'
            PH=$SH'{ print "L " shrink($0) }'
            PL='\#(perlProgram(request, days: days, cutoff: cutoff))'
            XP="\#(HerdrHostPath.extraPATH)"
            u() {
                if [ -e "$1" ] && { [ ! -r "$1" ] || [ ! -x "$1" ]; }; then printf 'U\n'; fi
            }
            scan_claude() {
                u "$1"
                find -L "$1/" -mindepth 2 -maxdepth 2 -type f -name '\#(uuidGlob).jsonl' -size +0 -mtime -\#(days) -exec stat -L $SF "$FM" {} + | awk -v co=$CF -v bm="$2" -v bk="$3" "$CLF" | sort -k1,1rn -k2,2r | {
                    n=0
                    while read -r m k z p; do
                        if [ "$n" -ge \#(request.transcriptLimit) ]; then
                            printf 'T\n'
                            break
                        fi
                        n=$((n + 1))
                        printf 'F %s %s\n' "$m" "${p##*/}"
                        {
                            head -c \#(request.claudeHeadBytes) "$p"
                            printf '\n%s\n' "$M"
                            if [ "$z" -gt \#(request.claudeHeadBytes) ]; then
                                t=$((z - \#(request.claudeHeadBytes)))
                                if [ "$t" -gt \#(request.claudeTailBytes) ]; then t=\#(request.claudeTailBytes); fi
                                tail -c "$t" "$p"
                                printf '\n%s\n' "$M"
                            fi
                        } | awk -v m="$M" -v lim=\#(longStringBytes) -v cap=\#(metadataLineBytes) "$CA"
                    done
                }
            }
            scan_codex() {
                u "$1/sessions"
                find -L "$1/sessions/" -mindepth 4 -maxdepth 4 -type f -name 'rollout-*.jsonl' -mtime -\#(days) -exec stat -L $SF "$FM" {} + | awk -v co=$CF -v bm="$2" -v bk="$3" "$CN" | sort -k1,1rn -k2,2r | {
                    n=0
                    ids=
                    while read -r m k p; do
                        if [ "$n" -ge \#(request.headBudget) ]; then
                            printf 'T\n'
                            break
                        fi
                        f=${p##*/}
                        ids="$ids $k"
                        n=$((n + 1))
                        printf 'F %s %s\n' "$m" "$f"
                        {
                            head -c \#(request.codexHeadBytes) "$p"
                            printf '\n%s\n' "$M"
                        } | awk -v m="$M" -v lim=\#(longStringBytes) "$CO"
                    done
                    x=$1/session_index.jsonl
                    if [ -n "$ids" ] && [ -f "$x" ]; then
                        z=$(wc -c < "$x")
                        z=${z##* }
                        if [ "$z" -gt \#(request.codexIndexTailBytes) ]; then
                            {
                                tail -c \#(request.codexIndexTailBytes) "$x"
                                printf '\n%s\n' "$M"
                            } | awk -v m="$M" -v ids="$ids" -v cap=\#(indexLineBytes) -v drop=1 "$IX"
                        else
                            {
                                cat "$x"
                                printf '\n%s\n' "$M"
                            } | awk -v m="$M" -v ids="$ids" -v cap=\#(indexLineBytes) "$IX"
                        fi
                    fi
                }
            }
            scan_agy() {
                u "$1/conversations"
                find "$1/conversations/" -mindepth 1 -maxdepth 1 -type f \( -name '\#(uuidGlob).db' -o -name '\#(uuidGlob).db-wal' \) -mtime -\#(days) -exec stat -L $SF "$FM" {} + | awk -v co=$CF -v bm="$2" -v bk="$3" "$AM" | sort -k1,1rn -k2,2r | {
                    n=0
                    while read -r m k i; do
                        if [ "$n" -ge \#(request.headBudget) ]; then
                            printf 'T\n'
                            break
                        fi
                        n=$((n + 1))
                        printf 'F %s %s\n' "$m" "$i"
                        f=$1/brain/$i/.system_generated/logs/transcript_full.jsonl
                        if [ -s "$f" ]; then
                            printf 'S\n'
                            {
                                head -c \#(request.agyHeadBytes) "$f"
                                printf '\n%s\n' "$M"
                            } | awk -v m="$M" -v cap=\#(agyLineBytes) "$AG"
                        fi
                        a=$1/annotations/$i.pbtxt
                        if [ -f "$a" ]; then
                            z=$(wc -c < "$a")
                            z=${z##* }
                            if [ "$z" -gt \#(request.annotationBytes) ]; then
                                printf 'B\n'
                            else
                                printf 'A %s\n' "$(od -An -v -tx1 "$a" | tr -d ' \n')"
                            fi
                        fi
                    done
                }
            }
            scan_pi() {
                u "$1"
                find -L "$1/" -mindepth 2 -maxdepth 2 -type f -name '*\#(uuidGlob).jsonl' -size +0 -mtime -\#(days) -exec stat -L $SF "$FM" {} + | awk -v co=$CF -v bm="$2" -v bk="$3" "$PIF" | sort -k1,1rn -k2,2r | {
                    n=0
                    while read -r m k z p; do
                        if [ "$n" -ge \#(request.transcriptLimit) ]; then
                            printf 'T\n'
                            break
                        fi
                        n=$((n + 1))
                        printf 'F %s %s\n' "$m" "${p##*/}"
                        head -c \#(request.piHeadBytes) "$p" | head -n 2 | awk -v lim=\#(longStringBytes) "$PH"
                    done
                }
            }
            scan_omp() {
                scan_pi "$1" "$2" "$3"
            }
            scan_grok() {
                u "$1/sessions"
                u "$1/agent-host/sessions"
                {
                    find -L "$1/sessions/" -mindepth 3 -maxdepth 3 -type f -name summary.json -size +0 -mtime -\#(days) -exec stat -L $SF "$FM" {} +
                    find -L "$1/agent-host/sessions/" -mindepth 2 -maxdepth 2 -type f -name meta.json -size +0 -mtime -\#(days) -exec stat -L $SF "$FM" {} +
                } | awk -v co=$CF -v bm="$2" -v bk="$3" -v maxz=\#(request.grokSummaryBytes) "$GRN" | sort -k1,1rn -k2,2r | {
                    n=0
                    while read -r m k z p; do
                        d=${p%/*}
                        case $p in
                            */meta.json)
                                [ -e "$d/grok-last-active-at" ] || continue
                                [ -e "$d/grok-side-question" ] && continue
                                ;;
                        esac
                        if [ "$n" -ge \#(request.headBudget) ]; then
                            printf 'T\n'
                            break
                        fi
                        n=$((n + 1))
                        printf 'F %s %s\n' "$m" "${d##*/}"
                        tr '\n' ' ' < "$p" | awk -v lim=\#(longStringBytes) "$PH"
                    done
                }
            }
            scan_droid() {
                u "$1"
                find -L "$1/" -mindepth 2 -maxdepth 2 -type f -name '\#(uuidGlob).jsonl' -size +0 -mtime -\#(days) -exec stat -L $SF "$FM" {} + | awk -v co=$CF -v bm="$2" -v bk="$3" "$DRF" | sort -k1,1rn -k2,2r | {
                    n=0
                    while read -r m k z p; do
                        d=${p%/*}
                        d=${d##*/}
                        grep -q '"role":"user","content":\[{' "$p" || continue
                        if [ "$n" -ge \#(request.headBudget) ]; then
                            printf 'T\n'
                            break
                        fi
                        n=$((n + 1))
                        printf 'F %s %s\n' "$m" "${p##*/}"
                        printf 'D %s\n' "$d"
                        head -c \#(request.droidHeadBytes) "$p" | head -n 1 | awk -v lim=\#(longStringBytes) "$PH"
                    done
                }
            }
            scan_amp() {
                f=$1/device-id.json
                [ -f "$f" ] || return 0
                i=$(sed -n 's/.*"installationID"[^"]*"\([A-Za-z0-9._-]*\)".*/\1/p' "$f" | head -n 1)
                if [ -z "$i" ]; then printf 'Z 2\n'; return 0; fi
                a=$(PATH="$XP:$PATH"; command -v amp) || a=
                case $a in /*) ;; *) printf 'Z 127\n'; return 0 ;; esac
                t=$(mktemp -d) || { printf 'Z 1\n'; return 0; }
                PATH="$XP:$PATH" "$a" threads list --json --limit \#(ampLimit) --installation-id "$i" </dev/null >"$t/o" 2>"$t/e" &
                k=$!
                ( sleep \#(ampSeconds); kill "$k" ) >/dev/null 2>&1 &
                w=$!
                wait "$k"
                s=$?
                kill "$w" >/dev/null 2>&1
                head -c \#(ampOutputBytes) "$t/o" | awk '{ print "J " $0 }'
                head -c \#(ampErrorBytes) "$t/e" | awk 'NF && n < 3 { n++; print "X " $0 }'
                printf 'Z %s\n' "$s"
                rm -rf "$t"
            }
            {
            printf '%s\n' '\#(beginMarker(request.nonce))'
            \#((calls + ampCalls).joined(separator: "\n"))
            printf '%s\n' '\#(endMarker(request.nonce))'
            } | head -c \#(outputCap)

            """#
        return Data(body.replacingOccurrences(of: "\n +", with: "\n", options: .regularExpression).utf8)
    }

    package static func parse(stdout: Data, request: Request) throws -> Listing {
        let lines = stdout.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        let begin = Data(beginMarker(request.nonce).utf8)
        let end = Data(endMarker(request.nonce).utf8)
        guard let start = lines.firstIndex(where: { Data($0) == begin }) else { throw Failure.malformed }
        var listing: Listing = [:]
        var current: (program: Program, index: Int, section: Section)?
        for raw in lines[(start + 1)...] {
            let line = Data(raw)
            if line == end { break }
            guard let tag = line.first, line.count == 1 || line.dropFirst().first == UInt8(ascii: " ") else { continue }
            let payload = line.count > 2 ? Data(line.dropFirst(2)) : Data()
            switch tag {
            case UInt8(ascii: "P"):
                current = nil
                guard let (program, index) = sectionKey(payload),
                    let roots = request.roots[program], roots.indices.contains(index)
                else { continue }
                current = (program, index, Section(root: roots[index]))
            case UInt8(ascii: "E"):
                guard let open = current, let (program, index) = sectionKey(payload),
                    program == open.program, index == open.index
                else {
                    current = nil
                    continue
                }
                if listing[program, default: []].count == index {
                    listing[program, default: []].append(open.section)
                }
                current = nil
            case UInt8(ascii: "U"):
                current?.section.isUnreadable = true
            case UInt8(ascii: "T"):
                current?.section.hasMore = true
            case UInt8(ascii: "F"):
                guard current != nil, let entry = entry(payload) else { continue }
                current?.section.entries.append(entry)
            case UInt8(ascii: "S"):
                current?.section.lastEntry { $0.hasTranscript = true }
            case UInt8(ascii: "L"):
                current?.section.lastEntry { $0.lines.append(payload) }
            case UInt8(ascii: "N"):
                current?.section.indexLines.append(payload)
            case UInt8(ascii: "A"):
                let contents = hexBytes(payload)
                current?.section.lastEntry { $0.annotation = contents.map(Annotation.contents) }
            case UInt8(ascii: "B"):
                current?.section.lastEntry { $0.annotation = .tooLarge }
            case UInt8(ascii: "D"):
                let folder = String(decoding: payload, as: UTF8.self)
                guard !folder.isEmpty, !folder.contains("/") else { continue }
                current?.section.lastEntry { $0.folder = folder }
            case UInt8(ascii: "J"):
                current?.section.output.append(payload)
            case UInt8(ascii: "X"):
                current?.section.errors.append(payload)
            case UInt8(ascii: "Z"):
                current?.section.exitStatus = Int32(String(decoding: payload, as: UTF8.self))
            default:
                continue
            }
        }
        return listing.filter { program, sections in sections.count == request.roots[program]?.count }
    }

    private static func sectionKey(_ payload: Data) -> (Program, Int)? {
        let words = String(decoding: payload, as: UTF8.self).split(separator: " ")
        guard words.count == 2, let program = Program(rawValue: String(words[0])), let index = Int(words[1]) else {
            return nil
        }
        return (program, index)
    }

    private static func entry(_ payload: Data) -> Entry? {
        guard let space = payload.firstIndex(of: UInt8(ascii: " ")),
            let modified = UInt32(String(decoding: payload[payload.startIndex..<space], as: UTF8.self))
        else { return nil }
        let name = String(decoding: payload[payload.index(after: space)...], as: UTF8.self)
        guard !name.isEmpty, !name.contains("/") else { return nil }
        return Entry(modified: modified, name: name)
    }

    private static func hexBytes(_ payload: Data) -> Data? {
        guard payload.count.isMultiple(of: 2) else { return nil }
        var bytes = Data(capacity: payload.count / 2)
        var high: UInt8?
        for character in payload {
            guard let value = hexValue(character) else { return nil }
            if let pending = high {
                bytes.append(pending << 4 | value)
                high = nil
            } else {
                high = value
            }
        }
        return bytes
    }

    private static func hexValue(_ character: UInt8) -> UInt8? {
        switch character {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): character - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): character - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): character - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static func perlProgram(_ request: Request, days: Int, cutoff: UInt32) -> String {
        #"""
        use strict;
        my $now = time;
        my $cutsAtNUL = $^O =~ /bsd|darwin/;
        my $uuid = qr/.{8}-.{4}-.{4}-.{4}-.{12}/s;
        my %titles = (
            customTitle => qr/"type": *"custom-title"/, aiTitle => qr/"type": *"ai-title"/,
            summary => qr/"type": *"summary"/, relocated => qr/"type": *"relocated"/,
        );
        my ($beforeModified, $beforeKey, @listed);
        my $out = "";

        sub files {
            my ($folder, $depth, $name, $kind, @above) = @_;
            opendir my $handle, $folder or return ();
            my @found;
            for my $entry (readdir $handle) {
                my $path = "$folder/$entry";
                if ($depth > 1) {
                    next if $entry eq "." || $entry eq "..";
                    my ($device, $inode) = stat $path or next;
                    next if !-d _ || grep { $_ eq "$device $inode" } @above;
                    push @found, files($path, $depth - 1, $name, $kind, @above, "$device $inode");
                } elsif ($entry =~ $name) {
                    next if $kind eq "unlinked" && -l $path;
                    my ($size, $modified) = (stat $path)[7, 9] or next;
                    next if !-f _ || $kind eq "filled" && !$size || $now - $modified >= \#(days) * 86400;
                    push @found, index($path, "\n") < 0
                        ? [$modified, $size, $path]
                        : map { /^([0-9]+) +([0-9]+) (.*)/ ? [$1 + 0, $2 + 0, $3] : () } split /\n/, "$modified $size $path";
                }
            }
            return @found;
        }
        sub scan {
            my ($folder, @rest) = @_;
            $out .= "U\n" if -e $folder && !(-r _ && -x _);
            my ($device, $inode) = stat $folder or return ();
            return files($folder, @rest, "$device $inode");
        }
        sub list {
            my ($limit, $keyed, $describe, @rows) = @_;
            my %at;
            @listed = ();
            push @{$at{$_->[0]}}, $_ for grep { $_->[0] >= \#(cutoff) && ($beforeModified eq "" || $_->[0] <= $beforeModified) } @rows;
            for my $time (sort { $b <=> $a } keys %at) {
                for my $row (
                    sort { $b->[0] cmp $a->[0] || $a->[1] cmp $b->[1] }
                    map { my $line = "@$_"; $line =~ s/[ \t]+$//; [$line =~ /^[0-9]+([ \t]+[^ \t]+)/, $line, scalar @$_] }
                    grep { $beforeModified eq "" || $time < $beforeModified || $_->[1] lt $beforeKey }
                    map { $keyed->($_) }
                    @{$at{$time}}
                ) {
                    my ($modified, $key, @rest) = split /[ \t]+/, $row->[1], $row->[2];
                    my $text = $describe->(@rest);
                    next if !defined $text;
                    if (@listed >= $limit) { $out .= "T\n"; return }
                    push @listed, $key;
                    $out .= "F $modified $text";
                }
            }
        }
        sub base {
            return substr $_[0], 1 + rindex $_[0], "/";
        }
        sub parent {
            my ($path) = @_;
            $path =~ s/\/[^\/]*$//;
            return base($path);
        }
        sub session {
            my ($modified, $size, $path) = @{$_[0]};
            my $name = base($path);
            return length $name > 6 ? [$modified, lc substr($name, 0, -6), $size, $path] : ();
        }
        sub part {
            my ($path, $bytes, $fromEnd) = @_;
            open my $file, "<:raw", $path or return "";
            seek $file, -$bytes, 2 or seek $file, 0, 0 if $fromEnd;
            my $data;
            read $file, $data, $bytes;
            return $data;
        }
        sub lines {
            my @lines = split /\n/, $_[0], -1;
            if ($cutsAtNUL) { s/\0.*//s for @lines }
            return @lines;
        }
        sub shrink {
            my ($line) = @_;
            my ($short, $from) = ("", 0);
            while ((my $open = index $line, "\"", $from) >= 0) {
                my ($close, $slash) = ($open);
                do {
                    $slash = $close = index $line, "\"", $close + 1;
                    return $short . substr $line, $from if $close < 0;
                    $slash-- while $slash - 1 > $open && substr($line, $slash - 1, 1) eq "\\";
                } while ($close - $slash) % 2;
                $short .= substr $line, $from, $open - $from;
                $short .= $close - $open > \#(longStringBytes + 1) ? "\"\"" : substr $line, $open, $close - $open + 1;
                $from = $close + 1;
            }
            return $short . substr $line, $from;
        }
        sub claude {
            my ($size, $path) = @_;
            my @lines = lines(part($path, \#(request.claudeHeadBytes)));
            pop @lines;
            if ($size > \#(request.claudeHeadBytes)) {
                my $rest = $size - \#(request.claudeHeadBytes);
                $rest = \#(request.claudeTailBytes) if $rest > \#(request.claudeTailBytes);
                my @end = lines(part($path, $rest, 1));
                shift @end;
                pop @end;
                push @lines, @end;
            }
            my $text = base($path) . "\n";
            my ($directories, $recorded, %last) = (0);
            for (@lines) {
                if (length $_ <= \#(metadataLineBytes)) {
                    my $line = $_;
                    my ($title) = grep { $line =~ $titles{$_} } qw(customTitle aiTitle summary relocated);
                    if ($title) {
                        $last{$title} = $line if !/"$title": *""/;
                        next;
                    }
                }
                next if $recorded && $directories >= \#(claudeDirectoryLines) || !/"parentUuid": */;
                if (/"cwd": *"[^"]/ && /"type": *"(?:user|assistant)"/) {
                    next if $directories++ >= \#(claudeDirectoryLines);
                } elsif ($recorded) {
                    next;
                }
                $recorded = 1;
                $text .= "L " . shrink($_) . "\n";
            }
            return join "", $text, map { exists $last{$_} ? "L $last{$_}\n" : () } qw(summary customTitle aiTitle relocated);
        }
        sub codex {
            my ($size, $path) = @_;
            my @lines = lines(part($path, \#(request.codexHeadBytes)));
            return base($path) . "\n" . (@lines > 1 ? "L " . shrink($lines[0]) . "\n" : "");
        }
        sub agy {
            my ($root, $name) = @_;
            my $text = "$name\n";
            my $transcript = "$root/brain/$name/.system_generated/logs/transcript_full.jsonl";
            if (-s $transcript) {
                $text .= "S\n";
                for (lines(part($transcript, \#(request.agyHeadBytes)))) {
                    next if $_ eq "";
                    last if !/"type"[ \t]*:[ \t]*"SYSTEM_MESSAGE"/
                        && index($_, "The following is a <SYSTEM_MESSAGE>") < 0
                        && index($_, "The following is a \\u003cSYSTEM_MESSAGE\\u003e") < 0;
                    $text .= "L " . substr($_, 0, \#(agyLineBytes)) . "\n";
                }
            }
            my $annotation = "$root/annotations/$name.pbtxt";
            return $text if !-f $annotation;
            my $data = part($annotation, \#(request.annotationBytes + 1));
            return $text . (length $data > \#(request.annotationBytes) ? "B\n" : "A " . unpack("H*", $data) . "\n");
        }
        sub pi {
            my ($size, $path) = @_;
            my $data = part($path, \#(request.piHeadBytes));
            my @lines = lines($data);
            pop @lines if $data =~ /\n\z/;
            splice @lines, 2 if @lines > 2;
            return join "", base($path), "\n", map { "L " . shrink($_) . "\n" } @lines;
        }
        sub grok {
            my ($size, $path) = @_;
            if (base($path) eq "meta.json") {
                my $folder = substr $path, 0, -10;
                return undef if !-e "$folder/grok-last-active-at" || -e "$folder/grok-side-question";
            }
            my $data = part($path, -s $path);
            my $text = parent($path) . "\n";
            return $text if $data eq "";
            $data =~ tr/\n/ /;
            return $text . "L " . shrink(lines($data)) . "\n";
        }
        sub droid {
            my ($size, $path) = @_;
            open my $file, "<:raw", $path or return undef;
            my $line = my $first = <$file>;
            $line = <$file> while defined $line && index($line, "\"role\":\"user\",\"content\":[{") < 0;
            return undef if !defined $line;
            chomp $first;
            return base($path) . "\nD " . parent($path) . "\nL " . shrink(lines(substr $first, 0, \#(request.droidHeadBytes))) . "\n";
        }
        my %scans = (
            claude => sub {
                list(\#(request.transcriptLimit), \&session, \&claude, scan($_[0], 2, qr/^$uuid\.jsonl\z/, "filled"));
            },
            codex => sub {
                my ($root) = @_;
                my %newest;
                for (scan("$root/sessions", 4, qr/^rollout-.*\.jsonl\z/s, "")) {
                    my ($modified, $size, $path) = @$_;
                    my $key = lc base($path);
                    $key =~ s/^rollout-.{19}-//;
                    $key =~ s/\.jsonl$//;
                    $key =~ s/_.*//;
                    my $known = $newest{$key};
                    $newest{$key} = [$modified, $key, $size, $path]
                        if $key ne "" && (!$known || $modified > $known->[0] || $modified == $known->[0] && $path gt $known->[3]);
                }
                list(\#(request.headBudget), sub { $_[0] }, \&codex, values %newest);
                my $index = "$root/session_index.jsonl";
                return if !@listed || !-f $index;
                my $size = -s _;
                my @lines = lines(part($index, \#(request.codexIndexTailBytes), 1));
                shift @lines if $size > \#(request.codexIndexTailBytes);
                pop @lines;
                my $threads = join "|", map { quotemeta } @listed;
                $out .= join "", map { "N $_\n" } grep { length $_ <= \#(indexLineBytes) && /"(?:$threads)"/ } @lines;
            },
            agy => sub {
                my ($root) = @_;
                my %newest;
                for (scan("$root/conversations", 1, qr/^$uuid\.db(?:-wal)?\z/, "unlinked")) {
                    my ($modified, $size, $path) = @$_;
                    my $name = base($path);
                    $name =~ s/\..*//;
                    my $key = lc $name;
                    $newest{$key} = [$modified, $key, $name] if $key ne "" && (!$newest{$key} || $modified > $newest{$key}[0]);
                }
                list(\#(request.headBudget), sub { $_[0] }, sub { agy($root, @_) }, values %newest);
            },
            pi => sub {
                list(\#(request.transcriptLimit), sub {
                    my ($modified, $size, $path) = @{$_[0]};
                    return length base($path) > 41 ? [$modified, lc substr($path, -42, 36), $size, $path] : ();
                }, \&pi, scan($_[0], 2, qr/$uuid\.jsonl\z/, "filled"));
            },
            grok => sub {
                my ($root) = @_;
                my %newest;
                my @summaries = scan("$root/sessions", 3, qr/^summary\.json\z/, "filled");
                for (@summaries, scan("$root/agent-host/sessions", 2, qr/^meta\.json\z/, "filled")) {
                    my ($modified, $size, $path) = @$_;
                    my $key = lc parent($path);
                    next if $size > \#(request.grokSummaryBytes) || $key eq "";
                    $newest{$key} = [$modified, $key, $size, $path]
                        if !$newest{$key} || base($path) eq "meta.json" || $modified > $newest{$key}[0];
                }
                list(\#(request.headBudget), sub { $_[0] }, \&grok, values %newest);
            },
            droid => sub {
                list(\#(request.headBudget), sub { parent($_[0][2]) =~ /^-/ ? session($_[0]) : () }, \&droid, scan($_[0], 2, qr/^$uuid\.jsonl\z/, "filled"));
            },
        );
        $scans{omp} = $scans{pi};
        while (@ARGV) {
            my ($program, $index, $root);
            ($program, $index, $root, $beforeModified, $beforeKey) = splice @ARGV, 0, 5;
            $out .= "P $program $index\n";
            $scans{$program}->($root);
            $out .= "E $program $index\n";
        }
        binmode STDOUT;
        print $out;
        """#
    }

    private static let shrinkFunction = #"""
        function shrink(s,    out, n, i, j, k, b, start) {
            out = ""
            n = length(s)
            i = 1
            while (i <= n) {
                j = index(substr(s, i), "\"")
                if (j == 0) { out = out substr(s, i); break }
                out = out substr(s, i, j - 1)
                start = i + j - 1
                i = start + 1
                k = 0
                while (i <= n) {
                    j = index(substr(s, i), "\"")
                    if (j == 0) { k = 0; break }
                    k = i + j - 1
                    b = 0
                    while (k - 1 - b > start && substr(s, k - 1 - b, 1) == "\\") b++
                    i = k + 1
                    if (b % 2 == 0) break
                    k = 0
                }
                if (k == 0) { out = out substr(s, start); break }
                if (k - start - 1 > lim) out = out "\"\""
                else out = out substr(s, start, k - start + 1)
                i = k + 1
            }
            return out
        }

        """#

    private static let claudeProgram = #"""
        function h(s,    k) {
            if (length(s) <= cap) {
                k = ""
                if (s ~ /"type": *"custom-title"/) k = "customTitle"
                else if (s ~ /"type": *"ai-title"/) k = "aiTitle"
                else if (s ~ /"type": *"summary"/) k = "summary"
                else if (s ~ /"type": *"relocated"/) k = "relocated"
                if (k != "") {
                    if (s !~ ("\"" k "\": *\"\"")) t[k] = s
                    return
                }
            }
            if (s !~ /"parentUuid": */) return
            if (s ~ /"cwd": *"[^"]/ && s ~ /"type": *"(user|assistant)"/) {
                if (c >= \#(claudeDirectoryLines)) return
                c++
            } else if (r) return
            r = 1
            print "L " shrink(s)
        }
        {
            if ($0 == m) { have = 0; drop = 1; next }
            if (drop) { drop = 0; next }
            if (have) h(p)
            p = $0
            have = 1
        }
        END { for (k in t) print "L " t[k] }
        """#

    private static let codexProgram = #"""
        {
            if ($0 == m) exit
            if (NR == 1) { p = $0; next }
            print "L " shrink(p)
            exit
        }
        """#

    private static let indexProgram = #"""
        BEGIN { k = split(ids, w, " ") }
        function x(s,    i) {
            if (length(s) > cap) return
            for (i = 1; i <= k; i++) if (index(s, "\"" w[i] "\"")) { print "N " s; return }
        }
        {
            if ($0 == m) { have = 0; next }
            if (drop) { drop = 0; next }
            if (have) x(p)
            p = $0
            have = 1
        }
        """#

    private static let claudeFilterProgram = #"""
        $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ {
            m = $1 + 0
            z = $2 + 0
            if (co > 0 && m < co) next
            p = $0
            sub(/^[0-9]+ +[0-9]+ /, "", p)
            b = p
            sub(/^.*\//, "", b)
            if (length(b) < 7) next
            k = tolower(substr(b, 1, length(b) - 6))
            if (bm != "" && (m > bm + 0 || (m == bm + 0 && k >= bk))) next
            print m, k, z, p
        }
        """#

    private static let piFilterProgram = #"""
        $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ {
            m = $1 + 0
            z = $2 + 0
            if (co > 0 && m < co) next
            p = $0
            sub(/^[0-9]+ +[0-9]+ /, "", p)
            b = p
            sub(/^.*\//, "", b)
            if (length(b) < 42) next
            k = tolower(substr(b, length(b) - 41, 36))
            if (bm != "" && (m > bm + 0 || (m == bm + 0 && k >= bk))) next
            print m, k, z, p
        }
        """#

    private static let grokNewestProgram = #"""
        $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ {
            m = $1 + 0
            z = $2 + 0
            if (z > maxz) next
            p = $0
            sub(/^[0-9]+ +[0-9]+ /, "", p)
            d = p
            sub(/\/[^\/]*$/, "", d)
            sub(/^.*\//, "", d)
            if (d == "") next
            k = tolower(d)
            s = p ~ /\/meta\.json$/
            if (!(k in tm) || s > ts[k] || (s == ts[k] && m > tm[k])) {
                tm[k] = m
                ts[k] = s
                tz[k] = z
                tp[k] = p
            }
        }
        END {
            for (k in tm) {
                m = tm[k]
                if (co > 0 && m < co) continue
                if (bm != "" && (m > bm + 0 || (m == bm + 0 && k >= bk))) continue
                print m, k, tz[k], tp[k]
            }
        }
        """#

    private static let droidFilterProgram = #"""
        $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ {
            m = $1 + 0
            z = $2 + 0
            if (co > 0 && m < co) next
            p = $0
            sub(/^[0-9]+ +[0-9]+ /, "", p)
            d = p
            sub(/\/[^\/]*$/, "", d)
            sub(/^.*\//, "", d)
            if (substr(d, 1, 1) != "-") next
            b = p
            sub(/^.*\//, "", b)
            if (length(b) < 7) next
            k = tolower(substr(b, 1, length(b) - 6))
            if (bm != "" && (m > bm + 0 || (m == bm + 0 && k >= bk))) next
            print m, k, z, p
        }
        """#

    private static let codexNewestProgram = #"""
        $1 ~ /^[0-9]+$/ && $2 ~ /^[0-9]+$/ {
            m = $1 + 0
            p = $0
            sub(/^[0-9]+ +[0-9]+ /, "", p)
            f = p
            sub(/^.*\//, "", f)
            t = f
            sub(/^rollout-...................-/, "", t)
            sub(/\.jsonl$/, "", t)
            sub(/_.*$/, "", t)
            if (t == "") next
            k = tolower(t)
            if (!(k in tm) || m > tm[k] || (m == tm[k] && p > tp[k])) {
                tm[k] = m
                tp[k] = p
            }
        }
        END {
            for (k in tm) {
                m = tm[k]
                if (co > 0 && m < co) continue
                if (bm != "" && (m > bm + 0 || (m == bm + 0 && k >= bk))) continue
                print m, k, tp[k]
            }
        }
        """#

    private static let agyNewestProgram = #"""
        $1 ~ /^[0-9]+$/ {
            n = $0
            sub(/^.*\//, "", n)
            sub(/\..*$/, "", n)
            if (n == "") next
            k = tolower(n)
            v = $1 + 0
            if (!(k in t) || v > t[k]) {
                t[k] = v
                r[k] = n
            }
        }
        END {
            for (k in t) {
                m = t[k]
                if (co > 0 && m < co) continue
                if (bm != "" && (m > bm + 0 || (m == bm + 0 && k >= bk))) continue
                print m, k, r[k]
            }
        }
        """#

    private static let agyHeadProgram = #"""
        {
            if ($0 == m) exit
            if ($0 == "") next
            if ($0 !~ /"type"[ \t]*:[ \t]*"SYSTEM_MESSAGE"/ && !index($0, "The following is a <SYSTEM_MESSAGE>") && !index($0, "The following is a \\u003cSYSTEM_MESSAGE\\u003e")) exit
            print "L " substr($0, 1, cap)
        }
        """#
}

private extension HostConversationScan.Section {
    mutating func lastEntry(_ change: (inout HostConversationScan.Entry) -> Void) {
        guard !entries.isEmpty else { return }
        change(&entries[entries.count - 1])
    }
}
