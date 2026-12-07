import CoreGraphics
import Foundation
import Observation

/// Focused Direct Input chrome policy: software-keyboard coverage, keyboard
/// layout, and the Hide/Show accessibility copy the switcher control speaks.
/// Separates Ghostty first-responder intent from the software keyboard
/// footprint so a hardware keyboard cannot leave a stale gap.
///
/// ``layout`` is the single production seam for the Agent detail bottom inset
/// and tools dock height — `AgentTerminalView` consumes it directly.
package struct AgentDirectInputPresentation: Equatable, Sendable {
    package var keyboardPresentation: AgentComposerKeyboardPresentation
    /// Production bottom inset / tools height. Do not rebuild this beside the view.
    package var layout: AgentComposerKeyboardLayout

    /// Software keyboard coverage, with an explicit Tools→iOS pre-show hold so
    /// the 60 ms inset coalesce cannot drop the terminal through `.hidden`.
    /// `expectsSystemKeyboard` is only valid until measured height becomes
    /// positive; after that, height alone drives `.system`. First responder
    /// alone never counts — that is hardware-keyboard territory.
    package static func keyboardPresentation(
        usesToolsKeyboard: Bool,
        softwareKeyboardHeight: CGFloat,
        expectsSystemKeyboard: Bool
    ) -> AgentComposerKeyboardPresentation {
        if usesToolsKeyboard { return .tools }
        if softwareKeyboardHeight > 0 || expectsSystemKeyboard { return .system }
        return .hidden
    }

    package static func resolve(
        usesToolsKeyboard: Bool,
        expectsSystemKeyboard: Bool,
        currentHeight: CGFloat,
        lastPresentedHeight: CGFloat,
        softwareKeyboardUndocked: Bool = false
    ) -> AgentDirectInputPresentation {
        let presentation = keyboardPresentation(
            usesToolsKeyboard: usesToolsKeyboard,
            softwareKeyboardHeight: currentHeight,
            expectsSystemKeyboard: expectsSystemKeyboard)
        let layout = AgentComposerKeyboardLayout(
            currentHeight: currentHeight,
            lastPresentedHeight: lastPresentedHeight,
            presentation: presentation,
            softwareKeyboardDismissed: softwareKeyboardUndocked)
        return AgentDirectInputPresentation(
            keyboardPresentation: presentation,
            layout: layout)
    }

    package static let hideComposerAccessibilityLabel = String(localized: "Hide Composer")
    package static let hideComposerAccessibilityHint =
        String(localized: "Hides the Composer and types into the Agent with the iOS keyboard.")
    package static let showComposerAccessibilityLabel = String(localized: "Show Composer")
    package static let showComposerAccessibilityHint =
        String(localized: "Restores the Composer. The draft is unchanged.")

    /// Single production predicate for arming Direct Input keyboard handoff
    /// across terminal replacement/reactivation and Agent-switch paths. Intent,
    /// Ghostty first responder, tools keyboard, or measured software height.
    package static func shouldClaimKeyboard(
        wantsKeyboard: Bool,
        isKeyboardUp: Bool,
        usesToolsKeyboard: Bool,
        softwareKeyboardHeight: CGFloat
    ) -> Bool {
        wantsKeyboard || isKeyboardUp || usesToolsKeyboard || softwareKeyboardHeight > 0
    }

    package init(
        keyboardPresentation: AgentComposerKeyboardPresentation,
        layout: AgentComposerKeyboardLayout
    ) {
        self.keyboardPresentation = keyboardPresentation
        self.layout = layout
    }
}

/// Survives same-screen terminal pipeline replacement so Direct Input can
/// reclaim a keyboard that was up without raising one that was down. Distinct
/// from ``TerminalKeyboardHandoff``, which carries intent across Agent switches
/// that tear the whole view down.
@MainActor
@Observable
package final class DirectInputKeyboardIntent {
    package private(set) var wantsKeyboard = false

    package func setWantsKeyboard(_ wantsKeyboard: Bool) {
        self.wantsKeyboard = wantsKeyboard
    }

    package init() {}
}
