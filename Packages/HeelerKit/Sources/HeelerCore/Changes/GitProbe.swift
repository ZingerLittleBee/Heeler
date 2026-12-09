import Foundation

/// Builds the POSIX shell scripts that read a Checkout on its Host and parses
/// what they print. Pure: no I/O. The only place in the app that knows git's
/// output formats (#382). The evidence behind every flag below is in
/// `docs/research/mobile-git-changes.md`, "Git command set" and "Script shape".
///
/// A script travels on standard input to ``shellInvocation``, so no path ever
/// appears on the SSH command line, where fish and csh login shells would
/// re-parse it. Inside the script every path is single-quoted, and the whole
/// body is one brace group reading from the null device: the shell parses it
/// completely before running anything, and no child can consume the rest.
/// Each command's output sits between markers carrying a per-request nonce
/// and ends with a framed exit status; the script ends with a final marker.
package enum GitProbe {
    /// The fixed exec command. Never prepend anything to it: the login shell
    /// parses this line, and only this line.
    package static let shellInvocation = "/bin/sh -s"

    /// Host-side output caps, one byte over each so truncation is detectable.
    ///
    /// A Changes read prints its status and its counts in one exec, so their
    /// sum must cross a cellular link inside the git deadline. Over the weak
    /// network fixture's cellular-like profile (about 265 KiB/s) a 2 MiB
    /// status with 0.7 MB of counts took 10.4-10.5 s, past the 10 s deadline
    /// (#395). A 1 MiB status with 512 KiB of counts, 1.58 MB in all, read
    /// in 6.2-7.0 s on CI, which left a slower Host's own git time too little
    /// of the deadline, so the caps were halved again to 0.79 MB. A 512 KiB
    /// status still holds about 3,000 records, past the 2,000 rows the list
    /// shows, and the counts for about as many files fit in 256 KiB.
    package enum Cap {
        package static let version = 4_096
        package static let home = 4_096
        package static let discover = 65_536
        package static let status = 524_288
        package static let numstat = 262_144
        package static let head = 65_536
    }

    /// A fresh nonce per request keeps repository content and stale output
    /// from matching a marker. Hex only, so it needs no quoting.
    package static func makeNonce() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    package static func marker(nonce: String) -> String {
        "__HEELER_GIT_\(nonce)__"
    }

    // MARK: Script

    /// Repository-local variables that would pair another repository's index
    /// or configuration with this working tree (`git rev-parse
    /// --local-env-vars`), plus the ones that change output or pathspecs.
    package static let unsetEnvironment = [
        "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_COMMON_DIR", "GIT_CONFIG",
        "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT", "GIT_PREFIX",
        "GIT_IMPLICIT_WORK_TREE", "GIT_GRAFT_FILE", "GIT_NO_REPLACE_OBJECTS",
        "GIT_REPLACE_REF_BASE", "GIT_SHALLOW_FILE", "GIT_NAMESPACE",
        "GIT_EXTERNAL_DIFF", "GIT_DIFF_OPTS", "GIT_ATTR_SOURCE",
        "GIT_GLOB_PATHSPECS", "GIT_NOGLOB_PATHSPECS", "GIT_ICASE_PATHSPECS",
    ]

    /// The options every git invocation except the version probe carries.
    /// Two must never be simplified: `core.fsmonitor` is the empty value, not
    /// `false`, because git 2.35.1 and older run a program named `false` from
    /// PATH; and index auto-refresh is off, because `git diff` rewrites the
    /// index even with optional locks disabled. Clean filters (git-lfs) are
    /// deliberately left alone.
    package static let neutralizingOptions = [
        "--no-pager", "--no-optional-locks", "--literal-pathspecs",
        "-c", "core.fsmonitor=",
        "-c", "core.hooksPath=/dev/null",
        "-c", "core.quotePath=false",
        "-c", "color.ui=false",
        "-c", "diff.autoRefreshIndex=false",
        "-c", "diff.relative=false",
        // A blank context line keeps its leading space, as the parser reads it.
        "-c", "diff.suppressBlankEmpty=false",
        "-c", "log.showSignature=false",
        "-c", "status.renames=true",
    ]

    /// Assembles a complete script: the shared preamble, `body`, and the
    /// final marker, inside one brace group. `body` may carry raw path
    /// bytes, already single-quoted.
    package static func script(nonce: String, body: Data) -> Data {
        var script = Data("{\n".utf8)
        script.append(Data(preamble(nonce: nonce).utf8))
        script.append(body)
        script.append(Data("printf '\\n%s done\\n' \"$N\"\n} </dev/null 3>&1\n".utf8))
        return script
    }

    /// Everything a script runs before its own commands: a clean git
    /// environment, the C locale, the app's extra PATH entries, and the
    /// `g`, `sec`, `base` and `latest` helpers.
    package static func preamble(nonce: String) -> String {
        let git = (["git"] + neutralizingOptions.map(shellWord)).joined(separator: " ")
        return """
            N=\(singleQuoted(marker(nonce: nonce)))
            unset \(unsetEnvironment.joined(separator: " "))
            LC_ALL=C GIT_PAGER=cat PAGER=cat GIT_TERMINAL_PROMPT=0 GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1
            export LC_ALL GIT_PAGER PAGER GIT_TERMINAL_PROMPT GIT_OPTIONAL_LOCKS GIT_NO_LAZY_FETCH
            \(HerdrHostPath.pathExport)
            g() { \(git) "$@"; }
            sec() {
              cap=$1 name=$2; shift 2
              printf '\\n%s %s begin\\n' "$N" "$name"
              printf '\\n%s %s begin\\n' "$N" "$name" >&2
              rc=$( { { "$@"; echo "$?" >&4; } | head -c "$((cap + 1))" >&3; } 4>&1 )
              printf '\\n%s %s rc=%s\\n' "$N" "$name" "$rc"
              printf '\\n%s %s end\\n' "$N" "$name" >&2
            }
            base() {
              g -C "$1" rev-parse -q --verify HEAD 2>/dev/null ||
                g -C "$1" hash-object -t tree /dev/null
            }
            latest() {
              h=$(g -C "$1" rev-parse -q --verify HEAD 2>/dev/null) || return 0
              g -C "$1" -c i18n.logOutputEncoding=UTF-8 log -1 --no-color '--format=%ct %s' "$h" --
            }

            """
    }

    /// POSIX single quotes around arbitrary bytes: `'` becomes `'\''`, and
    /// every other byte, newline included, is literal.
    package static func singleQuoted(_ bytes: Data) -> Data {
        var quoted = Data([0x27])
        for byte in bytes {
            if byte == 0x27 {
                quoted.append(contentsOf: Array("'\\''".utf8))
            } else {
                quoted.append(byte)
            }
        }
        quoted.append(0x27)
        return quoted
    }

    package static func singleQuoted(_ text: String) -> String {
        String(decoding: singleQuoted(Data(text.utf8)), as: UTF8.self)
    }

    /// Leaves plain words bare so the generated script stays readable.
    private static func shellWord(_ word: String) -> String {
        let plain = word.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."),
                UInt8(ascii: "/"), UInt8(ascii: "="), UInt8(ascii: "_"):
                true
            default:
                false
            }
        }
        return plain && !word.isEmpty ? word : singleQuoted(word)
    }

    // MARK: Framing

    /// One framed command's output.
    package struct Section: Sendable, Equatable {
        /// Standard output between the markers, cut to the section's cap.
        package let body: Data
        /// The command's framed exit status.
        package let status: Int32
        /// The command printed more than its cap. Length is the only
        /// reliable signal: a small overrun can still end with status 0.
        package let isTruncated: Bool
        /// Standard error between the section's framed begin and end lines.
        package let messages: Data

        /// Git's first error line, or nil when it printed none.
        package var firstMessageLine: String? {
            String(decoding: messages, as: UTF8.self)
                .split(whereSeparator: \.isNewline)
                .lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty }
        }

        package init(body: Data, status: Int32, isTruncated: Bool, messages: Data) {
            self.body = body
            self.status = status
            self.isTruncated = isTruncated
            self.messages = messages
        }
    }

    /// A script's output as seen through one request's nonce. Anything
    /// outside that nonce's markers, such as login-shell noise or another
    /// request's output, is ignored.
    package struct Frames: Sendable {
        package let stdout: Data
        package let stderr: Data
        private let marker: String

        package init(stdout: Data, stderr: Data, nonce: String) {
            self.stdout = stdout
            self.stderr = stderr
            marker = GitProbe.marker(nonce: nonce)
        }

        /// The final marker arrived. A remote process killed by a signal
        /// reads as exit status 0 on the channel, so this, not the channel's
        /// status, says the script ran to the end.
        package var reachedEnd: Bool {
            stdout.range(of: Data("\n\(marker) done\n".utf8)) != nil
        }

        /// Nil when the section never began. Throws `.incomplete` when it
        /// began but its framed exit status is missing or unreadable.
        package func section(_ name: String, cap: Int) throws -> Section? {
            guard let begin = stdout.range(of: Data("\n\(marker) \(name) begin\n".utf8)) else {
                return nil
            }
            let statusMarker = Data("\n\(marker) \(name) rc=".utf8)
            guard
                let end = stdout.range(
                    of: statusMarker, in: begin.upperBound..<stdout.endIndex),
                let lineEnd = stdout[end.upperBound...].firstIndex(of: 0x0A),
                let status = Int32(
                    String(decoding: stdout[end.upperBound..<lineEnd], as: UTF8.self)),
                status >= 0
            else {
                throw ChangesReadError.incomplete
            }
            let output = stdout[begin.upperBound..<end.lowerBound]
            return Section(
                body: Data(output.prefix(cap)),
                status: status,
                isTruncated: output.count > cap,
                messages: messages(name))
        }

        private func messages(_ name: String) -> Data {
            guard let begin = stderr.range(of: Data("\n\(marker) \(name) begin\n".utf8))
            else { return Data() }
            let end = stderr.range(
                of: Data("\n\(marker) \(name) end\n".utf8),
                in: begin.upperBound..<stderr.endIndex)
            return Data(stderr[begin.upperBound..<(end?.lowerBound ?? stderr.endIndex)])
        }

        /// A section the script always runs at this point.
        package func requiredSection(_ name: String, cap: Int) throws -> Section {
            guard let section = try section(name, cap: cap) else {
                throw ChangesReadError.incomplete
            }
            return section
        }
    }
}
