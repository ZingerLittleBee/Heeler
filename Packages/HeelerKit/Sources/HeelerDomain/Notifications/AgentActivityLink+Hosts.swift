import Foundation
import HeelerExtensionCore
import HeelerCore
import HeelerTransport

extension AgentActivityLink.Target {
    /// The Agent this link opens among the saved `hosts`, or nil for the
    /// Console: the link names no pane, or no single Host answers to it.
    package func agent(in hosts: [Host]) -> AgentNotificationTarget? {
        guard let paneID, let hostID = host.resolvedID(in: hosts, paneID: paneID) else { return nil }
        return AgentNotificationTarget(hostID: hostID, paneID: paneID)
    }
}

extension AgentActivityLink.HostReference {
    /// Heeler's own links carry the id. Another app's link is looked up among
    /// the Hosts on its session that can hold its pane, since pane ids repeat across sessions:
    /// by the address of any of a Host's routes, and by name only when no
    /// address matches, both ignoring case. Two Hosts answering the same way is no answer, never a guess.
    fileprivate func resolvedID(in hosts: [Host], paneID: String) -> Host.ID? {
        switch self {
        case .id(let id):
            return id
        case .lookup(let value, let session):
            guard let pane = LinkedPane(paneID) else { return nil }
            let holding = hosts.filter { $0.holds(pane, onSession: session) }
            let herdrTUI = Self.answering(value, among: holding.filter { $0.serverKind == .herdrTUI })
            guard herdrTUI.isEmpty else { return herdrTUI.count == 1 ? herdrTUI.first?.id : nil }
            let others = Self.answering(value, among: holding.filter { $0.serverKind != .herdrTUI })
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

fileprivate enum LinkedPane {
    case herdr
    case tmux
    case rex

    init?(_ paneID: String) {
        if TmuxInventoryLoop.isPaneID(paneID) {
            self = .tmux
        } else if RexPaneAddress(paneID: paneID) != nil {
            self = .rex
        } else if paneID.contains("/") {
            return nil
        } else {
            self = .herdr
        }
    }
}

extension Host {
    fileprivate func holds(_ pane: LinkedPane, onSession session: String?) -> Bool {
        switch serverKind {
        case .herdrTUI:
            pane == .herdr && socketLocation == (session.map(HerdrSocketLocation.namedSession) ?? .defaultSession)
        case .herdrCore:
            pane == .herdr
                && HerdrCoreSessionName.normalized(sessionName) == HerdrCoreSessionName.normalized(session ?? "")
        case .tmux:
            pane == .tmux && TmuxSocketName.normalized(sessionName) == TmuxSocketName.normalized(session ?? "")
        case .rex:
            pane == .rex && session == nil
        case .unconfirmed:
            false
        }
    }
}
