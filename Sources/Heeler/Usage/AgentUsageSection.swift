import SwiftUI
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

/// Shared content for the Host summary and the Usage page's loading states.
struct AgentUsageContent: View {
    let state: AgentUsageStore.State
    var refreshFailure: String? = nil
    var isRetryingRefresh = false

    var body: some View {
        switch state {
        case .idle, .loading:
            HStack(spacing: 8) {
                // A List cell built off screen keeps a stopped, hidden
                // spinner once it scrolls in; a fresh one animates.
                ProgressView().id(UUID())
                Text("Loading Usage…").foregroundStyle(.secondary)
            }
        case .requirement(let message):
            Text(message).foregroundStyle(.secondary)
        case .hostHelper(let need):
            Text(need.message).foregroundStyle(.secondary)
        case .unsupportedPlatform:
            Text("Not supported on Windows").foregroundStyle(.secondary)
        case .runtimeMissing:
            Text("Use any Agent on this computer once, or restart Herdr, then refresh Usage.")
                .foregroundStyle(.secondary)
        case .updateRequired:
            Text("Update Heeler to read this Host's Usage format.")
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text(message).foregroundStyle(.secondary)
        case .available(let report):
            if report.refreshing == true {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Refreshing").foregroundStyle(.secondary)
                }
            }
            if let refreshFailure {
                AgentUsageRefreshFailureNote(message: refreshFailure, isRetrying: isRetryingRefresh)
            }
            if report.scan?.state == "partial" {
                Text("Token Usage is still being summarized.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            ForEach(report.programs ?? [], id: \.program) { program in
                VStack(alignment: .leading, spacing: 4) {
                    Text(program.displayName)
                        .font(.headline)
                    if program.supportsUsageLimits {
                        AgentUsageLimitsView(
                            program: program.program, limits: program.usageLimits,
                            isRefreshing: report.isProgramLimitsRefreshing(program.program))
                    }
                    if program.tokenUsage.state == "ok", let totals = program.tokenUsage.totals {
                        Text("Token Usage on this Host")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("Today: \(totals.today.tokens.total.formatted()) tokens")
                            .font(.subheadline)
                        AgentUsageEstimatedCost(summary: totals.today)
                        Text("Last 30 days: \(totals.last30Days.tokens.total.formatted()) tokens")
                            .font(.subheadline)
                        AgentUsageEstimatedCost(summary: totals.last30Days)
                    } else if program.tokenUsage.state == "noData" {
                        Text("No Token Usage recorded on this Host yet.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Token Usage could not be read.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// A failed refresh keeps the earlier report on screen and says so.
struct AgentUsageRefreshFailureNote: View {
    let message: String
    let isRetrying: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Last refresh failed", systemImage: "exclamationmark.triangle")
                .font(.subheadline.weight(.semibold))
            Text(message)
            Text(isRetrying
                ? String(localized: "Showing the last report while Heeler retries.")
                : String(localized: "Showing the last report. Pull to try again."))
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

struct AgentUsageEstimatedCost: View {
    let summary: AgentUsageReport.Summary
    @Environment(\.locale) private var locale

    private var amount: String {
        guard let value = summary.estimatedCostUSD else { return String(localized: "Unpriced") }
        let style = FloatingPointFormatStyle<Double>.Currency(code: "USD").locale(locale)
        if value > 0 && value < 0.01 {
            return "< \(0.01.formatted(style))"
        }
        return value.formatted(style)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Estimated API cost: \(amount)")
            if let unpriced = summary.unpricedTokens, unpriced > 0 {
                Text("\(unpriced.formatted()) tokens unpriced")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// The Host detail's Usage summary: this Host's 30 days at a glance, the
/// tightest Usage Limits window, and the way into the Usage tab.
struct AgentUsageSection: View {
    let hostID: Host.ID
    let hostName: String
    let store: AgentUsageStore
    /// Shows this Host on the Usage tab.
    var openUsage: (() -> Void)?
    @Environment(\.locale) private var locale

    var body: some View {
        Section("Usage") {
            if store.isInitialLoading {
                loadingSummary
                if case .available(let report) = store.state, report.hasReadyLimits {
                    let scope = AgentUsageScope.cached(for: [entry.reading])
                    if let chip = AgentUsageLimitChip.closest(in: scope) {
                        AgentUsageLimitRow(chip: chip)
                    }
                }
            } else if case .available(let report) = store.state {
                summary(report)
            } else {
                AgentUsageContent(state: store.state, refreshFailure: store.refreshFailure,
                    isRetryingRefresh: store.isRetryingRefresh)
            }
            if let openUsage {
                Button(action: openUsage) { openLabel }
                    .accessibilityIdentifier("usage.open")
            }
        }
        .task(id: store.refreshKey) { await store.refresh(userInitiated: true) }
    }

    private var entry: AgentUsageHostEntry {
        AgentUsageHostEntry(id: hostID, name: hostName, store: store, isConnected: true)
    }

    private var openLabel: some View {
        HStack {
            Label("Open in Usage", systemImage: "chart.bar.xaxis")
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
    }

    private var loadingSummary: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Estimated API cost · Last 30 days")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(verbatim: "US$0,000.00")
                .font(.system(size: 28, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .redacted(reason: .placeholder)
                .agentUsageShimmer()
            Text(verbatim: "000M tokens on this Host")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .redacted(reason: .placeholder)
                .agentUsageShimmer()
            AgentUsageDayStripPlaceholder()
                .padding(.top, 10)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading Usage…")
    }

    @ViewBuilder
    private func summary(_ report: AgentUsageReport) -> some View {
        let scope = AgentUsageScope.cached(for: [entry.reading])
        let total = scope.total(.last30Days)
        VStack(alignment: .leading, spacing: 2) {
            Text("Estimated API cost · Last 30 days")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(AgentUsageStyle.cost(total.estimatedCostUSD, locale: locale))
                .font(.system(size: 28, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            Text("\(AgentUsageStyle.tokens(total.tokens.total, locale: locale)) tokens on this Host")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if !scope.dates.isEmpty {
                AgentUsageDayStrip(scope: scope).padding(.top, 10)
            }
            if report.refreshing == true {
                Text("Refreshing").font(.caption).foregroundStyle(.secondary).padding(.top, 4)
            }
            if let failure = store.refreshFailure {
                AgentUsageRefreshFailureNote(message: failure, isRetrying: store.isRetryingRefresh)
                    .padding(.top, 6)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        if let chip = AgentUsageLimitChip.closest(in: scope) {
            AgentUsageLimitRow(chip: chip)
        }
    }
}

/// The last 30 days as one row of cells, oldest first.
struct AgentUsageDayStrip: View, Equatable {
    let scope: AgentUsageScope
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scope == rhs.scope
    }

    var body: some View {
        let dates = Array(scope.dates.suffix(30))
        let values = dates.map { scope.day($0).estimatedCostUSD ?? 0 }
        let maximum = values.max() ?? 0
        VStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(AgentUsageCalendar.ramp(maximum > 0 ? Int((value / maximum * 4).rounded(.up)) : 0))
                        .overlay {
                            if index == values.count - 1 {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .strokeBorder(Color.accentColor, lineWidth: 1.5)
                            }
                        }
                }
            }
            .frame(height: 26)
            HStack {
                Text(dates.first.map {
                    AgentUsageCalendarDay.text($0, locale: locale, calendar: calendar, includesYear: false)
                } ?? "")
                Spacer()
                Text("Today")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }
}

struct AgentUsageDayStripPlaceholder: View {
    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(0..<30, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                        .overlay {
                            if index == 29 {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1.5)
                            }
                        }
                }
            }
            .frame(height: 26)
            .overlay { AgentUsageShimmerSweep() }
            .clipped()
            HStack {
                Text(verbatim: "00 Nov")
                    .redacted(reason: .placeholder)
                    .agentUsageShimmer()
                Spacer()
                Text("Today")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }
}

/// The tightest Usage Limits window on one Host, named "claude-2 · 5-hour"
/// for one of several Claude Code Accounts.
struct AgentUsageLimitRow: View {
    let chip: AgentUsageLimitChip
    @Environment(\.locale) private var locale

    private var title: String {
        chip.account.map { "\($0) · \(chip.title)" } ?? chip.title
    }

    private func subtitle(now: Date) -> String {
        let name = AgentUsageReport.Program.displayName(for: chip.program)
        guard let reset = chip.resetsAt, reset > now else { return name }
        return String(localized: "\(name) · resets in \(AgentUsageStyle.countdown(to: reset, now: now, locale: locale))")
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle().stroke(Color(uiColor: .tertiarySystemFill), lineWidth: 3.5)
                if let percent = chip.percent {
                    Circle()
                        .trim(from: 0, to: min(max(percent / 100, 0), 1))
                        .stroke(AgentUsageStyle.color(for: chip.program),
                            style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                } else if chip.isLoading {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(width: 28, height: 28)
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(subtitle(now: context.date))
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if let percent = chip.percent {
                Text((percent / 100).formatted(.percent.precision(.fractionLength(0)).locale(locale)))
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct AgentUsageLimitsToggle: View {
    let program: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(title, isOn: $isOn)
            .accessibilityIdentifier("usage.\(program)-limits")
    }

    private var title: String {
        switch program {
        case "claude": String(localized: "Claude Code limits")
        case "codex": String(localized: "Codex limits")
        default: String(localized: "Antigravity limits")
        }
    }
}

/// What turning Claude Code limits on does, shown beside the switch.
struct ClaudeUsageLimitsNote: View {
    /// A herdr-core Host has no plugin: its Host Helper asks.
    var readsOverHostHelper = false

    var body: some View {
        Text(readsOverHostHelper
            ? String(localized: "The Host Helper asks Claude Code on this computer for your plan limits. Neither the Helper nor Heeler handles your sign-in. This automated use is not officially supported.")
            : String(localized: "The plugin asks Claude Code on this computer for your plan limits. Neither the plugin nor Heeler handles your sign-in. This automated use is not officially supported."))
    }
}

/// How Antigravity limits are read, shown beside the switch.
struct AgyUsageLimitsNote: View {
    /// A herdr-core or tmux Host has no plugin: its Host Helper asks.
    var readsOverHostHelper = false

    var body: some View {
        Text(readsOverHostHelper
            ? String(localized: "The Host Helper asks Antigravity on this computer for your plan limits. Neither the Helper nor Heeler handles your sign-in.")
            : String(localized: "The plugin asks Antigravity on this computer for your plan limits. Neither the plugin nor Heeler handles your sign-in."))
    }
}
