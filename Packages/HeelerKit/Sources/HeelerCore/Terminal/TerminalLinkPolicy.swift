import Foundation

package enum TerminalLinkPolicy {
    /// Remote terminal output is untrusted. Only ordinary web links cross from
    /// Ghostty into the system URL opener.
    package static func url(for link: String) -> URL? {
        guard let url = URL(string: link), let scheme = url.scheme?.lowercased() else {
            return nil
        }
        guard scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }

    package static func preservesFingerTap(
        localInputEnabled: Bool, isFirstResponder: Bool,
        isOnCursorRow: @autoclosure () -> Bool, tapAction: @autoclosure () -> TerminalTapAction
    ) -> Bool {
        guard localInputEnabled else { return false }
        return isOnCursorRow() || (!isFirstResponder && tapAction() == .report(raisesKeyboard: true))
    }
}
