import Foundation
import HeelerCore

@MainActor
package struct AgentUsageHostEntry: Identifiable {
    package struct Server: Identifiable {
        package let id: Host.ID
        package let store: AgentUsageStore

        package init(
            id: Host.ID,
            store: AgentUsageStore
        ) {
            self.id = id
            self.store = store
        }
    }

    package let id: Host.ID
    package let name: String
    package let store: AgentUsageStore
    package let isConnected: Bool
    package var readsOverHostHelper = false
    package let recordID: Host.ID
    package let servers: [Server]

    package init(
        id: Host.ID, name: String, store: AgentUsageStore, isConnected: Bool, readsOverHostHelper: Bool = false,
        recordID: Host.ID? = nil, servers: [Server]? = nil
    ) {
        self.id = id
        self.name = name
        self.store = store
        self.isConnected = isConnected
        self.readsOverHostHelper = readsOverHostHelper
        self.recordID = recordID ?? id
        self.servers = servers ?? [Server(id: recordID ?? id, store: store)]
    }

    package var reading: AgentUsageScope.HostReading {
        .init(id: id, name: name, state: store.state, refreshFailure: store.refreshFailure,
            isRetryingRefresh: store.isRetryingRefresh, isConnected: isConnected,
            readsOverHostHelper: readsOverHostHelper, pluginVersion: store.pluginVersion,
            isLoading: store.isLoading, isShowingCachedData: store.isShowingCachedData)
    }
}

