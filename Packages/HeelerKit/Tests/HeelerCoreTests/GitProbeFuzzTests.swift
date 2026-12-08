import Foundation
import Testing
import HeelerCore
import HeelerCoreTestSupport

@Suite("GitProbe fuzz and property tests")
struct GitProbeFuzzTests {
    @Test func parsePatchFilesHoldsInvariantsOnStructuredAndMutatedDiffs() throws {
        try FuzzRunner.check(
            label: "git-probe-parse-patch",
            baseSeed: 0x6170_0001,
            iterations: 250,
            generate: { rng -> (Data, Bool) in
                let raw: Data
                switch rng.nextInt(in: 0...3) {
                case 0:
                    raw = FuzzGenerators.unifiedDiff(rng: &rng, fileCountRange: 1...4)
                case 1:
                    let base = FuzzGenerators.unifiedDiff(rng: &rng, fileCountRange: 1...3)
                    raw = ByteMutator.mutate(base, steps: rng.nextInt(in: 1...4), rng: &rng)
                case 2:
                    raw = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...300)
                default:
                    let base = FuzzGenerators.unifiedDiff(rng: &rng, fileCountRange: 1...2)
                    raw = ByteMutator.truncate(base, rng: &rng)
                }
                return (raw, rng.nextBool())
            },
            describe: { pair in
                "\(FuzzRunner.preview(pair.0)) truncated=\(pair.1)"
            },
            property: { input in
                let files = GitProbe.parsePatchFiles(input.0, isTruncated: input.1)
                for (index, file) in files.enumerated() {
                    guard file.id == index else {
                        throw FuzzInvariantViolation("file id \(file.id) != \(index)")
                    }
                    for hunk in file.hunks {
                        guard hunk.oldStart >= 0, hunk.oldCount >= 0,
                              hunk.newStart >= 0, hunk.newCount >= 0
                        else {
                            throw FuzzInvariantViolation("negative hunk range")
                        }
                        var oldSeen = 0
                        var newSeen = 0
                        var lastOld: Int?
                        var lastNew: Int?
                        for line in hunk.lines {
                            switch line.kind {
                            case .added:
                                newSeen += 1
                                guard line.oldNumber == nil, let n = line.newNumber else {
                                    throw FuzzInvariantViolation("added line numbering invalid")
                                }
                                if let prev = lastNew, n <= prev {
                                    throw FuzzInvariantViolation("non-increasing new line number")
                                }
                                lastNew = n
                            case .removed:
                                oldSeen += 1
                                guard line.newNumber == nil, let o = line.oldNumber else {
                                    throw FuzzInvariantViolation("removed line numbering invalid")
                                }
                                if let prev = lastOld, o <= prev {
                                    throw FuzzInvariantViolation("non-increasing old line number")
                                }
                                lastOld = o
                            case .context:
                                oldSeen += 1
                                newSeen += 1
                                guard let o = line.oldNumber, let n = line.newNumber else {
                                    throw FuzzInvariantViolation("context line numbering invalid")
                                }
                                if let prev = lastOld, o <= prev {
                                    throw FuzzInvariantViolation("non-increasing context old number")
                                }
                                if let prev = lastNew, n <= prev {
                                    throw FuzzInvariantViolation("non-increasing context new number")
                                }
                                lastOld = o
                                lastNew = n
                            }
                        }
                        guard oldSeen <= hunk.oldCount, newSeen <= hunk.newCount else {
                            throw FuzzInvariantViolation("line counts exceed hunk bounds")
                        }
                    }
                }
            }
        )
    }

    @Test func parseStatusHoldsSortingAndPathInvariants() throws {
        try FuzzRunner.check(
            label: "git-probe-parse-status",
            baseSeed: 0x6170_0002,
            iterations: 250,
            generate: { rng -> Data in
                switch rng.nextInt(in: 0...2) {
                case 0:
                    return FuzzGenerators.gitStatusPorcelainV2Z(rng: &rng, entryCountRange: 0...20)
                case 1:
                    let valid = FuzzGenerators.gitStatusPorcelainV2Z(rng: &rng, entryCountRange: 1...12)
                    return ByteMutator.mutate(valid, steps: rng.nextInt(in: 1...4), rng: &rng)
                default:
                    return FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...256)
                }
            },
            shrink: { data, fails in
                FuzzShrinker.shrinkBytes(data, fails: fails)
            },
            describe: { FuzzRunner.preview($0) },
            property: { data in
                let report = GitProbe.parseStatus(data)
                for file in report.files {
                    guard !file.path.isEmpty else {
                        throw FuzzInvariantViolation("empty file path in status report")
                    }
                }
                if report.files.count >= 2 {
                    for index in 1..<report.files.count {
                        let prev = report.files[index - 1]
                        let curr = report.files[index]
                        let prevConflicted = prev.kind == .conflicted
                        let currConflicted = curr.kind == .conflicted
                        if !prevConflicted && currConflicted {
                            throw FuzzInvariantViolation("conflicted file sorted after non-conflicted")
                        }
                        if prevConflicted == currConflicted, curr.path.lexicographicallyPrecedes(prev.path) {
                            throw FuzzInvariantViolation("files not sorted lexicographically")
                        }
                    }
                }
            }
        )
    }

    @Test func parseNumstatAndTotalsHoldBoundedInvariants() throws {
        try FuzzRunner.check(
            label: "git-probe-numstat-totals",
            baseSeed: 0x6170_0003,
            iterations: 250,
            generate: { rng -> (Data, Data, Int32, Bool) in
                let statusData = FuzzGenerators.gitStatusPorcelainV2Z(rng: &rng, entryCountRange: 0...12)
                let numstatRaw: Data
                switch rng.nextInt(in: 0...2) {
                case 0:
                    numstatRaw = FuzzGenerators.gitNumstatZ(rng: &rng, entryCountRange: 0...12)
                case 1:
                    let valid = FuzzGenerators.gitNumstatZ(rng: &rng, entryCountRange: 1...10)
                    numstatRaw = ByteMutator.mutate(valid, steps: rng.nextInt(in: 1...3), rng: &rng)
                default:
                    numstatRaw = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...200)
                }
                let exitStatus: Int32 = rng.nextBool(numerator: 4, denominator: 5) ? 0 : Int32(rng.nextInt(in: 1...128))
                let truncated = rng.nextBool(numerator: 1, denominator: 5)
                return (statusData, numstatRaw, exitStatus, truncated)
            },
            property: { input in
                let status = GitProbe.parseStatus(input.0)
                let section = GitProbe.Section(
                    body: input.1,
                    status: input.2,
                    isTruncated: input.3,
                    messages: Data()
                )
                let numstat = GitProbe.parseNumstat(section)
                if !input.1.isEmpty && input.1.last != 0 && numstat.linesAreAvailable {
                    guard !numstat.linesAreComplete else {
                        throw FuzzInvariantViolation("unterminated numstat marked complete")
                    }
                }
                let counted = GitProbe.countedFiles(status.files, numstat: numstat)
                guard counted.count == status.files.count else {
                    throw FuzzInvariantViolation("countedFiles changed file count")
                }
                let totals = GitProbe.changesTotals(counted, numstat: numstat)
                guard totals.trackedFiles + totals.untrackedItems == counted.count else {
                    throw FuzzInvariantViolation("totals file partition mismatch")
                }
                guard totals.added >= 0 && totals.removed >= 0 else {
                    throw FuzzInvariantViolation("negative line totals")
                }
            }
        )
    }

    @Test func parseLogFramesAndQuotingResistHostileInputs() throws {
        try FuzzRunner.check(
            label: "git-probe-log-and-quoting",
            baseSeed: 0x6170_0004,
            iterations: 250,
            generate: { rng -> (Data, String) in
                let raw = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...200)
                let nonce = FuzzGenerators.safeIdentifier(rng: &rng, lengthRange: 4...16)
                return (raw, nonce)
            },
            property: { input in
                _ = GitProbe.parseLogRecord(input.0[...])
                let text = String(decoding: input.0, as: UTF8.self)
                _ = GitProbe.parseDivergence(text)
                _ = GitProbe.parseShortStat(text)
                let frames = GitProbe.Frames(stdout: input.0, stderr: input.0, nonce: input.1)
                _ = frames.reachedEnd
                _ = try? frames.section("status", cap: 128)
                let quoted = GitProbe.singleQuoted(input.0)
                guard quoted.first == 0x27 && quoted.last == 0x27 else {
                    throw FuzzInvariantViolation("singleQuoted missing outer quotes")
                }
                let rawQuotes = input.0.filter { $0 == 0x27 }.count
                let expectedLength = input.0.count + 2 + rawQuotes * 3
                guard quoted.count == expectedLength else {
                    throw FuzzInvariantViolation("singleQuoted length \(quoted.count) != \(expectedLength)")
                }
            }
        )
    }
}
