import SwiftUI
import HeelerCore
import HeelerDomain

extension ConsoleView {
    func performWhatsNewAction(_ action: WhatsNewAction) {
        switch action {
        case .resumeConversation: resumeFromWhatsNew()
        case .browseByGroup: browseByGroupFromWhatsNew()
        case .openURL(let url): openURL(url)
        }
    }

    func resumeFromWhatsNew() {
        isShowingSettingsSheet = false
        if !currentTab.isList { selectedTab.wrappedValue = .agents }
        Task {
            var attempts = 0
            while isPresentingOverConsole, attempts < 30 {
                attempts += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
            isResumingConversation = true
        }
    }

    private func browseByGroupFromWhatsNew() {
        isShowingSettingsSheet = false
        listPresentation.select(.byGroup)
        selectedTab.wrappedValue = .agents
    }
}
