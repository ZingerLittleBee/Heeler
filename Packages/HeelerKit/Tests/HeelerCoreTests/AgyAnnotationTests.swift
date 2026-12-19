import Foundation
import Testing

@testable import HeelerCore

@Suite("Agy annotation prototext parser")
struct AgyAnnotationTests {
    private static let firstID = "5f0d2b6c-1234-4abc-9def-0123456789ab"
    private static let secondID = "7a1e3c8d-5678-4def-8abc-fedcba987654"
    private static let thirdID = "9b2f4d0e-9999-4111-8222-111122223333"

    @Test func parsesTitleAndSideQuestionFieldsAcrossSyntaxVariants() {
        let singleLineAndRepeated = """
            title: "Parent Chat"
            side_question_cascade_ids: "\(Self.firstID.uppercased())"
            side_question_cascade_ids: "\(Self.secondID)"
            side_question_cascade_ids: "\(Self.firstID)"
            side_question_titles: { key: "\(Self.firstID.uppercased())" value: "Check  auth\tflow" }
            side_question_titles < key: "\(Self.secondID)" value: "Verify SQL" >
            """
        let parsed = AgyAnnotation.parse(Data(singleLineAndRepeated.utf8))
        #expect(
            parsed == AgyAnnotation(
                title: "Parent Chat",
                sideQuestionCascadeIDs: [Self.firstID, Self.secondID],
                sideQuestionTitles: [
                    Self.firstID: "Check  auth flow",
                    Self.secondID: "Verify SQL",
                ]))

        let listsAndColonLess = #"""
            # side_question_cascade_ids: "00000000-0000-4000-8000-000000000000"
            nested: {
              side_question_cascade_ids: ["\#(Self.thirdID)"]
              side_question_titles: { key: "\#(Self.thirdID)" value: "Wrong" }
            }
            side_question_cascade_ids: [
              "\#(Self.secondID)",
              '\#(Self.firstID)',
              "\#(Self.secondID)"
            ]
            side_question_titles {
              key: "\#(Self.firstID)"
              value: 'One ' "Two\nThree"
            }
            side_question_titles: [
              { key: "\#(Self.secondID)" value: "Escaped \"Q\" \uD83D\uDC1D" },
              < key: "\#(Self.thirdID)" value: "   \t\n  " >
            ]
            """#
        let parsedList = AgyAnnotation.parse(Data(listsAndColonLess.utf8))
        #expect(
            parsedList == AgyAnnotation(
                title: nil,
                sideQuestionCascadeIDs: [Self.secondID, Self.firstID],
                sideQuestionTitles: [
                    Self.firstID: "One Two Three",
                    Self.secondID: #"Escaped "Q" 🐝"#,
                ]))

        let empty = """
            side_question_cascade_ids: []
            side_question_titles: [{ key: "\(Self.firstID)" }]
            """
        #expect(
            AgyAnnotation.parse(Data(empty.utf8)) == AgyAnnotation(
                title: nil, sideQuestionCascadeIDs: [], sideQuestionTitles: [:]))
        #expect(AgyAnnotation.parse(Data()) == AgyAnnotation())
    }

    @Test func failsClosedOnMalformedFieldsAndOversizedFiles() {
        let invalidCases: [String] = [
            #"side_question_cascade_ids: "not-a-uuid""#,
            #"side_question_cascade_ids: """#,
            #"side_question_cascade_ids: 123"#,
            #"side_question_cascade_ids: {}"#,
            #"side_question_cascade_ids {}"#,
            #"side_question_cascade_ids: ["\#(Self.firstID)", 42]"#,
            #"side_question_cascade_ids: ["\#(Self.firstID)",]"#,
            #"side_question_cascade_ids: ["\#(Self.firstID)" "\#(Self.secondID)"]"#,
            #"side_question_titles: "bad""#,
            #"side_question_titles: 123"#,
            #"side_question_titles: { value: "Missing key" }"#,
            #"side_question_titles: { key: "bad-uuid" value: "Hi" }"#,
            #"side_question_titles: { key: "\#(Self.firstID)" value: 123 }"#,
            #"side_question_titles: { key: "\#(Self.firstID)" value: {} }"#,
            #"side_question_titles: { key: {} value: "Hi" }"#,
            #"side_question_titles: { key: "\#(Self.firstID)" value: "Hi" >"#,
            #"side_question_titles: [{ key: "\#(Self.firstID)" value: "Hi" },]"#,
            #"side_question_titles: [{ key: "\#(Self.firstID)" value: "Hi" } { key: "\#(Self.secondID)" value: "Two" }]"#,
            #"side_question_titles: { key "\#(Self.firstID)" value: "Hi" }"#,
            #"title: "unterminated"#,
        ]
        for input in invalidCases {
            #expect(AgyAnnotation.parse(Data(input.utf8)) == nil, "Expected nil for: \(input)")
        }

        #expect(AgyAnnotation.parse(Data([0xFF, 0xFE, 0x0A])) == nil)

        let huge = Data(("title: \"" + String(repeating: "a", count: AgyAnnotation.maximumAnnotationBytes + 32) + "\"\n").utf8)
        #expect(AgyAnnotation.parse(huge) == nil)
        #expect(AgyAnnotation.parseTitle(huge) == nil)

        let titleWithInvalidSideQuestion = """
            title: "Parent Chat"
            side_question_cascade_ids: "not-a-uuid"
            side_question_titles: { value: "Missing key" }
            """
        #expect(AgyAnnotation.parse(Data(titleWithInvalidSideQuestion.utf8)) == nil)
        #expect(AgyAnnotation.parseTitle(Data(titleWithInvalidSideQuestion.utf8)) == "Parent Chat")
    }

    @Test func lastEntryWinsForDuplicateTitleAndSideQuestionTitleKeys() {
        let content = """
            title: "First"
            title: "Second"
            side_question_cascade_ids: "\(Self.firstID)"
            side_question_titles: { key: "\(Self.firstID)" value: "Old" }
            side_question_titles: { key: "\(Self.firstID.uppercased())" value: "New" }
            """
        #expect(
            AgyAnnotation.parse(Data(content.utf8)) == AgyAnnotation(
                title: "Second",
                sideQuestionCascadeIDs: [Self.firstID],
                sideQuestionTitles: [Self.firstID: "New"]))
    }
}
