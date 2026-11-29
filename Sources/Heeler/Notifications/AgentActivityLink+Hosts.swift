import Foundation

extension AgentActivityLink.Target {
    /// The Agent this link opens among the saved `hosts`, or nil for the
    /// Console: the link names no pane, or no single Host answers to it.
    func agent(in hosts: [Host]) -> AgentNotificationTarget? {
        guard let paneID, let hostID = host.resolvedID(in: hosts, paneID: paneID) else { return nil }
        return AgentNotificationTarget(hostID: hostID, paneID: paneID)
    }
}

extension AgentActivityLink.HostReference {
    /// Heeler's own links carry the id. Another app's link is looked up among
    /// the Hosts on its herdr session, since pane ids repeat across sessions:
    /// by the address of any of a Host's routes, and by name only when no
    /// address matches, both ignoring case. Two Hosts answering the same way is no answer, never a guess.
    fileprivate func resolvedID(in hosts: [Host], paneID: String) -> Host.ID? {
        switch self {
        case .id(let id):
            return id
        case .lookup(let value, let session):
            let socket = session.map(HerdrSocketLocation.namedSession) ?? .defaultSession
            let herdrTUI = Self.answering(
                value, among: hosts.filter { $0.serverKind == .herdrTUI && $0.socketLocation == socket })
            guard herdrTUI.isEmpty else { return herdrTUI.count == 1 ? herdrTUI.first?.id : nil }
            let others = Self.answering(
                value, among: hosts.filter { $0.answersLookup(onSession: session, paneID: paneID) })
            return others.count == 1 ? others.first?.id : nil
        }
    }

    private static func answering(_ value: String, among hosts: [Host]) -> [Host] {
        let byAddress = hosts.filter { $0.answers(toAddress: value) }
        return byAddress.isEmpty ? hosts.filter { matches($0.name, value) } : byAddress
    }

    private static func matches(_ field: String, _ value: String) -> Bool {
        field.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(value) == .orderedSame
    }
}

extension Host {
    fileprivate func answersLookup(onSession session: String?, paneID: String) -> Bool {
        switch serverKind {
        case .herdrCore:
            HerdrCoreSessionName.normalized(sessionName) == HerdrCoreSessionName.normalized(session ?? "")
        case .tmux:
            TmuxSocketName.normalized(sessionName) == TmuxSocketName.normalized(session ?? "")
        case .rex:
            session == nil && RexPaneAddress(paneID: paneID) != nil
        case .herdrTUI, .unconfirmed:
            false
        }
    }
}
