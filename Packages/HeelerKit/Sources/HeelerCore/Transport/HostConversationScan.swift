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

        package init(roots: [Program: [String]], windowDays: Int, transcriptLimit: Int, headBudget: Int, claudeHeadBytes: Int, claudeTailBytes: Int, codexHeadBytes: Int, codexIndexTailBytes: Int, agyHeadBytes: Int, piHeadBytes: Int, grokSummaryBytes: Int, droidHeadBytes: Int, annotationBytes: Int, nonce: String) {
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
        let days = max(1, request.windowDays) + 2
        var calls: [String] = []
        for program in Program.allCases {
            guard let roots = request.roots[program] else { continue }
            for (index, root) in roots.enumerated() {
                let target =
                    switch program {
                    case .claude: RemoteFilePath.join(root, "projects")
                    case .codex, .agy: root
                    case .pi, .omp, .grok, .droid: RemoteFilePath.join(root, "sessions")
                    case .amp: root
                    }
                calls.append("printf 'P \(program.rawValue) \(index)\\n'")
                calls.append("scan_\(program.rawValue) \(quoted(target))")
                calls.append("printf 'E \(program.rawValue) \(index)\\n'")
            }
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
            M='\#(splitMarker(request.nonce))'
            SH='\#(shrinkFunction)'
            CA=$SH'\#(claudeProgram)'
            CO=$SH'\#(codexProgram)'
            IX='\#(indexProgram)'
            AM='\#(agyNewestProgram)'
            AG='\#(agyHeadProgram)'
            PH=$SH'{ print "L " shrink($0) }'
            XP="\#(HerdrHostPath.extraPATH)"
            u() {
                if [ -e "$1" ] && { [ ! -r "$1" ] || [ ! -x "$1" ]; }; then printf 'U\n'; fi
            }
            scan_claude() {
                u "$1"
                find -L "$1/" -mindepth 2 -maxdepth 2 -type f -name '\#(uuidGlob).jsonl' -size +0 -mtime -\#(days) -exec stat -L $SF "$FM" {} + | sort -rn | head -n \#(request.transcriptLimit) | while read -r m z p; do
                    case $m in ''|*[!0-9]*) continue ;; esac
                    case $z in ''|*[!0-9]*) continue ;; esac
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
            scan_codex() {
                u "$1/sessions"
                find -L "$1/sessions/" -mindepth 4 -maxdepth 4 -type f -name 'rollout-*.jsonl' -mtime -\#(days) -exec stat -L $SF "$FM" {} + | sort -rn | {
                    n=0
                    ids=
                    while [ "$n" -lt \#(request.headBudget) ] && read -r m z p; do
                        case $m in ''|*[!0-9]*) continue ;; esac
                        f=${p##*/}
                        t=${f#rollout-???????????????????-}
                        t=${t%.jsonl}
                        t=${t%%_*}
                        case " $ids " in *" $t "*) continue ;; esac
                        ids="$ids $t"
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
                find "$1/conversations/" -mindepth 1 -maxdepth 1 -type f \( -name '\#(uuidGlob).db' -o -name '\#(uuidGlob).db-wal' \) -mtime -\#(days) -exec stat -L $SF "$FM" {} + | awk "$AM" | sort -rn | head -n \#(request.headBudget) | while read -r m i; do
                    case $m in ''|*[!0-9]*) continue ;; esac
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
            scan_pi() {
                u "$1"
                find -L "$1/" -mindepth 2 -maxdepth 2 -type f -name '*\#(uuidGlob).jsonl' -size +0 -mtime -\#(days) -exec stat -L $SF "$FM" {} + | sort -rn | head -n \#(request.transcriptLimit) | while read -r m z p; do
                    case $m in ''|*[!0-9]*) continue ;; esac
                    printf 'F %s %s\n' "$m" "${p##*/}"
                    head -c \#(request.piHeadBytes) "$p" | head -n 2 | awk -v lim=\#(longStringBytes) "$PH"
                done
            }
            scan_omp() {
                scan_pi "$1"
            }
            scan_grok() {
                u "$1"
                find -L "$1/" -mindepth 3 -maxdepth 3 -type f -name summary.json -size +0 -mtime -\#(days) -exec stat -L $SF "$FM" {} + | sort -rn | head -n \#(request.headBudget) | while read -r m z p; do
                    case $m in ''|*[!0-9]*) continue ;; esac
                    case $z in ''|*[!0-9]*) continue ;; esac
                    [ "$z" -le \#(request.grokSummaryBytes) ] || continue
                    d=${p%/*}
                    printf 'F %s %s\n' "$m" "${d##*/}"
                    tr '\n' ' ' < "$p" | awk -v lim=\#(longStringBytes) "$PH"
                done
            }
            scan_droid() {
                u "$1"
                find -L "$1/" -mindepth 2 -maxdepth 2 -type f -name '\#(uuidGlob).jsonl' -size +0 -mtime -\#(days) -exec stat -L $SF "$FM" {} + | sort -rn | {
                    n=0
                    while [ "$n" -lt \#(request.headBudget) ] && read -r m z p; do
                        case $m in ''|*[!0-9]*) continue ;; esac
                        d=${p%/*}
                        d=${d##*/}
                        case $d in -*) ;; *) continue ;; esac
                        grep -q '"role":"user","content":\[{' "$p" || continue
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
                PATH="$XP:$PATH" "$a" threads list --json --limit \#(request.transcriptLimit) --installation-id "$i" </dev/null >"$t/o" 2>"$t/e" &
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
            \#(calls.joined(separator: "\n"))
            printf '%s\n' '\#(endMarker(request.nonce))'
            } | head -c \#(outputCap)

            """#
        return Data(body.utf8)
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

    private static let agyNewestProgram = #"""
        {
            n = $0
            sub(/^.*\//, "", n)
            sub(/\..*$/, "", n)
            v = $1 + 0
            if (!(n in t) || v > t[n]) t[n] = v
        }
        END { for (n in t) print t[n], n }
        """#

    private static let agyHeadProgram = #"""
        {
            if ($0 == m) exit
            if ($0 == "") next
            j = index($0, "\"content\":")
            d = j ? substr($0, 1, j - 1) : substr($0, 1, 256)
            if (!index(d, "\"type\":\"SYSTEM_MESSAGE\"") && !index(d, "\"type\": \"SYSTEM_MESSAGE\"")) exit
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
