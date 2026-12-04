import Foundation

/// The final checks a backend makes in its input queue before paste and Enter.
struct ComposerWriteVerification: Sendable {
    var session: ComposerSessionCheck?
    var droid: DroidSendVerification?

    @MainActor func refusal(staged text: String? = nil) async -> ComposerRefusal? {
        if let refusal = await droid?.refusal(staged: text) { return refusal }
        if let session, !(await session(droid?.target)) {
            return text == nil ? .inputNotReady(AgentChatStore.rexUnconfirmedConversation)
                : .notSubmitted(AgentChatStore.rexUnconfirmedAfterPaste)
        }
        return nil
    }
}

/// How a Composer delivers a draft. The terminal's policy is the Composer's
/// original behavior; Chat's validates the text, rewrites commands for the
/// program, checks the Agent's input box first, and never touches the PTY.
struct ComposerDeliveryPolicy: Sendable {
    var route: ComposerRoute
    var requiresSinglePrompt = false
    var droidTarget: (@Sendable () async throws -> DroidDialogTarget?)?
    var checkedProgram: ChatProgram = .droid
    var displayedDroidTarget: (@MainActor () -> DroidDialogTarget?)?
    var droidScreen: (@MainActor @Sendable () async throws -> ANSIScreen)?
    var requiresSpec = false
    private var droidWrite: DroidSendVerification?
    var sessionWrite: ComposerSessionCheck?
    var writeVerification: ComposerWriteVerification? {
        guard sessionWrite != nil || droidWrite != nil else { return nil }
        return ComposerWriteVerification(session: sessionWrite, droid: droidWrite)
    }
    /// Terminal types a Blocked draft into the Attach PTY without Enter.
    var insertsIntoAttachWhenBlocked: Bool
    /// What `agent.prompt` sends for the typed text.
    var outgoingText: @MainActor (String) -> String
    /// Runs before the draft is cleared; a refusal keeps it as typed.
    var validate: @MainActor (String) -> ComposerRefusal?
    /// Runs once the echo shows and before anything is sent; a refusal
    /// returns the text to the draft.
    var preflight: (@MainActor (String) async -> ComposerRefusal?)?
    /// Alternate preflight used when the user chooses Send Anyway after an
    /// `.unconfirmedInputBox` refusal: still runs Blocked, session, dialog,
    /// shell-mode, draft, and send-concern checks, bypassing only overlay /
    /// unrecognized-box screen holds.
    var unconfirmedInputBoxPreflight: (@MainActor (String) async -> ComposerRefusal?)? = nil
    /// Runs after `agent.prompt` succeeds with the text it sent; false means
    /// the text never left the Agent's input box. Nothing is resent.
    var verify: (@MainActor (String) async -> Bool)?
    var submitChat: (@MainActor (UUID, String) async -> CheckedSendOutcome)?
    /// The Attach of the window sending, which a herdr-core Send on this route
    /// types into: one Agent's Composer can be open in several windows, each with
    /// a viewer of its own. Nothing on a Herdr TUI Host.
    var coreAttach: AgentAttachStore?
    /// Which conversation Chat follows, a number that changes whenever it
    /// follows another. A refusal about the input box notes it, and ends
    /// once Chat follows another.
    var conversation: (@MainActor () -> Int)?
    var shownDraftOwner: (@MainActor () -> String?)?
    var opensPicker: (@MainActor (String) -> Bool)?

    static let terminal = ComposerDeliveryPolicy(
        route: .terminal, insertsIntoAttachWhenBlocked: true, outgoingText: { $0 },
        validate: { _ in nil }, preflight: nil, verify: nil)

    @MainActor mutating func prepare(_ text: String, for session: String?) async -> ComposerRefusal? {
        if requiresSinglePrompt {
            let shown = displayedDroidTarget?()
            guard let session, let droidTarget, let droidScreen,
                  let target = try? await droidTarget(), target.draftID(for: checkedProgram) == session,
                  displayedDroidTarget == nil || shown == target else {
                return .inputNotReady(checkedProgram.draftOwnerGuidance)
            }
            droidWrite = DroidSendVerification(target: target, readTarget: droidTarget, readScreen: droidScreen, requiresSpec: requiresSpec, program: checkedProgram)
        }
        return await preflight?(text)
    }

    /// Prepends a guard that runs before both the regular preflight and the
    /// Send Anyway unconfirmed-input-box preflight.
    mutating func prependingPreflight(
        _ before: @escaping @MainActor (String) async -> ComposerRefusal?
    ) {
        let regular = preflight
        preflight = { text in
            if let refusal = await before(text) { return refusal }
            return await regular?(text)
        }
        if let override = unconfirmedInputBoxPreflight {
            unconfirmedInputBoxPreflight = { text in
                if let refusal = await before(text) { return refusal }
                return await override(text)
            }
        }
    }

    /// This policy with an `.unconfirmedInputBox` screen-recognition hold
    /// overridden, for a Send Anyway the user chose after that refusal.
    /// Validation, Blocked, session, dialog, shell-mode, draft, and
    /// send-concern checks still apply.
    func admittingUnconfirmedInputBox() -> ComposerDeliveryPolicy {
        var policy = self
        if let override = unconfirmedInputBoxPreflight {
            policy.preflight = override
        } else if let regular = preflight {
            policy.preflight = { text in
                let refusal = await regular(text)
                if case .unconfirmedInputBox = refusal { return nil }
                return refusal
            }
        }
        return policy
    }
}

/// A refusal the Composer shows until the draft it refused changes, a later
/// Send goes, or Agent Status changes in a way that ends it.
struct ComposerNotice: Equatable {
    let refusal: ComposerRefusal
    /// The surface that was refused; only it shows the notice.
    let route: ComposerRoute
    /// The conversation Chat followed when the refusal came
    /// (`ComposerDeliveryPolicy.conversation`).
    var conversation: Int?
    /// The failed message whose Retry was refused, or nil when the draft
    /// was. Send Anyway sends what was refused.
    var retried: UUID?
}
