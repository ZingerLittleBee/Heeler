package enum PinMenuCopy {
    package static func agent(isPinned: Bool) -> String {
        isPinned ? String(localized: "Unpin Agent") : String(localized: "Pin Agent")
    }

    package static func terminal(isPinned: Bool) -> String {
        isPinned ? String(localized: "Unpin Terminal") : String(localized: "Pin Terminal")
    }

    package static func workspace(isPinned: Bool) -> String {
        isPinned ? String(localized: "Unpin Workspace") : String(localized: "Pin Workspace")
    }

    package static func symbol(isPinned: Bool) -> String {
        isPinned ? "pin.slash" : "pin"
    }
}
