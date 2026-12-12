import Foundation
import Testing

@testable import HeelerCore
@testable import HeelerChatCore
import HeelerCoreTestSupport

@Suite("OMP dialog screen matrix")
struct OMPDialogScreenMatrixTests {
    private struct Manifest: Decodable, Sendable {
        let schemaVersion: Int
        let program: String
        let ompVersion: String
        let captures: [Capture]
    }

    private struct Capture: Decodable, Sendable {
        let name: String
        let file: String
        let scenario: String
        let step: String
        let cols: Int
        let rows: Int
        let fingerprintGroup: String?
        let expected: Expectation
    }

    private struct ReviewAnswerExpectation: Decodable, Sendable {
        let question: String
        let answer: String?
        let answerPrefix: String?
    }

    private struct Expectation: Decodable, Sendable {
        let kind: String
        let title: String?
        let question: String?
        let progress: String?
        let isMultiSelect: Bool?
        let options: [String]?
        let focusedOrdinal: Int?
        let hasFocusedOrdinal: Bool
        let checked: [Int]?
        let inputText: String?
        let hasInputText: Bool
        let notesText: String?
        let hasNotesText: Bool
        let noteTarget: String?
        let notedOrdinals: [Int]?
        let selectCurrentLabel: String?
        let selectTotal: Int?
        let reviewAnswers: [ReviewAnswerExpectation]?

        private enum CodingKeys: String, CodingKey {
            case kind
            case title
            case question
            case progress
            case isMultiSelect
            case options
            case focusedOrdinal
            case checked
            case inputText
            case notesText
            case noteTarget
            case notedOrdinals
            case selectCurrentLabel
            case selectTotal
            case reviewAnswers
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            kind = try container.decode(String.self, forKey: .kind)
            title = try container.decodeIfPresent(String.self, forKey: .title)
            question = try container.decodeIfPresent(String.self, forKey: .question)
            progress = try container.decodeIfPresent(String.self, forKey: .progress)
            isMultiSelect = try container.decodeIfPresent(Bool.self, forKey: .isMultiSelect)
            options = try container.decodeIfPresent([String].self, forKey: .options)
            hasFocusedOrdinal = container.contains(.focusedOrdinal)
            focusedOrdinal = try container.decodeIfPresent(Int.self, forKey: .focusedOrdinal)
            checked = try container.decodeIfPresent([Int].self, forKey: .checked)
            hasInputText = container.contains(.inputText)
            inputText = try container.decodeIfPresent(String.self, forKey: .inputText)
            hasNotesText = container.contains(.notesText)
            notesText = try container.decodeIfPresent(String.self, forKey: .notesText)
            noteTarget = try container.decodeIfPresent(String.self, forKey: .noteTarget)
            notedOrdinals = try container.decodeIfPresent([Int].self, forKey: .notedOrdinals)
            selectCurrentLabel = try container.decodeIfPresent(String.self, forKey: .selectCurrentLabel)
            selectTotal = try container.decodeIfPresent(Int.self, forKey: .selectTotal)
            reviewAnswers = try container.decodeIfPresent([ReviewAnswerExpectation].self, forKey: .reviewAnswers)
        }
    }

    @Test func capturedOMPScreenMatrixParsesEveryScreen() throws {
        if let captureDir = ProcessInfo.processInfo.environment["HEELER_OMP_CAPTURE_DIR"], !captureDir.isEmpty {
            try verifyCaptureDirectory(URL(fileURLWithPath: captureDir, isDirectory: true))
            return
        }

        let selfCheckManifest = """
        {
          "schemaVersion": 1,
          "program": "omp",
          "ompVersion": "committed-fixtures",
          "captures": [
            {
              "name": "omp-47-html-form-other-a-focused",
              "file": "omp-47-html-form-other-a-focused.ansi",
              "scenario": "radio-other",
              "step": "focused",
              "cols": 90,
              "rows": 32,
              "fingerprintGroup": "self-check-other",
              "expected": {
                "kind": "ompQuestion",
                "question": "Which package should we refactor first?",
                "focusedOrdinal": 3,
                "inputText": null
              }
            },
            {
              "name": "omp-47-html-form-other-b-typed",
              "file": "omp-47-html-form-other-b-typed.ansi",
              "scenario": "radio-other",
              "step": "typed",
              "cols": 90,
              "rows": 32,
              "fingerprintGroup": "self-check-other",
              "expected": {
                "kind": "ompQuestion",
                "question": "Which package should we refactor first?",
                "focusedOrdinal": 3,
                "inputText": "networking"
              }
            }
          ]
        }
        """
        let manifest = try JSONDecoder().decode(Manifest.self, from: Data(selfCheckManifest.utf8))
        try verifyManifest(manifest) { capture in
            try ScreenFixture.text(capture.name)
        }
    }

    private func verifyCaptureDirectory(_ directory: URL) throws {
        let manifestURL = directory.appendingPathComponent("manifest.json")
        let manifestData = try Data(contentsOf: manifestURL)
        let manifest = try JSONDecoder().decode(Manifest.self, from: manifestData)
        #expect(manifest.schemaVersion == 1)
        #expect(manifest.program == "omp")
        #expect(!manifest.captures.isEmpty)
        try verifyManifest(manifest) { capture in
            let fileURL = directory.appendingPathComponent(capture.file)
            return try String(contentsOf: fileURL, encoding: .utf8)
        }
    }

    private func verifyManifest(_ manifest: Manifest, loadANSI: (Capture) throws -> String) throws {
        var fingerprintsByGroup: [String: (name: String, fingerprint: DialogFingerprint)] = [:]

        for capture in manifest.captures {
            let text = try loadANSI(capture)
            let screen = ANSIScreenDecoder.decode(text)
            let context = "\(capture.name) (\(capture.cols)x\(capture.rows), \(manifest.ompVersion))"

            #expect(screen.rows.count == text.components(separatedBy: "\r\n").count, "\(context) row count")
            #expect(screen.columns >= 40, "\(context) columns")
            for row in screen.rows {
                #expect(!row.text.contains("\u{1B}"), "\(context) raw escape remained in row \(row.index)")
                #expect(row.width <= screen.columns, "\(context) row \(row.index) width overflow")
                var column = 0
                for run in row.runs {
                    #expect(run.column == column, "\(context) row \(row.index) non-contiguous run")
                    #expect(!run.text.isEmpty, "\(context) row \(row.index) empty run")
                    column = run.endColumn
                }
            }

            let parsed = BlockedDialogParser.parse(screen, program: .omp)
            let dialog = try #require(parsed.dialog, "\(context) parsed as \(parsed)")
            verify(dialog: dialog, against: capture.expected, context: context)

            if let group = capture.fingerprintGroup {
                if let baseline = fingerprintsByGroup[group] {
                    #expect(
                        dialog.fingerprint == baseline.fingerprint,
                        "\(context) fingerprint diverged from \(baseline.name) in group \(group)")
                } else {
                    fingerprintsByGroup[group] = (capture.name, dialog.fingerprint)
                }
            }
        }
    }

    private func verify(dialog: BlockedDialog, against expected: Expectation, context: String) {
        let expectedKind = BlockedDialogKind(rawValue: expected.kind)
        #expect(dialog.kind == expectedKind, "\(context) kind")
        #expect(dialog.program == .omp, "\(context) program")

        if let title = expected.title {
            #expect(dialog.title == title, "\(context) title")
        }
        if let question = expected.question {
            #expect(dialog.subject.question == question, "\(context) question")
        }
        if let progress = expected.progress {
            #expect(dialog.progress == progress, "\(context) progress")
        }
        if let isMultiSelect = expected.isMultiSelect {
            #expect(dialog.isMultiSelect == isMultiSelect, "\(context) isMultiSelect")
        }
        if let options = expected.options {
            #expect(dialog.options.map(\.label) == options, "\(context) options")
        }
        if expected.hasFocusedOrdinal {
            #expect(dialog.focus.focusedOrdinal == expected.focusedOrdinal, "\(context) focusedOrdinal")
        }
        if let checked = expected.checked {
            #expect(dialog.focus.checked == Set(checked), "\(context) checked")
        }
        if expected.hasInputText {
            #expect(dialog.focus.inputText == expected.inputText, "\(context) inputText")
        }
        if expected.hasNotesText {
            #expect(dialog.focus.notesText == expected.notesText, "\(context) notesText")
        }
        if let noteTarget = expected.noteTarget {
            #expect(dialog.subject.ompNoteTarget == noteTarget, "\(context) noteTarget")
        }
        if let notedOrdinals = expected.notedOrdinals {
            #expect(dialog.focus.notedOrdinals == Set(notedOrdinals), "\(context) notedOrdinals")
        }
        if let selectCurrentLabel = expected.selectCurrentLabel, let selectTotal = expected.selectTotal {
            if case .select(let currentLabel, let total, _, _) = dialog.subject.ompFieldKind {
                #expect(currentLabel == selectCurrentLabel, "\(context) select currentLabel")
                #expect(total == selectTotal, "\(context) select total")
            } else {
                Issue.record("\(context) expected .select field kind, got \(String(describing: dialog.subject.ompFieldKind))")
            }
        }
        if let reviewAnswers = expected.reviewAnswers {
            #expect(dialog.subject.reviewAnswers.count == reviewAnswers.count, "\(context) reviewAnswers count")
            for (actual, want) in zip(dialog.subject.reviewAnswers, reviewAnswers) {
                #expect(actual.question == want.question, "\(context) review question")
                if let exactAnswer = want.answer {
                    #expect(actual.answer == exactAnswer, "\(context) review answer")
                }
                if let answerPrefix = want.answerPrefix {
                    #expect(actual.answer.hasPrefix(answerPrefix), "\(context) review answer '\(actual.answer)' missing prefix '\(answerPrefix)'")
                }
            }
        }
    }
}
