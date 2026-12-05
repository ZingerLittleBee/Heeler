import Foundation

package extension GitProbe.Cap {
    static let log = 131_072
    static let mergeStats = 16
    static let shallow = 64
    static let remoteDefaults = 8_192
    static let commitMessage = 65_536
    static let commitNames = 262_144
}

package extension GitProbe.SectionName {
    static let log = "log"
    static let mergeStats = "mergestats"
    static let shallow = "shallow"
    static let remoteDefaults = "defaults"
    static let commit = "commit"
    static let names = "names"
}

package extension GitProbe {
    static let logFormat = "--format=%x1e%H%x1f%P%x1f%ct%x1f%an%x1f%D%x1f%s"

    static func logScript(_ request: CommitLogRequest, nonce: String) -> Data {
        var body = Data("sec \(Cap.version) \(SectionName.version) git --version\ntop=".utf8)
        body.append(singleQuoted(request.topLevel))
        body.append(Data(
            """

            h=\(singleQuoted(request.head))
            dm=
            if g -C "$top" log -n 0 --diff-merges=first-parent "$h" -- >/dev/null 2>&1; then dm=--diff-merges=first-parent; fi
            sec \(Cap.mergeStats) \(SectionName.mergeStats) printf '%s' "${dm:+1}"
            sec \(Cap.log) \(SectionName.log) g -C "$top" -c i18n.logOutputEncoding=UTF-8 -c log.showRoot=true log --no-color \(singleQuoted(logFormat)) --shortstat $dm --skip=\(max(0, request.skip)) -n \(max(1, request.count) + 1) "$h" --
            sec \(Cap.shallow) \(SectionName.shallow) g -C "$top" rev-parse --is-shallow-repository
            sec \(Cap.remoteDefaults) \(SectionName.remoteDefaults) g -C "$top" for-each-ref '--format=%(symref:short)' 'refs/remotes/*/HEAD'

            """.utf8))
        return script(nonce: nonce, body: body)
    }

    static func parseLog(
        stdout: Data, stderr: Data, nonce: String, request: CommitLogRequest
    ) throws -> CommitLogPage {
        let frames = Frames(stdout: stdout, stderr: stderr, nonce: nonce)
        guard frames.reachedEnd else { throw ChangesReadError.incomplete }
        try requireUsableGit(try frames.requiredSection(SectionName.version, cap: Cap.version))
        let log = try frames.requiredSection(SectionName.log, cap: Cap.log)
        guard log.status == 0 || log.isTruncated else { throw failure(log) }
        var records = log.body.split(separator: 0x1E, omittingEmptySubsequences: true)
            .filter { !$0.allSatisfy { $0 == 0x0A } }
        if log.isTruncated, !records.isEmpty { records.removeLast() }
        guard !(log.isTruncated && records.isEmpty) else { throw ChangesReadError.incomplete }
        let commits = records.compactMap(parseLogRecord)
        let shallow = try frames.section(SectionName.shallow, cap: Cap.shallow)
        let defaults = try frames.section(SectionName.remoteDefaults, cap: Cap.remoteDefaults)
        let count = max(1, request.count)
        return CommitLogPage(
            commits: Array(commits.prefix(count)),
            hasMore: log.isTruncated || commits.count > count,
            isShallow: shallow.map { String(decoding: $0.body, as: UTF8.self).hasPrefix("true") } ?? false,
            remoteDefaultBranches: defaults.flatMap { section in
                guard section.status == 0, !section.isTruncated else { return nil }
                return String(decoding: section.body, as: UTF8.self)
                    .split(whereSeparator: \.isNewline)
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            } ?? [])
    }

    static func parseLogRecord(_ record: Data.SubSequence) -> CommitSummary? {
        let fields = record.split(separator: 0x1F, maxSplits: 5, omittingEmptySubsequences: false)
        guard fields.count == 6 else { return nil }
        let id = String(decoding: fields[0], as: UTF8.self)
        guard CommitID.isValid(id),
            let seconds = TimeInterval(String(decoding: fields[2], as: UTF8.self))
        else { return nil }
        let parents = String(decoding: fields[1], as: UTF8.self).split(separator: " ").map(String.init)
        let decorations = String(decoding: fields[4], as: UTF8.self)
            .components(separatedBy: ", ")
            .filter { !$0.isEmpty }
        let rest = fields[5]
        let subjectEnd = rest.firstIndex(of: 0x0A) ?? rest.endIndex
        let stat = String(decoding: rest[subjectEnd...], as: UTF8.self)
        return CommitSummary(
            id: id,
            parents: parents,
            committedAt: Date(timeIntervalSince1970: seconds),
            author: ChangedFile.displayText(fields[3]),
            subject: ChangedFile.displayText(rest[rest.startIndex..<subjectEnd]),
            decorations: decorations,
            lineCounts: parseShortStat(stat))
    }

    static func parseShortStat(_ text: String) -> LineCounts? {
        guard text.contains(" changed") else { return nil }
        func count(before word: String) -> Int {
            guard let range = text.range(of: #"(\d+) "# + word, options: .regularExpression) else { return 0 }
            return Int(text[range].prefix { $0.isNumber }) ?? 0
        }
        return .lines(added: count(before: "insertion"), removed: count(before: "deletion"))
    }

    static func commitScript(_ request: CommitDetailRequest, nonce: String) -> Data {
        var body = Data("sec \(Cap.version) \(SectionName.version) git --version\ntop=".utf8)
        body.append(singleQuoted(request.topLevel))
        body.append(Data(
            """

            c=\(singleQuoted(request.commit))
            sec \(Cap.commitMessage) \(SectionName.commit) g -C "$top" -c i18n.logOutputEncoding=UTF-8 log -1 --no-color '--format=%H%x00%P%x00%an%x00%ct%x00%B' "$c" --
            b=$(g -C "$top" rev-parse -q --verify "$c^1" 2>/dev/null) || b=$(g -C "$top" hash-object -t tree /dev/null)
            sec \(Cap.commitNames) \(SectionName.names) g -C "$top" diff "$b" "$c" --name-status -z --no-ext-diff --no-textconv --find-renames --submodule=short --
            sec \(Cap.numstat) \(SectionName.numstat) g -C "$top" diff "$b" "$c" --numstat -z --no-ext-diff --no-textconv --find-renames --submodule=short --

            """.utf8))
        return script(nonce: nonce, body: body)
    }

    static func parseCommit(stdout: Data, stderr: Data, nonce: String) throws -> CommitDetail {
        let frames = Frames(stdout: stdout, stderr: stderr, nonce: nonce)
        guard frames.reachedEnd else { throw ChangesReadError.incomplete }
        try requireUsableGit(try frames.requiredSection(SectionName.version, cap: Cap.version))
        let commit = try frames.requiredSection(SectionName.commit, cap: Cap.commitMessage)
        guard commit.status == 0 || commit.isTruncated else { throw failure(commit) }
        let fields = commit.body.split(separator: 0, maxSplits: 4, omittingEmptySubsequences: false)
        guard fields.count == 5 else { throw ChangesReadError.incomplete }
        let id = String(decoding: fields[0], as: UTF8.self)
        guard CommitID.isValid(id),
            let seconds = TimeInterval(String(decoding: fields[3], as: UTF8.self))
        else { throw ChangesReadError.incomplete }
        let raw = String(decoding: fields[4], as: UTF8.self)
        let message = CommitMessage.split(raw)
        let names = try frames.requiredSection(SectionName.names, cap: Cap.commitNames)
        guard names.status == 0 || names.isTruncated else { throw failure(names) }
        let numstat = parseNumstat(try frames.requiredSection(SectionName.numstat, cap: Cap.numstat))
        let listed = parseNameStatus(names.body)
        let files = countedFiles(listed.files, numstat: numstat)
        return CommitDetail(
            id: id,
            parents: String(decoding: fields[1], as: UTF8.self).split(separator: " ").map(String.init),
            author: ChangedFile.displayText(fields[2]),
            committedAt: Date(timeIntervalSince1970: seconds),
            subject: ChangedFile.displayText(Data(message.subject.utf8)),
            body: message.body,
            message: CommitMessage.trimmed(raw),
            files: files,
            totals: changesTotals(files, numstat: numstat),
            isFileListTruncated: names.isTruncated || !listed.isComplete)
    }

    static func parseNameStatus(_ body: Data) -> (files: [ChangedFile], isComplete: Bool) {
        var fields = body.split(separator: 0, omittingEmptySubsequences: false)
        var isComplete = body.isEmpty || body.last == 0
        if !fields.isEmpty { fields.removeLast() }
        var files: [ChangedFile] = []
        var index = fields.startIndex
        while index < fields.endIndex {
            let status = String(decoding: fields[index], as: UTF8.self)
            index += 1
            guard let letter = status.first else {
                isComplete = false
                continue
            }
            let pathCount = letter == "R" || letter == "C" ? 2 : 1
            guard index + pathCount <= fields.endIndex else {
                isComplete = false
                break
            }
            let original = pathCount == 2 ? Data(fields[index]) : nil
            let path = Data(fields[index + pathCount - 1])
            index += pathCount
            let kind: ChangedFile.Kind = switch letter {
            case "A", "C": .added
            case "D": .deleted
            case "R": .renamed
            default: .modified
            }
            files.append(ChangedFile(
                path: path, originalPath: letter == "R" ? original : nil, kind: kind, staging: nil))
        }
        return (files, isComplete)
    }
}
