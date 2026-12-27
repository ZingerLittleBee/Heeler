import Foundation

package enum ConsoleIPadLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case sidebar
    case fullScreen = "full-screen"

    package static let defaultsKey = "console.ipad-layout"

    package var id: Self { self }

    package var title: String {
        switch self {
        case .sidebar: String(localized: "Sidebar")
        case .fullScreen: String(localized: "Full Screen")
        }
    }

    package static func resolve(rawValue: String?) -> Self {
        rawValue.flatMap(Self.init(rawValue:)) ?? .sidebar
    }
}

package struct ConsoleIPadLayoutPolicy: Equatable, Sendable {
    package let mode: ConsoleIPadLayoutMode
    package let isRegularWidth: Bool
    package let isPad: Bool

    package init(mode: ConsoleIPadLayoutMode, isRegularWidth: Bool, isPad: Bool) {
        self.mode = mode
        self.isRegularWidth = isRegularWidth
        self.isPad = isPad
    }

    package var usesSidebarNavigation: Bool { isRegularWidth && isPad && mode == .sidebar }
    package var usesFullScreenPush: Bool { isRegularWidth && isPad && mode == .fullScreen }
    package var pushesDetailOverList: Bool { !isRegularWidth || usesFullScreenPush }
    package var usesSplitColumns: Bool { isRegularWidth && !usesFullScreenPush }
    package var usesMultiColumnGrid: Bool { usesFullScreenPush }

    package static let gridMinimumCardWidth: Double = 320
    package static let gridColumnSpacing: Double = 14
    package static let gridRowSpacing: Double = 14
    package static let gridHorizontalPadding: Double = 20
}
