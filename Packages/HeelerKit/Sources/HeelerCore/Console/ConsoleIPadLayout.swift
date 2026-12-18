import Foundation

/// Layout preference for the iPad Console.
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

/// Resolves iPad navigation chrome, split columns, push-over-list behavior,
/// and multi-column card grid sizing from the saved layout preference and
/// current scene size class.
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

    package static func gridColumnCount(for availableWidth: Double) -> Int {
        let usable = availableWidth - gridHorizontalPadding * 2
        guard usable > 0 else { return 1 }
        return max(1, Int((usable + gridColumnSpacing) / (gridMinimumCardWidth + gridColumnSpacing)))
    }
}
