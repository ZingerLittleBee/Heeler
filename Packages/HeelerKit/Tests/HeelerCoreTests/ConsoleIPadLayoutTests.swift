import Testing

@testable import HeelerCore

@Suite("iPad Console layout policy")
struct ConsoleIPadLayoutTests {
    @Test func resolveDefaultsToSidebarAndRoundTripsCases() {
        #expect(ConsoleIPadLayoutMode.allCases == [.sidebar, .fullScreen])
        #expect(ConsoleIPadLayoutMode.resolve(rawValue: nil) == .sidebar)
        #expect(ConsoleIPadLayoutMode.resolve(rawValue: "") == .sidebar)
        #expect(ConsoleIPadLayoutMode.resolve(rawValue: "unknown") == .sidebar)
        #expect(ConsoleIPadLayoutMode.resolve(rawValue: "sidebar") == .sidebar)
        #expect(ConsoleIPadLayoutMode.resolve(rawValue: "full-screen") == .fullScreen)
        for mode in ConsoleIPadLayoutMode.allCases {
            #expect(!mode.title.isEmpty)
        }
    }

    @Test func policyResolvesSidebarVsFullScreenOnRegularIPad() {
        let sidebar = ConsoleIPadLayoutPolicy(mode: .sidebar, isRegularWidth: true, isPad: true)
        #expect(sidebar.usesSidebarNavigation)
        #expect(!sidebar.usesFullScreenPush)
        #expect(!sidebar.pushesDetailOverList)
        #expect(sidebar.usesSplitColumns)
        #expect(!sidebar.usesMultiColumnGrid)

        let fullScreen = ConsoleIPadLayoutPolicy(mode: .fullScreen, isRegularWidth: true, isPad: true)
        #expect(!fullScreen.usesSidebarNavigation)
        #expect(fullScreen.usesFullScreenPush)
        #expect(fullScreen.pushesDetailOverList)
        #expect(!fullScreen.usesSplitColumns)
        #expect(fullScreen.usesMultiColumnGrid)
    }

    @Test func policyResolvesCompactIPadAndIPhoneVariants() {
        for mode in ConsoleIPadLayoutMode.allCases {
            let compactIPad = ConsoleIPadLayoutPolicy(mode: mode, isRegularWidth: false, isPad: true)
            #expect(!compactIPad.usesSidebarNavigation)
            #expect(!compactIPad.usesFullScreenPush)
            #expect(compactIPad.pushesDetailOverList)
            #expect(!compactIPad.usesSplitColumns)
            #expect(!compactIPad.usesMultiColumnGrid)

            let compactIPhone = ConsoleIPadLayoutPolicy(mode: mode, isRegularWidth: false, isPad: false)
            #expect(!compactIPhone.usesSidebarNavigation)
            #expect(!compactIPhone.usesFullScreenPush)
            #expect(compactIPhone.pushesDetailOverList)
            #expect(!compactIPhone.usesSplitColumns)
            #expect(!compactIPhone.usesMultiColumnGrid)

            let regularIPhone = ConsoleIPadLayoutPolicy(mode: mode, isRegularWidth: true, isPad: false)
            #expect(!regularIPhone.usesSidebarNavigation)
            #expect(!regularIPhone.usesFullScreenPush)
            #expect(!regularIPhone.pushesDetailOverList)
            #expect(regularIPhone.usesSplitColumns)
            #expect(!regularIPhone.usesMultiColumnGrid)
        }
    }

    @Test func gridColumnCountScalesAcrossWidths() {
        #expect(ConsoleIPadLayoutPolicy.gridColumnCount(for: 0) == 1)
        #expect(ConsoleIPadLayoutPolicy.gridColumnCount(for: 320) == 1)
        #expect(ConsoleIPadLayoutPolicy.gridColumnCount(for: 500) == 1)
        #expect(ConsoleIPadLayoutPolicy.gridColumnCount(for: 744) == 2)
        #expect(ConsoleIPadLayoutPolicy.gridColumnCount(for: 834) == 2)
        #expect(ConsoleIPadLayoutPolicy.gridColumnCount(for: 1032) == 3)
        #expect(ConsoleIPadLayoutPolicy.gridColumnCount(for: 1194) == 3)
        #expect(ConsoleIPadLayoutPolicy.gridColumnCount(for: 1366) == 4)
    }
}
