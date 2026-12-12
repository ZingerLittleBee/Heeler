import Testing

@testable import Heeler

@MainActor
@Suite("Shell Terminal password prompts")
struct ShellTerminalPasswordPromptsTests {
    @Test func fillingHidesTheOfferUntilTheScreenChanges() {
        let prompts = ShellTerminalPasswordPrompts()
        prompts.viewportDidChange("Password:")
        #expect(prompts.offered != nil)
        prompts.didFill()
        #expect(prompts.offered == nil)
        prompts.viewportDidChange("Password:")
        #expect(prompts.offered == nil)
    }

    @Test func aRetryPromptIsOfferedAgainWhenItIsTheOnlyLineFilled() {
        let prompts = ShellTerminalPasswordPrompts()
        prompts.viewportDidChange("Password:")
        prompts.didFill()
        prompts.viewportDidChange("Password:\nSorry, try again.\nPassword:")
        #expect(prompts.offered?.line == "Password:")
    }

    @Test func aRetryPromptIsOfferedAgainBelowACommandLine() {
        let prompts = ShellTerminalPasswordPrompts()
        prompts.viewportDidChange("kpham@host % sudo -v\nPassword:")
        prompts.didFill()
        prompts.viewportDidChange("kpham@host % sudo -v\nPassword:\nSorry, try again.\nPassword:")
        #expect(prompts.offered?.line == "Password:")
    }

    @Test func aResizeRedrawKeepsTheOfferDown() {
        let prompts = ShellTerminalPasswordPrompts()
        prompts.viewportDidChange("kpham@host % sudo -v\nPassword:")
        prompts.didFill()
        // The keyboard resizes the pane: blank rows, or earlier rows above.
        prompts.viewportDidChange("\n\nkpham@host % sudo -v\nPassword:\n")
        #expect(prompts.offered == nil)
        prompts.viewportDidChange("ls\nfile\nkpham@host % sudo -v\nPassword:")
        #expect(prompts.offered == nil)
    }

    @Test func aSecondPromptAfterOtherOutputIsOffered() {
        let prompts = ShellTerminalPasswordPrompts()
        prompts.viewportDidChange("Apple ID Password:")
        prompts.didFill()
        prompts.viewportDidChange("Apple ID Password:\nEnter the 6 digit code:\n(6/6) Finishing installation\nmacOS User Password:")
        #expect(prompts.offered?.line == "macOS User Password:")
    }
}
