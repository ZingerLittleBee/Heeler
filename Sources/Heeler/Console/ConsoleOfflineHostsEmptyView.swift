import SwiftUI

struct ConsoleOfflineHostsEmptyView: View {
    let issues: [ConsoleHostStatusPresentation]
    let onShowIssues: () -> Void
    let onOpenHost: (Host.ID) -> Void
    var onRetry: (() -> Void)? = nil
    var isRetrying = false

    private var hasFailure: Bool {
        issues.contains {
            $0.condition == .cannotConnect || $0.condition == .syncIssue
        }
    }

    private var canRetry: Bool {
        onRetry != nil && issues.contains {
            $0.condition == .cannotConnect || $0.condition == .reconnecting
        }
    }

    private var showsProgress: Bool {
        !hasFailure && issues.contains {
            switch $0.condition {
            case .connecting, .reconnecting, .loadingAgents, .loadingTerminals: true
            case .paused, .cannotConnect, .syncIssue: false
            }
        }
    }

    private var titleText: String {
        if issues.count == 1, let issue = issues.first {
            switch issue.condition {
            case .paused: return String(localized: "Connection Paused")
            case .connecting: return String(localized: "Connecting to \(issue.hostName)…")
            case .reconnecting: return String(localized: "Reconnecting to \(issue.hostName)…")
            case .cannotConnect: return String(localized: "Can't Connect to \(issue.hostName)")
            case .syncIssue: return String(localized: "Host Issue on \(issue.hostName)")
            case .loadingAgents: return String(localized: "Loading Agents…")
            case .loadingTerminals: return String(localized: "Loading Terminals…")
            }
        }
        return ConsoleHostIssueSummary(issues: issues)?.title ?? String(localized: "Hosts Not Connected")
    }

    private var systemImage: String {
        if issues.count == 1, let issue = issues.first {
            return issue.systemImage
        }
        if hasFailure {
            return "exclamationmark.triangle"
        }
        if !issues.isEmpty && issues.allSatisfy({ $0.condition == .paused }) {
            return "pause.circle"
        }
        return "dot.radiowaves.left.and.right"
    }

    private var descriptionText: String {
        if issues.count == 1, let issue = issues.first {
            return issue.condition == .connecting ? "" : issue.message
        }
        return ConsoleHostIssueSummary(issues: issues)?.detail ?? ""
    }

    private var showsPrimaryIssuesAction: Bool {
        issues.count > 1 || issues.first?.navigates == true
    }

    private var hostLink: HostLink {
        let pending = issues.filter { $0.condition != .paused }
        if pending.contains(where: { $0.condition == .reconnecting }) { return .broken }
        if pending.allSatisfy({ $0.condition == .loadingAgents || $0.condition == .loadingTerminals }) {
            return .open
        }
        return .opening
    }

    private var linkHostName: String {
        issues.count == 1 ? issues[0].hostName : issues.map(\.hostName).formatted(.list(type: .and))
    }

    var body: some View {
        Group {
            if showsProgress {
                HostLinkStatus(
                    link: hostLink, hostName: linkHostName, title: titleText,
                    detail: descriptionText.isEmpty ? nil : descriptionText,
                    palette: .system, colorScheme: nil
                ) {
                    if showsPrimaryIssuesAction || canRetry {
                        VStack(spacing: 12) { actions }
                    }
                }
            } else {
                ContentUnavailableView {
                    Label(titleText, systemImage: systemImage)
                } description: {
                    if !descriptionText.isEmpty {
                        Text(descriptionText)
                    }
                } actions: {
                    actions
                }
            }
        }
        .accessibilityIdentifier("console.offlineHostsEmpty")
    }

    @ViewBuilder
    private var actions: some View {
        if showsPrimaryIssuesAction {
            Button("Show Host Issues") {
                if issues.count == 1, let issue = issues.first {
                    onOpenHost(issue.serverID)
                } else {
                    onShowIssues()
                }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .frame(minHeight: 44)
            .hoverEffect(.highlight)
        }
        if canRetry, let onRetry {
            Button {
                onRetry()
            } label: {
                if isRetrying {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text("Retry")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .frame(minWidth: 44, minHeight: 44)
            .disabled(isRetrying)
            .hoverEffect(.highlight)
        }
    }
}
