import Foundation

/// The one-round-trip skills probe: builds the exec command that walks a
/// kind's source directories and parses its marker-framed output back into
/// `AgentSkill`s. Markers keep login-shell noise harmless, exactly like the
/// home-directory and agent-availability probes.
package enum SkillProbe {
    /// File markers carry the source's index so the parser can map each file
    /// back to its scope and command prefix: `__HEELER_SKILL_3__=path`.
    package static let fileMarkerPrefix = "__HEELER_SKILL_"
    package static let endMarker = "__HEELER_SKILL_END__"
    /// Frontmatter lives at the top of the file; capping the read keeps a
    /// directory full of large skills from flooding the channel.
    package static let maximumBytesPerFile = 4096

    package static func fileMarker(sourceIndex: Int) -> String {
        "\(fileMarkerPrefix)\(sourceIndex)__="
    }

    /// A source resolved against this Host: scope and prefix plus the
    /// already-quoted absolute directory (`RemoteShellPath.quotedAbsolute`
    /// output).
    package struct ResolvedSource: Sendable, Equatable {
        package let scope: AgentSkill.Scope
        package let quotedDirectory: String
        package let layout: SkillSource.Layout
        package let commandPrefix: String

        package init(
            scope: AgentSkill.Scope, quotedDirectory: String,
            layout: SkillSource.Layout, commandPrefix: String = "/"
        ) {
            self.scope = scope
            self.quotedDirectory = quotedDirectory
            self.layout = layout
            self.commandPrefix = commandPrefix
        }
    }

    /// One `/bin/sh` command covering every source. Directories are passed as
    /// positional arguments so no path is interpolated into the script body;
    /// the glob patterns are compile-time constants from the layout. Always
    /// exits 0 — a missing directory is an empty pane, not an error.
    package static func command(for sources: [ResolvedSource]) -> String {
        let loops = sources.enumerated().map { index, source in
            "for f in \"$\(index + 1)\"\(glob(for: source.layout)); do "
                + "[ -f \"$f\" ] && show \(fileMarker(sourceIndex: index)) \"$f\"; done"
        }
        let throughFrontmatter =
            "perl -C0 -0ne \"chomp; print qq(\\$_\\n); s/.*?=//s; \\$b = q(); "
            + "read \\$h, \\$b, \(maximumBytesPerFile) if open \\$h, q(<), \\$_; "
            + "\\$b =~ s/\\A(?:.*?^[ \\t\\r]*(?:---|\\.\\.\\.)[ \\t\\r]*\\n){2}\\K.*//ms; "
            + "print qq(\\$b\\n\(endMarker)\\n)\""
        let script =
            "files() { \(loops.joined(separator: "; ")); }; "
            + "show() { printf \"%s%s\\0\" \"$1\" \"$2\"; }; "
            + "files \"$@\" | \(throughFrontmatter) 2>/dev/null || { "
            + "show() { printf \"%s%s\\n\" \"$1\" \"$2\"; "
            + "head -c \(maximumBytesPerFile) \"$2\"; "
            + "printf \"\\n\(endMarker)\\n\"; }; files \"$@\"; }; exit 0"
        let arguments = sources.map(\.quotedDirectory).joined(separator: " ")
        return "/bin/sh -c '\(script)' herdr-skills-probe \(arguments)"
    }

    private static func glob(for layout: SkillSource.Layout) -> String {
        switch layout {
        case .skillDirectories: "/*/SKILL.md"
        case .markdownFiles: "/*.md"
        }
    }

    /// A single skill document read in full, for the on-demand "view
    /// content" path. Same marker framing as the probe, so login-shell noise
    /// cannot leak into the document; a missing file prints no marker at
    /// all, which parses as nil rather than as an empty document.
    package static let maximumBytesPerDocument = 65_536

    package static func readFileCommand(quotedPath: String) -> String {
        "/bin/sh -c '[ -f \"$1\" ] || exit 0; "
            + "printf \"\(fileMarker(sourceIndex: 0))%s\\n\" \"$1\"; "
            + "head -c \(maximumBytesPerDocument) \"$1\"; "
            + "printf \"\\n\(endMarker)\\n\"' herdr-skill-read \(quotedPath)"
    }

    package static func documentContent(in output: Data) -> String? {
        probedFiles(in: output).first?.content
    }

    /// One file the probe printed: which source found it, where it was, and
    /// what its head contained.
    package struct ProbedFile: Equatable, Sendable {
        package let sourceIndex: Int
        package let path: String
        package let content: String

        package init(sourceIndex: Int, path: String, content: String) {
            self.sourceIndex = sourceIndex
            self.path = path
            self.content = content
        }
    }

    /// Splits marker-framed probe output back into files. Lines outside a
    /// begin/end pair are login-shell noise and are dropped; a begin marker
    /// inside a file's own content starts a fresh entry rather than
    /// corrupting the current one.
    package static func probedFiles(in output: Data) -> [ProbedFile] {
        var files: [ProbedFile] = []
        var current: (sourceIndex: Int, path: String, lines: [Substring])?

        // CRLF first: "\r\n" is a single grapheme cluster in Swift, so a
        // split on "\n" would leave a CRLF-authored file's lines glued to
        // the markers around them.
        for line in TerminalTextSafety.normalizingNewlines(
            String(decoding: output, as: UTF8.self))
            .split(separator: "\n", omittingEmptySubsequences: false)
        {
            if let entry = beginEntry(line) {
                current = (entry.sourceIndex, entry.path, [])
            } else if line == endMarker {
                if let current {
                    files.append(
                        ProbedFile(
                            sourceIndex: current.sourceIndex,
                            path: current.path,
                            content: current.lines.joined(separator: "\n")))
                }
                current = nil
            } else {
                current?.lines.append(line)
            }
        }
        return files
    }

    private static func beginEntry(
        _ line: Substring
    ) -> (sourceIndex: Int, path: String)? {
        guard line.hasPrefix(fileMarkerPrefix) else { return nil }
        let rest = line.dropFirst(fileMarkerPrefix.count)
        guard let separator = rest.range(of: "__=") else { return nil }
        guard let index = Int(rest[..<separator.lowerBound]), index >= 0 else {
            return nil
        }
        return (index, String(rest[separator.upperBound...]))
    }

    /// The full pipeline: parse the output, name each file by its layout,
    /// drop unusable names, shadow duplicate commands in probe order
    /// (project sources run first, so a project skill wins over a
    /// same-commanded global one), and sort each scope alphabetically.
    package static func skills(
        fromProbeOutput output: Data, sources: [ResolvedSource]
    ) -> [AgentSkill] {
        var seenCommands: Set<String> = []
        var skills: [AgentSkill] = []
        for file in probedFiles(in: output) {
            guard sources.indices.contains(file.sourceIndex) else { continue }
            let source = sources[file.sourceIndex]
            let frontmatter = SkillFrontmatter.parse(file.content)
            guard let name = skillName(for: file, frontmatter: frontmatter) else {
                continue
            }
            let skill = AgentSkill(
                scope: source.scope,
                name: name,
                description: safeDescription(frontmatter.description),
                commandPrefix: source.commandPrefix,
                path: file.path,
                isUserInvocable: frontmatter.isUserInvocable,
                isSlashCommandDisabled: frontmatter.isSlashCommandDisabled)
            guard seenCommands.insert(skill.command).inserted else { continue }
            skills.append(skill)
        }
        return skills.sorted {
            ($0.scope == .global ? 1 : 0, $0.name.lowercased())
                < ($1.scope == .global ? 1 : 0, $1.name.lowercased())
        }
    }

    /// Frontmatter name first, then the layout-derived fallback: the parent
    /// directory for `SKILL.md` files, the filename stem otherwise.
    private static func skillName(
        for file: ProbedFile, frontmatter: SkillFrontmatter
    ) -> String? {
        if let name = frontmatter.name, isUsableName(name) { return name }
        let components = file.path.split(separator: "/")
        let fallback: Substring?
        if components.last == "SKILL.md" {
            fallback = components.dropLast().last
        } else {
            fallback = components.last.map { $0.hasSuffix(".md") ? $0.dropLast(3) : $0 }
        }
        guard let fallback, isUsableName(String(fallback)) else { return nil }
        return String(fallback)
    }

    /// A name becomes terminal input, so it must survive as one word:
    /// non-empty, reasonably short, no whitespace, no control characters.
    private static func isUsableName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 100
            && !name.contains(where: \.isWhitespace)
            && TerminalTextSafety.containsOnlySafeScalars(name)
    }

    /// Descriptions are display-only; control characters are dropped rather
    /// than trusted, and an empty result reads as "no description".
    private static func safeDescription(_ description: String?) -> String? {
        guard let description else { return nil }
        var scalars = String.UnicodeScalarView()
        scalars.append(
            contentsOf: description.unicodeScalars.filter {
                $0 == " " || $0 == "\t" || $0 == "\n"
                    || $0.properties.generalCategory != .control
            })
        let cleaned = String(scalars)
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
