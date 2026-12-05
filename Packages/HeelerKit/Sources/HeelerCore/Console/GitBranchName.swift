import Foundation

/// Client-side branch validation for the new-worktree launch (#97): the
/// `git check-ref-format --branch` rules that matter for a hand-typed branch
/// name. herdr collapses every `worktree.create` failure besides
/// `not_git_worktree` into one code carrying raw git stderr, so validating
/// here is the only way to give decent copy; server message passthrough
/// remains the fallback for anything this subset misses.
package enum GitBranchName {
    private static let generatedAdjectives = [
        "brave", "calm", "clear", "green", "lucky", "quiet", "rapid", "silver",
    ]

    private static let generatedNouns = [
        "river", "cloud", "field", "forest", "harbor", "meadow", "stone", "valley",
    ]

    /// Generates a random `<adjective>-<noun>-<4hex>` branch name,
    /// using herdr TUI's `worktree::generated_branch_slug` wordlists without
    /// the `worktree/` prefix.
    package static func generatedWorktreeBranch(seed: UInt64 = .random(in: .min ... .max)) -> String {
        let adjectiveCount = UInt64(generatedAdjectives.count)
        let nounCount = UInt64(generatedNouns.count)
        let adjective = generatedAdjectives[Int(seed % adjectiveCount)]
        let noun = generatedNouns[Int((seed / adjectiveCount) % nounCount)]
        let rawHex = String(seed & 0xffff, radix: 16)
        let suffix = String(repeating: "0", count: max(0, 4 - rawHex.count)) + rawHex
        return "\(adjective)-\(noun)-\(suffix)"
    }

    /// Nil when `name` is an acceptable branch name; otherwise a user-facing
    /// message naming the violated rule.
    package static func validationError(_ name: String) -> String? {
        if name.isEmpty || name == "@" {
            return String(localized: "Enter a branch name.")
        }
        if name.hasPrefix("-") {
            return String(localized: "Branch names cannot start with \"-\".")
        }
        if name.contains(where: isForbiddenScalar) {
            return String(localized: "Branch names cannot contain spaces, control characters, or any of ~ ^ : ? * [ \\.")
        }
        if name.contains("..") || name.contains("@{") {
            return String(localized: "Branch names cannot contain \"..\" or \"@{\".")
        }
        if name.hasPrefix("/") || name.hasSuffix("/") || name.contains("//") {
            return String(localized: "Branch names cannot start or end with \"/\" or contain \"//\".")
        }
        if name.hasSuffix(".") {
            return String(localized: "Branch names cannot end with \".\".")
        }
        let components = name.split(separator: "/", omittingEmptySubsequences: false)
        if components.contains(where: { $0.hasPrefix(".") || $0.hasSuffix(".lock") }) {
            return String(localized: "Branch name components cannot start with \".\" or end with \".lock\".")
        }
        return nil
    }

    private static func isForbiddenScalar(_ character: Character) -> Bool {
        if "~^:?*[\\ ".contains(character) { return true }
        return character.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0)
        }
    }
}
