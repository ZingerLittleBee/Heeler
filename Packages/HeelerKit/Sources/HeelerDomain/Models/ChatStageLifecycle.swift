import Foundation

@MainActor
package enum ChatStageEntry {
    package static func chatDidChange(to chat: AgentChatStore?, viewer: UUID, isOnStage: Bool) {
        guard let chat, isOnStage else { return }
        chat.show(viewer)
    }
}

@MainActor
package enum ChatStageExit {
    package static func watch(
        isOnStage: @escaping () -> Bool,
        interval: Duration = .seconds(1),
        hide: @escaping () -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            await Task.yield()
            while !Task.isCancelled {
                if !isOnStage() {
                    hide()
                    return
                }
                try? await Task.sleep(for: interval)
            }
        }
    }
}

