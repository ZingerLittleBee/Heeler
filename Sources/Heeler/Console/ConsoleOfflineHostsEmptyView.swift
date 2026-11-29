import SwiftUI

struct ConsoleOfflineHostsEmptyView: View {
    let issues: [ConsoleHostStatusPresentation]
    let onShowIssues: () -> Void
    let onOpenHost: (Host.ID) -> Void
    var onRetry: (() -> Void)? = nil
    var isRetrying = false

    private var hasFailure: Bool {
        issues.contains {
            $0.condition == .cannotConnect
                || $0.condition == .syncIssue
                || $0.condition == .partialFailure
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
            case .paused, .cannotConnect, .syncIssue, .partialFailure: false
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
            case .syncIssue, .partialFailure: return String(localized: "Host Issue on \(issue.hostName)")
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
            return issue.message
        }
        return ConsoleHostIssueSummary(issues: issues)?.detail ?? ""
    }

    private var showsPrimaryIssuesAction: Bool {
        issues.count > 1 || issues.first?.navigates == true
    }

    var body: some View {
        ContentUnavailableView {
            if showsProgress {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.large)
                    Text(titleText)
                }
            } else {
                Label(titleText, systemImage: systemImage)
            }
        } description: {
            if !descriptionText.isEmpty {
                Text(descriptionText)
            }
        } actions: {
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
        .accessibilityIdentifier("console.offlineHostsEmpty")
    }
}
