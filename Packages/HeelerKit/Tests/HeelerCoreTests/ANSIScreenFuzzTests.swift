import Foundation
import Testing
import HeelerCore
import HeelerCoreTestSupport

@Suite("Seeded fuzzer and ANSI screen fuzz tests")
struct ANSIScreenFuzzTests {
    @Test func splitMix64IsDeterministicAndRepeatable() {
        var first = SeededPRNG(seed: 0x0123_4567_89AB_CDEF)
        var second = SeededPRNG(seed: 0x0123_4567_89AB_CDEF)
        let firstSeries = (0..<32).map { _ in first.next() }
        let secondSeries = (0..<32).map { _ in second.next() }
        #expect(firstSeries == secondSeries)
        #expect(Set(firstSeries).count == 32)
        #expect(firstSeries[0] == 0x157A_3807_A48F_AA9D)
        #expect(firstSeries[1] == 0xD573_529B_34A1_D093)
    }

    @Test func shrinkerFindsMinimalCounterexampleAndReportsSeed() {
        let shrunkBytes = FuzzShrinker.shrinkBytes(Data("xxBADyy".utf8)) { data in
            data.range(of: Data("BAD".utf8)) != nil
        }
        #expect(shrunkBytes == Data("BAD".utf8))

        let shrunkString = FuzzShrinker.shrinkString("prefix-BOOM-suffix") { text in
            text.contains("BOOM")
        }
        #expect(shrunkString == "BOOM")

        do {
            try FuzzRunner.check(
                label: "shrink-smoke",
                baseSeed: 0xDEAD_BEEF,
                iterations: 50,
                generate: { rng in
                    "a" + FuzzGenerators.safeIdentifier(rng: &rng, lengthRange: 4...12)
                },
                shrink: { value, fails in
                    FuzzShrinker.shrinkString(value, fails: fails)
                },
                describe: { FuzzRunner.preview($0) },
                property: { value in
                    if value.contains("a") {
                        throw FuzzInvariantViolation("contains forbidden marker")
                    }
                }
            )
            Issue.record("expected FuzzRunner.check to throw FuzzFailure")
        } catch let failure as FuzzFailure {
            #expect(failure.baseSeed == 0xDEAD_BEEF)
            #expect(failure.iteration == 0)
            #expect(failure.description.contains("0x00000000DEADBEEF"))
            #expect(failure.shrunkSummary?.contains("\"a\"") == true)
        } catch {
            Issue.record("unexpected error type: \(error)")
        }
    }

    @Test func ansiScreenDecoderHoldsInvariantsAcrossFuzzedInputs() throws {
        try FuzzRunner.check(
            label: "ansi-screen-decoder",
            baseSeed: 0xA115_1001,
            iterations: 300,
            generate: { rng -> String in
                if rng.nextBool(numerator: 2, denominator: 3) {
                    return FuzzGenerators.ansiScreen(rng: &rng, rowCountRange: 0...25)
                }
                let raw = FuzzGenerators.interestingBytes(rng: &rng, countRange: 0...256)
                return String(decoding: raw, as: UTF8.self)
            },
            shrink: { input, fails in
                FuzzShrinker.shrinkString(input, fails: fails)
            },
            describe: { FuzzRunner.preview($0) },
            property: { input in
                let screen = ANSIScreenDecoder.decode(input)
                let expectedColumns = screen.rows.map(\.width).max() ?? 0
                guard screen.columns == expectedColumns else {
                    throw FuzzInvariantViolation("columns \(screen.columns) != max row width \(expectedColumns)")
                }
                for (expectedIndex, row) in screen.rows.enumerated() {
                    guard row.index == expectedIndex else {
                        throw FuzzInvariantViolation("row index \(row.index) != \(expectedIndex)")
                    }
                    let joined = row.runs.map(\.text).joined()
                    guard row.text == joined else {
                        throw FuzzInvariantViolation("row.text mismatch with joined runs")
                    }
                    var cursor = 0
                    for run in row.runs {
                        guard !run.text.isEmpty else {
                            throw FuzzInvariantViolation("empty run emitted")
                        }
                        guard run.width >= 0 else {
                            throw FuzzInvariantViolation("negative run width \(run.width)")
                        }
                        guard run.column == cursor else {
                            throw FuzzInvariantViolation("run column \(run.column) != cursor \(cursor)")
                        }
                        for scalar in run.text.unicodeScalars {
                            let value = scalar.value
                            if value < 0x20 || value == 0x7F || (0x80..<0xA0).contains(value) {
                                throw FuzzInvariantViolation("control scalar \(value) leaked into run text")
                            }
                        }
                        cursor = run.endColumn
                    }
                    guard row.width == cursor else {
                        throw FuzzInvariantViolation("row.width \(row.width) != \(cursor)")
                    }
                    guard row.contentWidth >= 0 && row.contentWidth <= row.width else {
                        throw FuzzInvariantViolation("contentWidth \(row.contentWidth) out of 0...\(row.width)")
                    }
                    guard row.isBlank == (row.indent == nil) else {
                        throw FuzzInvariantViolation("isBlank disagrees with indent")
                    }
                    if row.width > 0 {
                        let sample = min(row.width - 1, max(0, row.indent ?? 0))
                        _ = row.run(at: sample)
                        _ = row.text(from: sample)
                    }
                    guard row.run(at: -1) == nil, row.run(at: row.width) == nil else {
                        throw FuzzInvariantViolation("out-of-bounds run(at:) returned non-nil")
                    }
                }
            }
        )
    }

    @Test func terminalCellWidthIsNonNegativeAndAdditive() throws {
        try FuzzRunner.check(
            label: "terminal-cell-width",
            baseSeed: 0xA115_1002,
            iterations: 300,
            generate: { rng -> String in
                FuzzGenerators.utf8String(rng: &rng, tokenCountRange: 0...48)
            },
            shrink: { input, fails in
                FuzzShrinker.shrinkString(input, fails: fails)
            },
            describe: { FuzzRunner.preview($0) },
            property: { text in
                let total = TerminalCellWidth.width(of: text)
                let summed = text.reduce(0) { $0 + TerminalCellWidth.width(of: $1) }
                guard total >= 0 && total == summed else {
                    throw FuzzInvariantViolation("width mismatch total=\(total) summed=\(summed)")
                }
                for scalar in text.unicodeScalars {
                    let w = TerminalCellWidth.width(of: scalar)
                    guard (0...2).contains(w) else {
                        throw FuzzInvariantViolation("scalar width \(w) outside 0...2")
                    }
                }
            }
        )
    }
}
