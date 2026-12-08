import Foundation
import HeelerCore
import HeelerChatCore

/// The final checks a backend makes in its input queue before paste and Enter.
package struct ComposerWriteVerification: Sendable {
    package var session: ComposerSessionCheck?
    package var droid: DroidSendVerification?

    @MainActor package func refusal(staged text: String? = nil) async -> ComposerRefusal? {
        if let refusal = await droid?.refusal(staged: text) { return refusal }
        if let session, !(await session(droid?.target)) {
            return text == nil ? .unconfirmedInputBox(AgentChatStore.rexUnconfirmedConversation)
                : .notSubmitted(AgentChatStore.rexUnconfirmedAfterPaste)
        }
        return nil
    }

    package init(
        session: ComposerSessionCheck? = nil,
        droid: DroidSendVerification? = nil
    ) {
        self.session = session
        self.droid = droid
    }
}

/// How a Composer delivers a draft. The terminal's policy is the Composer's
/// original behavior; Chat's validates the text, rewrites commands for the
/// program, checks the Agent's input box first, and never touches the PTY.
package struct ChatPreflightSnapshot: Sendable {
    package let droidTarget: DroidDialogTarget?
    package let ampTarget: AmpChatTarget?
    package let requiresSpec: Bool
    package let completedAt: ContinuousClock.Instant

    package init(
        droidTarget: DroidDialogTarget?,
        ampTarget: AmpChatTarget?,
        requiresSpec: Bool,
        completedAt: ContinuousClock.Instant
    ) {
        self.droidTarget = droidTarget
        self.ampTarget = ampTarget
        self.requiresSpec = requiresSpec
        self.completedAt = completedAt
    }

    @TaskLocal package static var current: ChatPreflightSnapshot?
}

package enum ComposerDeliveryVerificationContext {
    @TaskLocal package static var messageID: UUID?
}

package struct ComposerDeliveryPolicy: Sendable {
    package var route: ComposerRoute
    package var requiresSinglePrompt = false
    package var droidTarget: (@Sendable () async throws -> DroidDialogTarget?)?
    package var checkedProgram: ChatProgram = .droid
    package var displayedDroidTarget: (@MainActor () -> DroidDialogTarget?)?
    package var droidScreen: (@MainActor @Sendable () async throws -> ANSIScreen)?
    package var requiresSpec = false
    private var droidWrite: DroidSendVerification?
    package var sessionWrite: ComposerSessionCheck?
    package var writeVerification: ComposerWriteVerification? {
        guard sessionWrite != nil || droidWrite != nil else { return nil }
        return ComposerWriteVerification(session: sessionWrite, droid: droidWrite)
    }
    /// Terminal types a Blocked draft into the Attach PTY without Enter.
    package var insertsIntoAttachWhenBlocked: Bool
    package var typesAsKey: (@MainActor (String) async -> Bool)? = nil
    /// What `agent.prompt` sends for the typed text.
    package var outgoingText: @MainActor (String) -> String
    /// Runs before the draft is cleared; a refusal keeps it as typed.
    package var validate: @MainActor (String) -> ComposerRefusal?
    /// Runs once the echo shows and before anything is sent; a refusal
    /// returns the text to the draft.
    package var preflight: (@MainActor (String) async -> ComposerRefusal?)?
    /// Alternate preflight used when the user chooses Send Anyway after a
    /// refusal that allows it: only the checks the terminal's Send shares,
    /// such as Blocked, still run.
    package var sendAnywayPreflight: (@MainActor (String) async -> ComposerRefusal?)? = nil
    package var sendsAnyway = false
    /// Runs after `agent.prompt` succeeds with the text it sent; false means
    /// the text never left the Agent's input box. Nothing is resent.
    package var verify: (@MainActor (String) async -> Bool)?
    package var submitChat: (@MainActor (UUID, String) async -> CheckedSendOutcome)?
    /// The Attach of the window sending, which a herdr-core Send on this route
    /// types into: one Agent's Composer can be open in several windows, each with
    /// a viewer of its own. Nothing on a Herdr TUI Host.
    package var coreAttach: AgentAttachStore?
    /// Which conversation Chat follows, a number that changes whenever it
    /// follows another. A refusal about the input box notes it, and ends
    /// once Chat follows another.
    package var conversation: (@MainActor () -> Int)?
    package var shownDraftOwner: (@MainActor () -> String?)?
    package var opensPicker: (@MainActor (String) -> Bool)?

    package init(
        route: ComposerRoute,
        requiresSinglePrompt: Bool = false,
        droidTarget: (@Sendable () async throws -> DroidDialogTarget?)? = nil,
        checkedProgram: ChatProgram = .droid,
        displayedDroidTarget: (@MainActor () -> DroidDialogTarget?)? = nil,
        droidScreen: (@MainActor @Sendable () async throws -> ANSIScreen)? = nil,
        requiresSpec: Bool = false,
        sessionWrite: ComposerSessionCheck? = nil,
        insertsIntoAttachWhenBlocked: Bool,
        outgoingText: @escaping @MainActor (String) -> String,
        validate: @escaping @MainActor (String) -> ComposerRefusal?,
        preflight: (@MainActor (String) async -> ComposerRefusal?)? = nil,
        sendAnywayPreflight: (@MainActor (String) async -> ComposerRefusal?)? = nil,
        verify: (@MainActor (String) async -> Bool)? = nil,
        submitChat: (@MainActor (UUID, String) async -> CheckedSendOutcome)? = nil,
        coreAttach: AgentAttachStore? = nil,
        conversation: (@MainActor () -> Int)? = nil,
        shownDraftOwner: (@MainActor () -> String?)? = nil,
        opensPicker: (@MainActor (String) -> Bool)? = nil
    ) {
        self.route = route
        self.requiresSinglePrompt = requiresSinglePrompt
        self.droidTarget = droidTarget
        self.checkedProgram = checkedProgram
        self.displayedDroidTarget = displayedDroidTarget
        self.droidScreen = droidScreen
        self.requiresSpec = requiresSpec
        self.sessionWrite = sessionWrite
        self.insertsIntoAttachWhenBlocked = insertsIntoAttachWhenBlocked
        self.outgoingText = outgoingText
        self.validate = validate
        self.preflight = preflight
        self.sendAnywayPreflight = sendAnywayPreflight
        self.verify = verify
        self.submitChat = submitChat
        self.coreAttach = coreAttach
        self.conversation = conversation
        self.shownDraftOwner = shownDraftOwner
        self.opensPicker = opensPicker
    }

    package static let terminal = ComposerDeliveryPolicy(
        route: .terminal, insertsIntoAttachWhenBlocked: true, outgoingText: { $0 },
        validate: { _ in nil }, preflight: nil, verify: nil)

    @MainActor package mutating func prepare(_ text: String, for session: String?) async -> ComposerRefusal? {
        var fetchedTarget: DroidDialogTarget?
        if requiresSinglePrompt, !sendsAnyway {
            let shown = displayedDroidTarget?()
            guard let session, let droidTarget, let droidScreen,
                  let target = try? await droidTarget(), target.draftID(for: checkedProgram) == session,
                  displayedDroidTarget == nil || shown == target else {
                return .unconfirmedInputBox(checkedProgram.draftOwnerGuidance)
            }
            fetchedTarget = target
            droidWrite = DroidSendVerification(
                target: target, readTarget: droidTarget, readScreen: droidScreen,
                requiresSpec: requiresSpec, program: checkedProgram)
        }
        let snapshot = ChatPreflightSnapshot(
            droidTarget: fetchedTarget,
            ampTarget: nil,
            requiresSpec: requiresSpec,
            completedAt: .now)
        let runPreflight = preflight
        return await ChatPreflightSnapshot.$current.withValue(snapshot) {
            await runPreflight?(text)
        }
    }

    /// Prepends a guard that runs before both the regular preflight and the
    /// Send Anyway preflight.
    package mutating func prependingPreflight(
        _ before: @escaping @MainActor (String) async -> ComposerRefusal?
    ) {
        let regular = preflight
        preflight = { text in
            if let refusal = await before(text) { return refusal }
            return await regular?(text)
        }
        if let override = sendAnywayPreflight {
            sendAnywayPreflight = { text in
                if let refusal = await before(text) { return refusal }
                return await override(text)
            }
        }
    }

    /// This policy for a Send Anyway the user chose after a refusal that
    /// allows it: the message goes as the terminal's Send would send it.
    /// Refusals that allow Send Anyway no longer apply, nor do the checks
    /// of the draft's owner and of the session before a write; the rest
    /// still do.
    package func sendingAnyway() -> ComposerDeliveryPolicy {
        var policy = self
        let regularValidate = validate
        policy.validate = { text in
            guard let refusal = regularValidate(text), !refusal.allowsSendAnyway else { return nil }
            return refusal
        }
        if let override = sendAnywayPreflight {
            policy.preflight = override
        } else if let regular = preflight {
            policy.preflight = { text in
                guard let refusal = await regular(text), !refusal.allowsSendAnyway else { return nil }
                return refusal
            }
        }
        policy.droidWrite = nil
        policy.sessionWrite = nil
        policy.sendsAnyway = true
        return policy
    }
}

/// A refusal the Composer shows until the draft it refused changes, a later
/// Send goes, or Agent Status changes in a way that ends it.
package struct ComposerNotice: Equatable {
    package let refusal: ComposerRefusal
    /// The surface that was refused; only it shows the notice.
    package let route: ComposerRoute
    /// The conversation Chat followed when the refusal came
    /// (`ComposerDeliveryPolicy.conversation`).
    package var conversation: Int?
    /// The failed message whose Retry was refused, or nil when the draft
    /// was. Send Anyway sends what was refused.
    package var retried: UUID?

    package init(
        refusal: ComposerRefusal,
        route: ComposerRoute,
        conversation: Int? = nil,
        retried: UUID? = nil
    ) {
        self.refusal = refusal
        self.route = route
        self.conversation = conversation
        self.retried = retried
    }
}
