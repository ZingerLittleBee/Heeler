import SwiftUI
import HeelerCore
import HeelerDomain

extension ConsoleView {
    var whatsNewContext: WhatsNewContext {
        let consoleHosts = hosts.consoleHosts
        return WhatsNewContext(
            resumesConversations: !consoleHosts.newAgentDestinations { console.capabilities(for: $0) }.isEmpty,
            switchesChatConversations: consoleHosts.contains { host in
                let capabilities = console.capabilities(for: host)
                return ResumableProgram.allCases.contains {
                    capabilities.offersConversationSwitch(for: $0.chatProgram)
                }
            },
            showsLiveActivities: UIDevice.current.userInterfaceIdiom == .phone && !consoleHosts.isEmpty)
    }

    var isWhatsNewPromptEligible: Bool {
        hostUpdates?.isPromptDue != true && currentTab.isList
            && (usesSidebarNavigation || detailOnStage == nil)
    }

    func performWhatsNewAction(_ action: WhatsNewAction) {
        switch action {
        case .resumeConversation: resumeFromWhatsNew()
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
}
