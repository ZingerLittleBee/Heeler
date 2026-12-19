import SwiftUI
import UIKit

/// Copy Pane ID, as an Agent's detail and the rows of both lists offer it: the
/// id the server's own command line takes for the Pane, so another Agent can
/// be told which Pane to read or type into.
enum PaneIDCopy {
    static let symbol = "number"

    static func copy(_ paneID: String) {
        UIPasteboard.general.string = paneID
    }

    /// An id as a menu shows it under its item's title, on one line. A menu
    /// wraps a long subtitle rather than truncating it, so a longer id keeps
    /// its start and end around an ellipsis.
    static func menuSubtitle(_ id: String, limit: Int = 20) -> String {
        guard id.count > limit else { return id }
        let kept = limit - 1
        return "\(id.prefix(kept / 2))…\(id.suffix(kept - kept / 2))"
    }
}

/// A menu's Copy Pane ID, with the id under the title.
struct CopyPaneIDButton: View {
    let paneID: String

    var body: some View {
        Button {
            PaneIDCopy.copy(paneID)
        } label: {
            Label("Copy Pane ID", systemImage: PaneIDCopy.symbol)
            Text(verbatim: PaneIDCopy.menuSubtitle(paneID))
        }
    }
}
