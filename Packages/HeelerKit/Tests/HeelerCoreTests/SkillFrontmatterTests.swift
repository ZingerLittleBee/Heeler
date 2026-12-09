import Foundation
import Testing

@testable import HeelerCore
import HeelerCoreTestSupport

@Suite("skill frontmatter parsing")
struct SkillFrontmatterTests {
    @Test func parsesPlainScalars() {
        let parsed = SkillFrontmatter.parse(
            """
            ---
            name: code-review
            description: Review the changes since a fixed point.
            ---
            # Body
            """)
        #expect(parsed.name == "code-review")
        #expect(parsed.description == "Review the changes since a fixed point.")
    }

    @Test func unquotesQuotedScalars() {
        let parsed = SkillFrontmatter.parse(
            """
            ---
            name: "tdd"
            description: 'Red, green, refactor.'
            ---
            """)
        #expect(parsed.name == "tdd")
        #expect(parsed.description == "Red, green, refactor.")
    }

    @Test func foldsBlockScalarDescriptions() {
        let parsed = SkillFrontmatter.parse(
            """
            ---
            name: research
            description: >-
              Investigate a question against primary sources
              and capture the findings.
            ---
            """)
        #expect(
            parsed.description
                == "Investigate a question against primary sources and capture the findings.")
    }

    @Test func keepsLiteralBlockNewlines() {
        let parsed = SkillFrontmatter.parse(
            """
            ---
            description: |
              First line.
              Second line.
            ---
            """)
        #expect(parsed.description == "First line.\nSecond line.")
    }

    @Test func foldsWrappedPlainScalars() {
        let parsed = SkillFrontmatter.parse(
            """
            ---
            description: A description that wraps
              onto a second line.
            ---
            """)
        #expect(parsed.description == "A description that wraps onto a second line.")
    }

    @Test func fileWithoutFrontmatterParsesEmpty() {
        let parsed = SkillFrontmatter.parse("# Just a heading\n\nSome prose.")
        #expect(parsed == SkillFrontmatter())
    }

    @Test func survivesCRLFAndBOM() {
        let parsed = SkillFrontmatter.parse(
            "\u{FEFF}---\r\nname: crlf-skill\r\ndescription: Written on Windows.\r\n---\r\n")
        #expect(parsed.name == "crlf-skill")
        #expect(parsed.description == "Written on Windows.")
    }

    @Test func skipsNestedMappingsAndUnknownKeys() {
        let parsed = SkillFrontmatter.parse(
            """
            ---
            name: complex
            metadata:
              type: project
            allowed-tools: Bash, Read
            description: Still found below the noise.
            ---
            """)
        #expect(parsed.name == "complex")
        #expect(parsed.description == "Still found below the noise.")
    }

    @Test func endsAtDotDotDotFence() {
        let parsed = SkillFrontmatter.parse(
            """
            ---
            name: fenced
            ...
            description: This is body text, not frontmatter.
            """)
        #expect(parsed.name == "fenced")
        #expect(parsed.description == nil)
    }

    @Test func readsUserInvocableFalse() {
        let hidden = SkillFrontmatter.parse(
            """
            ---
            name: e2e-hidden
            user-invocable: false
            ---
            """)
        let quoted = SkillFrontmatter.parse("---\nuser-invocable: \"False\"\n---\n")
        let shown = SkillFrontmatter.parse("---\nuser-invocable: true\n---\n")

        #expect(!hidden.isUserInvocable)
        #expect(!quoted.isUserInvocable)
        #expect(shown.isUserInvocable)
        #expect(SkillFrontmatter.parse("---\nname: plain\n---\n").isUserInvocable)
    }

    /// Antigravity CLI's key: only an explicit true hides the skill's
    /// command, whatever its case or quotes.
    @Test func readsDisableSlashCommandTrue() {
        let hidden = SkillFrontmatter.parse(
            """
            ---
            name: swarm_monitor
            description: >-
              Only for the swarm's monitor.
            disable-slash-command: true
            ---
            """)
        let quoted = SkillFrontmatter.parse("---\ndisable-slash-command: \"True\"\n---\n")
        let shown = SkillFrontmatter.parse("---\ndisable-slash-command: false\n---\n")
        let unclear = SkillFrontmatter.parse("---\ndisable-slash-command: maybe\n---\n")
        let empty = SkillFrontmatter.parse("---\ndisable-slash-command:\n---\n")

        #expect(hidden.isSlashCommandDisabled)
        #expect(hidden.description == "Only for the swarm's monitor.")
        #expect(quoted.isSlashCommandDisabled)
        #expect(!shown.isSlashCommandDisabled)
        #expect(!unclear.isSlashCommandDisabled)
        #expect(!empty.isSlashCommandDisabled)
        #expect(!SkillFrontmatter.parse("---\nname: plain\n---\n").isSlashCommandDisabled)
        #expect(!SkillFrontmatter.parse("disable-slash-command: true\n").isSlashCommandDisabled)
    }

    @Test func emptyValuesReadAsMissing() {
        let parsed = SkillFrontmatter.parse(
            """
            ---
            name:
            description:
            ---
            """)
        #expect(parsed.name == nil)
        #expect(parsed.description == nil)
    }
}
