import SwiftUI
import HeelerExtensionCore
import HeelerCore
import HeelerDomain


/// The Usage tab's page: Token Usage added up across the scope's Hosts,
/// read by day, with Usage Limits kept per Host.
struct AgentUsageDashboard: View {
    let entries: [AgentUsageHostEntry]
    /// nil reads every Host.
    @Binding var scopeHostID: Host.ID?
    /// Shared with an iPad's sidebar, whose figures follow it.
    @Binding var metric: AgentUsageMetric
    /// An iPad's wide layout reads Usage Limits in place of Token Usage.
    @Binding var showsLimits: Bool
    /// A widget asked for the scope's Usage Limits: the wide layout's page,
    /// or the sheet.
    @Binding var limitsRequested: Bool
    /// An iPad's detail column lays the page out in two columns when it
    /// has the width for them.
    var allowsColumns = false
    var usesInlineHeader = false
    var onAddHost: (() -> Void)? = nil

    init(
        entries: [AgentUsageHostEntry], scopeHostID: Binding<Host.ID?>, metric: Binding<AgentUsageMetric>,
        showsLimits: Binding<Bool> = .constant(false), limitsRequested: Binding<Bool> = .constant(false),
        allowsColumns: Bool = false, usesInlineHeader: Bool = false, onAddHost: (() -> Void)? = nil
    ) {
        self.entries = entries
        _scopeHostID = scopeHostID
        _metric = metric
        _showsLimits = showsLimits
        _limitsRequested = limitsRequested
        self.allowsColumns = allowsColumns
        self.usesInlineHeader = usesInlineHeader
        self.onAddHost = onAddHost
    }

    private enum LayoutWidth: Equatable {
        case unmeasured
        case compact
        case wide
    }

    @State private var range = AgentUsageRange.last30Days
    @State private var selectedDay: String?
    @State private var daySheet: AgentUsageDaySelection?
    @State private var isShowingLimits = false
    @State private var accountsHostID: Host.ID?
    @State private var breakdownSelection = AgentUsageBreakdownSelection()
    @State private var layoutWidth: LayoutWidth = .unmeasured
    @State private var barBottom: CGFloat = 0
    @State private var titleIsUnderBar = false
    @ScaledMetric(relativeTo: .largeTitle) private var heroFontSize: CGFloat = 40
    @ScaledMetric(relativeTo: .largeTitle) private var wideHeroFontSize: CGFloat = 56
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.usageConsole) private var usageConsole

    private var scopedEntries: [AgentUsageHostEntry] {
        guard let scopeHostID else { return entries }
        return entries.filter { $0.id == scopeHostID }
    }

    private var showsNoHostsEmptyState: Bool {
        entries.isEmpty && usageConsole?.everyUsageHostIsOff != true
    }

    var body: some View {
        let scope = AgentUsageScope.cached(for: scopedEntries.map(\.reading))
        let subtitle = subtitleText(for: scope)
        Group {
            if showsNoHostsEmptyState {
                noHostsEmptyState
            } else {
                dashboardScrollView(scope: scope, subtitle: subtitle)
            }
        }
        .toolbar {
            if isWide, !entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { widePicker }
                if !showsLimits {
                    ToolbarItem(placement: .topBarTrailing) {
                        rangePicker.fixedSize(horizontal: true, vertical: false)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task { await refresh() }
                    }
                    .disabled(scope.isInitialLoading || scope.isRefreshing)
                }
                if showsLimits && usageConsole != nil {
                    ToolbarItem(placement: .topBarTrailing) { AgentUsageSettingsButton() }
                }
            }
        }
        .modifier(AgentUsageSettingsDestinations())
        .onGeometryChange(for: LayoutWidth.self) { proxy in
            guard proxy.size.width > 0 else { return .unmeasured }
            return allowsColumns && proxy.size.width >= 860 ? .wide : .compact
        } action: {
            layoutWidth = $0
        }
        .modifier(AgentUsageTitleBar(
            usesInlineHeader: usesInlineHeader && !showsNoHostsEmptyState,
            usesLargeTitle: usesInlineHeader && showsNoHostsEmptyState,
            subtitle: subtitle,
            isUnderBar: titleIsUnderBar))
        .background {
            ForEach(entries) { entry in
                let isScoped = scopeHostID == nil || scopeHostID == entry.id
                ForEach(entry.servers) { server in
                    if server.id == entry.recordID || !entry.isConnected || entry.store.refreshFailure != nil {
                        Color.clear.task(id: server.store.refreshKey) {
                            if !isScoped {
                                try? await Task.sleep(for: .milliseconds(250))
                                guard !Task.isCancelled else { return }
                            }
                            await server.store.refresh(userInitiated: isScoped)
                        }
                    }
                }
            }
        }
        .sheet(item: $daySheet) { selection in
            AgentUsageDaySheet(scope: scope, selection: selection, isFormSheet: sizeClass == .regular)
                .presentationSizing(.form)
        }
        .sheet(isPresented: $isShowingLimits) {
            AgentUsageLimitsSheet(entries: scopedEntries)
        }
        .modifier(HostAccountsSheetPresenter(hostID: $accountsHostID, entries: entries))
        .onChange(of: scopeHostID) { selectedDay = nil }
        .onChange(of: limitsRequested && layoutWidth != .unmeasured, initial: true) { _, ready in
            guard ready else { return }
            limitsRequested = false
            if isWide { showsLimits = true } else { isShowingLimits = true }
        }
    }

    private var noHostsEmptyState: some View {
        ContentUnavailableView {
            Label("No Hosts", systemImage: "chart.bar.xaxis")
        } description: {
            Text("Add a Host to read its Usage.")
        } actions: {
            if let onAddHost {
                EmptyStateActions {
                    EmptyStateButton("Add Host", prominence: .primary, action: onAddHost)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func dashboardScrollView(scope: AgentUsageScope, subtitle: String?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if usesInlineHeader {
                    ScrollHeaderTitle(
                        barBottom: barBottom,
                        isUnderBar: $titleIsUnderBar,
                        showsSubtitle: subtitle != nil
                    ) {
                        Text("Usage")
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                    } subtitle: {
                        if let subtitle {
                            Text(subtitle)
                                .monospacedDigit()
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        }
                    }
                    .padding(.top, 2)
                }
                if isWide && showsLimits && !entries.isEmpty {
                    AgentUsageLimitsPage(entries: scopedEntries) {
                        showsLimits = false
                    }
                } else {
                    if !isWide, !entries.isEmpty { controls }
                    content(scope)
                }
            }
            .padding(.horizontal, isWide ? 30 : 16)
            .padding(.bottom, 24)
            .frame(maxWidth: isWide ? 1_240 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .global).minY
        } action: { barBottom = $0 }
        .refreshable {
            await Task { @MainActor in
                await refresh()
            }.value
        }
    }

    private var isWide: Bool { layoutWidth == .wide }

    private func refresh() async {
        var connected: [AgentUsageHostEntry] = []
        for entry in scopedEntries {
            if entry.isConnected {
                connected.append(entry)
            } else {
                for store in entry.servers.map(\.store) {
                    Task { await store.pullToRefresh() }
                }
            }
        }
        guard !connected.isEmpty else { return }
        await withDiscardingTaskGroup { group in
            for entry in connected {
                let activeStore = entry.store
                let siblingStores = entry.servers.filter { $0.id != entry.recordID }.map(\.store)
                group.addTask {
                    await Self.refreshConnectedEntry(
                        activeStore: activeStore,
                        siblingStores: siblingStores)
                }
            }
        }
    }

    private nonisolated static func refreshConnectedEntry(
        activeStore: AgentUsageStore,
        siblingStores: [AgentUsageStore]
    ) async {
        await activeStore.pullToRefresh()
        let activeFailed = await MainActor.run {
            if case .failed = activeStore.state {
                return true
            }
            return activeStore.refreshFailure != nil
        }
        guard activeFailed, !siblingStores.isEmpty else { return }
        await withDiscardingTaskGroup { siblingGroup in
            for sibling in siblingStores {
                siblingGroup.addTask { await sibling.pullToRefresh() }
            }
        }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                metricPicker
                    .fixedSize(horizontal: true, vertical: false)
                rangePicker
            }
            VStack(spacing: 8) {
                metricPicker
                rangePicker
            }
        }
        .pickerStyle(.segmented)
        .padding(.top, usesInlineHeader ? 12 : 8)
    }

    private func subtitleText(for scope: AgentUsageScope) -> String? {
        if scope.isInitialLoading { return String(localized: "Loading Usage…") }
        if scope.isRefreshing { return String(localized: "Refreshing") }
        let oldest = scope.included.compactMap { AgentUsageLimitsView.date($0.report.generatedAt) }.min()
        return oldest.map { String(localized: "Updated \($0.formatted(date: .omitted, time: .shortened))") }
    }

    private var metricPicker: some View {
        Picker("Metric", selection: $metric) {
            ForEach(AgentUsageMetric.allCases) { Text($0.title).tag($0) }
        }
    }

    private var rangePicker: some View {
        Picker("Range", selection: $range) {
            ForEach(AgentUsageRange.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
    }

    private var widePicker: some View {
        Picker("View", selection: Binding(
            get: { showsLimits ? nil : metric },
            set: { value in
                if let value { metric = value }
                showsLimits = value == nil
            }
        )) {
            ForEach(AgentUsageMetric.allCases) { Text($0.title).tag(Optional($0)) }
            Text("Limits").tag(AgentUsageMetric?.none)
        }
        .pickerStyle(.segmented)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private func content(_ scope: AgentUsageScope) -> some View {
        if entries.isEmpty {
            message(scope)
        } else if scope.isInitialLoading {
            loadingContent(scope)
        } else if scope.isEmpty {
            message(scope)
        } else {
            ForEach(scope.included.filter { $0.refreshFailure != nil }) { host in
                failureBanner(host, isOnlyHost: scope.included.count == 1)
            }
            accountsNotice
            if isWide {
                AgentUsageWideColumns {
                    VStack(alignment: .leading, spacing: 0) {
                        wideHero(scope)
                        programRows(scope)
                    }
                } trailing: {
                    wideChart(scope)
                }
                AgentUsageWideColumns {
                    wideCalendar(scope)
                } trailing: {
                    wideBreakdown(scope)
                }
                .padding(.top, 30)
                AgentUsageLimitsStrip(entries: scopedEntries.filter { entry in
                    scope.included.contains { $0.id == entry.id }
                }) { showsLimits = true }
                .padding(.top, 30)
            } else {
                hero(scope)
                limitsSection(scope)
                chartCard(scope)
                calendarCard(scope)
                if showsHosts(scope) { hostsSection(scope) }
                programsSection(scope)
                breakdownSection(scope)
            }
            footer(scope)
        }
    }

    @ViewBuilder
    private func loadingContent(_ scope: AgentUsageScope) -> some View {
        if isWide {
            AgentUsageWideColumns {
                VStack(alignment: .leading, spacing: 0) {
                    loadingWideHero(scope)
                    loadingProgramRows
                }
            } trailing: {
                loadingWideChart
            }
            AgentUsageWideColumns {
                loadingWideCalendar
            } trailing: {
                loadingWideBreakdown(scope)
            }
            .padding(.top, 30)
            if scope.hasReadyLimits {
                AgentUsageLimitsStrip(entries: scopedEntries.filter { entry in
                    scope.included.contains { $0.id == entry.id }
                }) { showsLimits = true }
                .padding(.top, 30)
            } else {
                AgentUsageLimitsStrip(
                    entries: scopedEntries.filter(\.isConnected),
                    isLoading: true
                ) { showsLimits = true }
                .padding(.top, 30)
            }
        } else {
            loadingHero(scope)
            if scope.hasReadyLimits {
                limitsSection(scope)
            } else {
                loadingLimitsSection(scope)
            }
            loadingChartCard
            loadingCalendarCard
            if showsHosts(scope) { loadingHostsSection(scope) }
            loadingProgramsSection
            loadingBreakdownSection
        }
        loadingFooter
    }

    private var anyLimitsEnabled: Bool {
        scopedEntries.contains { $0.store.limits.claude || $0.store.limits.codex || $0.store.limits.agy }
    }

    private func heroSublinesAnchor(_ scope: AgentUsageScope) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "000M tokens on this Host")
                .font(.subheadline)
                .lineLimit(1)
            Text(verbatim: "Includes unpriced tokens (000M)")
                .font(.footnote)
                .lineLimit(1)
            if !scope.excluded.isEmpty {
                Text(notIncluded(scope))
                    .font(.footnote)
                    .padding(.top, 3)
            }
        }
        .hidden()
        .accessibilityHidden(true)
    }

    private func hero(_ scope: AgentUsageScope) -> some View {
        let summary = selectedDay.map(scope.day) ?? scope.total(range)
        let metricName = metric == .cost ? String(localized: "Estimated API cost") : String(localized: "Token Usage")
        let label: Text
        if let selectedDay {
            label = Text(AgentUsageCalendarDay.text(selectedDay, locale: locale, calendar: calendar,
                    includesYear: false, includesWeekday: true))
                .fontWeight(.semibold).foregroundStyle(.primary)
                + Text(" · \(metricName)")
        } else {
            label = Text("\(metricName) · \(rangeName)")
        }
        return VStack(alignment: .leading, spacing: 0) {
            label
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, selectedDay != nil ? 76 : 0)
                .overlay(alignment: .trailing) {
                    if selectedDay != nil {
                        Button {
                            selectedDay = nil
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "xmark.circle.fill")
                                Text("Reset")
                            }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear selected day")
                        .accessibilityHint("Shows \(rangeName) totals")
                        .accessibilityIdentifier("usage.hero.resetDay")
                    }
                }
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .leading) {
                    Text(verbatim: "0")
                        .font(.system(size: heroFontSize, weight: .semibold))
                        .lineLimit(1)
                        .hidden()
                        .accessibilityHidden(true)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(metric == .cost
                            ? AgentUsageStyle.cost(summary.estimatedCostUSD, locale: locale)
                            : AgentUsageStyle.tokens(summary.tokens.total, locale: locale))
                            .font(.system(size: heroFontSize, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        if metric == .tokens {
                            Text("tokens").font(.title3)
                        }
                    }
                }
                ZStack(alignment: .topLeading) {
                    heroSublinesAnchor(scope)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(otherFigure(summary, hostCount: scope.included.count))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if let unpriced = summary.unpricedTokens, unpriced > 0, metric == .cost {
                            Text("Includes unpriced tokens (\(AgentUsageStyle.tokens(unpriced, locale: locale)))")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        if !scope.excluded.isEmpty {
                            Text(notIncluded(scope))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.top, 3)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture {
                if selectedDay != nil { selectedDay = nil }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(selectedDay != nil ? .isButton : [])
            .accessibilityHint(
                selectedDay != nil
                    ? String(localized: "Double-tap to clear the selected day and show \(rangeName).")
                    : "")
        }
        .padding(.top, 18)
        .padding(.horizontal, 4)
    }

    private func loadingHero(_ scope: AgentUsageScope) -> some View {
        let metricName = metric == .cost ? String(localized: "Estimated API cost") : String(localized: "Token Usage")
        return VStack(alignment: .leading, spacing: 0) {
            Text("\(metricName) · \(rangeName)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .leading) {
                    Text(verbatim: "0")
                        .font(.system(size: heroFontSize, weight: .semibold))
                        .lineLimit(1)
                        .hidden()
                        .accessibilityHidden(true)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: metric == .cost ? "US$0,000.00" : "00.0B")
                            .font(.system(size: heroFontSize, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .redacted(reason: .placeholder)
                            .agentUsageShimmer()
                        if metric == .tokens {
                            Text("tokens")
                                .font(.title3)
                                .redacted(reason: .placeholder)
                                .agentUsageShimmer()
                        }
                    }
                }
                ZStack(alignment: .topLeading) {
                    heroSublinesAnchor(scope)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: metric == .cost ? "00.0B tokens on this Host" : "Estimated API cost US$0,000.00")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                            .redacted(reason: .placeholder)
                            .agentUsageShimmer()
                        if !scope.excluded.isEmpty {
                            Text(notIncluded(scope))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.top, 3)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 18)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading Usage…")
    }

    /// "211M tokens on these 2 Hosts": the figure the hero does not lead with.
    private func otherFigure(_ summary: AgentUsageReport.Summary, hostCount: Int) -> String {
        switch metric {
        case .cost:
            let tokens = AgentUsageStyle.tokens(summary.tokens.total, locale: locale)
            return hostCount == 1
                ? String(localized: "\(tokens) tokens on this Host")
                : String(localized: "\(tokens) tokens on these \(hostCount.formatted()) Hosts")
        case .tokens:
            let cost = AgentUsageStyle.cost(summary.estimatedCostUSD, locale: locale)
            return hostCount == 1
                ? String(localized: "Estimated API cost \(cost) on this Host")
                : String(localized: "Estimated API cost \(cost) on these \(hostCount.formatted()) Hosts")
        }
    }

    private var rangeName: String { range.name }

    // MARK: Usage Limits

    private func limitsSection(_ scope: AgentUsageScope) -> some View {
        let chips = AgentUsageLimitChip.chips(in: scope)
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeader(
                String(localized: "Usage Limits"),
                detail: scope.included.count > 1 && !chips.isEmpty ? String(localized: "per Host") : nil
            ) {
                Button {
                    isShowingLimits = true
                } label: {
                    Text("Details")
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
            }
            if chips.isEmpty {
                Button { isShowingLimits = true } label: {
                    Text("Usage Limits are off.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: anyLimitsEnabled ? 56 : nil, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(chips) { chip in
                            Button { isShowingLimits = true } label: {
                                AgentUsageLimitChipView(chip: chip, showsHost: scope.included.count > 1)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)
            }
        }
        .padding(.top, 22)
    }

    private func loadingLimitsSection(_ scope: AgentUsageScope) -> some View {
        let activeCount = max(scopedEntries.count - scope.excluded.count, 0)
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeader(
                String(localized: "Usage Limits"),
                detail: activeCount > 1 && anyLimitsEnabled ? String(localized: "per Host") : nil
            ) {
                Button {
                    isShowingLimits = true
                } label: {
                    Text("Details")
                        .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                }
            }
            if !anyLimitsEnabled {
                Button { isShowingLimits = true } label: {
                    Text("Usage Limits are off.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                }
                .buttonStyle(.plain)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        AgentUsageLimitChipPlaceholder(title: "Claude Code", window: "Weekly")
                        AgentUsageLimitChipPlaceholder(title: "Antigravity", window: "Gemini · Weekly")
                    }
                    .padding(.horizontal, 16)
                }
                .padding(.horizontal, -16)
                .disabled(true)
            }
        }
        .padding(.top, 22)
    }

    private func chartDates(_ scope: AgentUsageScope) -> [String] {
        Array(scope.dates.suffix(max(range.dayCount, 7)))
    }

    private func chartCard(_ scope: AgentUsageScope) -> some View {
        AgentUsageDailyChart(
            scope: scope, metric: metric, dates: chartDates(scope), selection: $selectedDay)
            .padding(16)
            .background(cardBackground)
            .padding(.top, 12)
    }

    private var loadingChartCard: some View {
        AgentUsageDailyChartPlaceholder(pinsSelection: false)
            .padding(16)
            .background(cardBackground)
            .padding(.top, 12)
    }

    private func calendarCard(_ scope: AgentUsageScope) -> some View {
        let dates = scope.dates
        let today = dates.last ?? AgentUsageLocalCalendar.todayString(calendar: calendar)
        let first = dates.suffix(30).first ?? AgentUsageLocalCalendar.firstDayString(endingOn: today)
        let values = Dictionary(uniqueKeysWithValues: dates.map { ($0, metric.value(of: scope.day($0))) })
        let coveredFrom = scope.included.compactMap { $0.report.scan?.coveredFrom }.min()
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(dayText(first)) – \(dayText(today))")
                        .font(.headline)
                    Spacer(minLength: 8)
                    ViewThatFits(in: .horizontal) {
                        Text(metric == .cost ? String(localized: "Estimated API cost per day") : String(localized: "Tokens per day"))
                        Text("Per day")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                AgentUsageCalendar(
                    values: values, today: today, coveredFrom: coveredFrom, selected: daySheet?.day
                ) { day in
                    daySheet = AgentUsageDaySelection(day: day, dates: Array(dates.suffix(30)))
                }
            }
            .padding(16)
            .background(cardBackground)
            if let note = scope.dayNote {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
                    .padding(.top, 7)
            }
        }
        .padding(.top, 16)
    }

    private var loadingCalendarCard: some View {
        let today = AgentUsageLocalCalendar.todayString(calendar: calendar)
        let first = AgentUsageLocalCalendar.firstDayString(endingOn: today)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(dayText(first)) – \(dayText(today))")
                        .font(.headline)
                    Spacer(minLength: 8)
                    ViewThatFits(in: .horizontal) {
                        Text(metric == .cost ? String(localized: "Estimated API cost per day") : String(localized: "Tokens per day"))
                        Text("Per day")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                AgentUsageCalendar(
                    values: [:], today: today, coveredFrom: nil, isLoading: true
                ) { _ in }
            }
            .padding(16)
            .background(cardBackground)
            Text(verbatim: "Days shown in \(TimeZone.current.identifier).")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .redacted(reason: .placeholder)
                .agentUsageShimmer()
                .padding(.horizontal, 16)
                .padding(.top, 7)
                .accessibilityHidden(true)
        }
        .padding(.top, 16)
    }

    // MARK: Hosts

    private func showsHosts(_ scope: AgentUsageScope) -> Bool {
        scopeHostID == nil && entries.count > 1
    }

    private func hostsSection(_ scope: AgentUsageScope) -> some View {
        let total = scope.included.reduce(0) { $0 + metric.value(of: $1.last30Days) }
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeader(String(localized: "Hosts"), detail: String(localized: "Last 30 days"))
            VStack(spacing: 0) {
                ForEach(Array(scope.included.enumerated()), id: \.element.id) { index, host in
                    if index > 0 { Divider().padding(.leading, 42) }
                    Button { scopeHostID = host.id } label: {
                        hostRow(name: host.name, symbol: "desktopcomputer", tint: .accentColor,
                            subtitle: String(localized: "\(AgentUsageStyle.share(metric.value(of: host.last30Days), of: total, locale: locale)) · \(AgentUsageStyle.tokens(host.last30Days.tokens.total, locale: locale)) tokens"),
                            value: AgentUsageStyle.value(host.last30Days, metric: metric, locale: locale))
                    }
                    .buttonStyle(.plain)
                }
                ForEach(scope.excluded) { host in
                    Divider().padding(.leading, 42)
                    hostRow(name: host.name, symbol: host.exclusion == .notConnected ? "wifi.slash" : "desktopcomputer",
                        tint: Color(uiColor: .systemGray3), subtitle: host.reason, value: nil)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .background(cardBackground)
        }
        .padding(.top, 26)
    }

    private func hostRow(name: String, symbol: String, tint: Color, subtitle: String, value: String?) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(tint, in: .rect(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.body)
                Text(subtitle).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer(minLength: 8)
            if let value {
                Text(value).font(.body.weight(.semibold)).monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(minHeight: 62)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func loadingHostsSection(_ scope: AgentUsageScope) -> some View {
        let excludedByID = Dictionary(uniqueKeysWithValues: scope.excluded.map { ($0.id, $0) })
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeader(String(localized: "Hosts"), detail: String(localized: "Last 30 days"))
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { Divider().padding(.leading, 42) }
                    if let excluded = excludedByID[entry.id] {
                        hostRow(name: excluded.name,
                            symbol: excluded.exclusion == .notConnected ? "wifi.slash" : "desktopcomputer",
                            tint: Color(uiColor: .systemGray3), subtitle: excluded.reason, value: nil)
                            .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 12) {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(width: 30, height: 30)
                                .background(Color.accentColor.opacity(0.4), in: .rect(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.name).font(.body)
                                Text(verbatim: "00% · 000M tokens")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .redacted(reason: .placeholder)
                                    .agentUsageShimmer()
                            }
                            Spacer(minLength: 8)
                            Text(verbatim: "US$0,000.00")
                                .font(.body.weight(.semibold))
                                .monospacedDigit()
                                .redacted(reason: .placeholder)
                                .agentUsageShimmer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 62)
                        .accessibilityHidden(true)
                    }
                }
            }
            .padding(.horizontal, 16)
            .background(cardBackground)
        }
        .padding(.top, 26)
    }

    // MARK: Programs

    private func programsSection(_ scope: AgentUsageScope) -> some View {
        let summaries = scope.programs.map { (program: $0, summary: range.summary(in: $0.totals)) }
        let total = summaries.reduce(0) { $0 + metric.value(of: $1.summary) }
        return VStack(alignment: .leading, spacing: 0) {
            sectionHeader(String(localized: "Programs"), detail: rangeName)
            VStack(alignment: .leading, spacing: 0) {
                GeometryReader { proxy in
                    HStack(spacing: 2) {
                        ForEach(summaries, id: \.program.id) { entry in
                            AgentUsageStyle.color(for: entry.program.program)
                                .frame(width: total > 0
                                    ? max((proxy.size.width - CGFloat(summaries.count - 1) * 2)
                                        * metric.value(of: entry.summary) / total, 0) : 0)
                        }
                    }
                }
                .frame(height: 6)
                .clipShape(.capsule)
                .accessibilityHidden(true)
                ForEach(Array(summaries.enumerated()), id: \.element.program.id) { index, entry in
                    if index > 0 { Divider().padding(.leading, 16) }
                    programRow(entry.program, summary: entry.summary, total: total)
                    accountRows(scope, program: entry.program, summary: entry.summary)
                }
            }
            .padding(.top, 16)
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
            .background(cardBackground)
        }
        .padding(.top, 26)
    }

    private var loadingProgramsSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(String(localized: "Programs"), detail: rangeName)
            VStack(alignment: .leading, spacing: 0) {
                Capsule()
                    .fill(Color.primary.opacity(0.1))
                    .frame(height: 6)
                    .overlay { AgentUsageShimmerSweep() }
                    .clipShape(.capsule)
                ForEach(0..<3, id: \.self) { index in
                    if index > 0 { Divider().padding(.leading, 16) }
                    loadingProgramRow
                }
            }
            .padding(.top, 16)
            .padding(.horizontal, 16)
            .padding(.bottom, 4)
            .background(cardBackground)
        }
        .padding(.top, 26)
        .accessibilityHidden(true)
    }

    private var loadingProgramRow: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Circle().fill(Color.primary.opacity(0.18))
                    .frame(width: 8, height: 8)
                Text(verbatim: "Claude Code")
                Spacer(minLength: 8)
                Text(verbatim: "US$0,000.00")
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            .font(isWide ? .title3 : .body)
            Text(verbatim: "00% of est. cost · 000M tokens")
                .font(isWide ? .subheadline : .footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.leading, 16)
        }
        .padding(.vertical, isWide ? 8 : 12)
        .redacted(reason: .placeholder)
        .agentUsageShimmer()
    }

    private func programRow(
        _ program: AgentUsageScope.Program, summary: AgentUsageReport.Summary, total: Double
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Circle().fill(AgentUsageStyle.color(for: program.program))
                    .frame(width: 8, height: 8)
                Text(program.displayName)
                Spacer(minLength: 8)
                Text(AgentUsageStyle.value(summary, metric: metric, locale: locale))
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            .font(isWide ? .title3 : .body)
            Text(programDetail(summary, total: total))
                .font(isWide ? .subheadline : .footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .padding(.leading, 16)
            if let unpriced = summary.unpricedTokens, unpriced > 0 {
                Text("Includes unpriced tokens (\(AgentUsageStyle.tokens(unpriced, locale: locale)))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 16)
            }
        }
        .padding(.vertical, isWide ? 8 : 12)
        .accessibilityElement(children: .combine)
    }

    /// "64% of est. cost · 211M tokens".
    private func programDetail(_ summary: AgentUsageReport.Summary, total: Double) -> String {
        let share = AgentUsageStyle.share(metric.value(of: summary), of: total, locale: locale)
        let tokens = AgentUsageStyle.tokens(summary.tokens.total, locale: locale)
        return metric == .cost
            ? String(localized: "\(share) of est. cost · \(tokens) tokens")
            : String(localized: "\(share) of tokens · \(tokens) tokens")
    }

    /// The program's readable Accounts for the range, when its Host has
    /// several; they add up to the program's figure.
    private func accountRows(
        _ scope: AgentUsageScope, program: AgentUsageScope.Program, summary: AgentUsageReport.Summary
    ) -> some View {
        let accounts = scope.accounts(of: program.program, range: range)
        return ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
            if index > 0 { Divider().padding(.leading, 16) }
            AgentUsageAccountRow(
                account: account, program: program, programSummary: summary, metric: metric, isWide: isWide)
        }
    }

    // MARK: Wide layout

    private func wideHero(_ scope: AgentUsageScope) -> some View {
        let summary = scope.total(range)
        return VStack(alignment: .leading, spacing: 2) {
            ZStack(alignment: .leading) {
                Text(verbatim: "0")
                    .font(.system(size: wideHeroFontSize, weight: .semibold))
                    .lineLimit(1)
                    .hidden()
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(metric == .cost
                        ? AgentUsageStyle.cost(summary.estimatedCostUSD, locale: locale)
                        : AgentUsageStyle.tokens(summary.tokens.total, locale: locale))
                        .font(.system(size: wideHeroFontSize, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    if metric == .tokens { Text("tokens").font(.title2) }
                }
            }
            Text("\(Self.metricPlace(metric, hostCount: scope.included.count)) · \(rangeName)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.top, 20)
        .accessibilityElement(children: .combine)
    }

    private func loadingWideHero(_ scope: AgentUsageScope) -> some View {
        let hostCount = max(scopedEntries.count - scope.excluded.count, 1)
        return VStack(alignment: .leading, spacing: 2) {
            ZStack(alignment: .leading) {
                Text(verbatim: "0")
                    .font(.system(size: wideHeroFontSize, weight: .semibold))
                    .lineLimit(1)
                    .hidden()
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: metric == .cost ? "US$0,000.00" : "00.0B")
                        .font(.system(size: wideHeroFontSize, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .redacted(reason: .placeholder)
                        .agentUsageShimmer()
                    if metric == .tokens {
                        Text("tokens")
                            .font(.title2)
                            .redacted(reason: .placeholder)
                            .agentUsageShimmer()
                    }
                }
            }
            Text("\(Self.metricPlace(metric, hostCount: hostCount)) · \(rangeName)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.top, 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading Usage…")
    }

    private var loadingProgramRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<3, id: \.self) { _ in
                loadingProgramRow
            }
        }
        .padding(.top, 14)
        .accessibilityHidden(true)
    }

    private var loadingWideChart: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(metric == .cost ? String(localized: "Daily estimated API cost") : String(localized: "Daily tokens"))
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(range == .today ? String(localized: "Last 7 days") : rangeName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            AgentUsageDailyChartPlaceholder(pinsSelection: true)
        }
        .padding(.top, 24)
    }

    private var loadingWideCalendar: some View {
        let today = AgentUsageLocalCalendar.todayString(calendar: calendar)
        let first = AgentUsageLocalCalendar.firstDayString(endingOn: today)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(dayText(first)) – \(dayText(today))")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(metric == .cost ? String(localized: "Estimated API cost per day") : String(localized: "Tokens per day"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            AgentUsageCalendar(
                values: [:], today: today, coveredFrom: nil, showsSelection: true,
                rangeStart: AgentUsageLocalCalendar.rangeStartString(endingOn: today, range: range),
                isLoading: true
            ) { _ in }
            .padding(16)
            .background(cardBackground)
        }
    }

    private func loadingWideBreakdown(_ scope: AgentUsageScope) -> some View {
        AgentUsageLoadingWideBreakdownSection(
            selection: breakdownSelection,
            activeCount: max(scopedEntries.count - scope.excluded.count, 0),
            rangeName: rangeName)
    }

    private func programRows(_ scope: AgentUsageScope) -> some View {
        let summaries = scope.programs.map { (program: $0, summary: range.summary(in: $0.totals)) }
        let total = summaries.reduce(0) { $0 + metric.value(of: $1.summary) }
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(summaries, id: \.program.id) { entry in
                programRow(entry.program, summary: entry.summary, total: total)
                accountRows(scope, program: entry.program, summary: entry.summary)
            }
        }
        .padding(.top, 14)
    }

    private func wideChart(_ scope: AgentUsageScope) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(metric == .cost ? String(localized: "Daily estimated API cost") : String(localized: "Daily tokens"))
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text(range == .today ? String(localized: "Last 7 days") : rangeName)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            AgentUsageDailyChart(
                scope: scope, metric: metric, dates: chartDates(scope), selection: $selectedDay,
                pinsSelection: true)
        }
        .padding(.top, 24)
    }

    private func wideCalendar(_ scope: AgentUsageScope) -> some View {
        let dates = scope.dates
        let today = dates.last ?? AgentUsageLocalCalendar.todayString(calendar: calendar)
        let first = dates.suffix(30).first ?? AgentUsageLocalCalendar.firstDayString(endingOn: today)
        let values = Dictionary(uniqueKeysWithValues: dates.map { ($0, metric.value(of: scope.day($0))) })
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("\(dayText(first)) – \(dayText(today))")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(metric == .cost ? String(localized: "Estimated API cost per day") : String(localized: "Tokens per day"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            AgentUsageCalendar(
                values: values, today: today,
                coveredFrom: scope.included.compactMap { $0.report.scan?.coveredFrom }.min(),
                selected: selectedDay, showsSelection: true,
                rangeStart: range == .last30Days ? nil : dates.suffix(range.dayCount).first
            ) { day in
                selectedDay = selectedDay == day ? nil : day
            }
            .padding(16)
            .background(cardBackground)
        }
    }

    private func wideBreakdown(_ scope: AgentUsageScope) -> some View {
        AgentUsageWideBreakdownSection(
            scope: scope, metric: metric, range: range, selectedDay: selectedDay,
            selection: breakdownSelection
        )
        .equatable()
    }

    private func breakdownSection(_ scope: AgentUsageScope) -> some View {
        AgentUsageCompactBreakdownSection(
            scope: scope, metric: metric, range: range, selection: breakdownSelection
        )
        .equatable()
        .padding(.top, 26)
    }

    private var loadingBreakdownSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionHeader(String(localized: "Breakdown"), detail: rangeName)
            AgentUsageBreakdownPicker(selection: breakdownSelection)
                .padding(.bottom, 10)
            AgentUsageBreakdownPlaceholder(rowCount: 4)
                .padding(.horizontal, 16)
                .background(cardBackground)
        }
        .padding(.top, 26)
    }

    // MARK: Notes

    private func footer(_ scope: AgentUsageScope) -> some View {
        VStack(alignment: .leading, spacing: isWide ? 2 : 6) {
            Text("Estimated API cost is based on recorded Token Usage, not your subscription bill.")
            // The hero and the calendar carry these on an iPhone.
            if isWide {
                if !scope.excluded.isEmpty { Text(notIncluded(scope)) }
                if let note = scope.dayNote { Text(note) }
            }
            Text(Self.coverage(hosts: scope.included.map { ($0.name, $0.report) }, locale: locale,
                calendar: calendar))
            if let note = uncountedChatProgramsNote(scope) {
                Text(note)
            }
            ForEach(scope.loading) { host in
                Text("\(host.name): Loading Usage…")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .padding(.top, 14)
    }

    private func uncountedChatProgramsNote(_ scope: AgentUsageScope) -> String? {
        let missing = scope.uncountedChatPrograms
        guard !missing.isEmpty else { return nil }
        let names = missing.map(\.chatName).formatted(.list(type: .and).locale(locale))
        return String(localized: "Not counted in Token Usage: \(names).")
    }

    private var loadingFooter: some View {
        VStack(alignment: .leading, spacing: isWide ? 2 : 6) {
            Text("Estimated API cost is based on recorded Token Usage, not your subscription bill.")
            Text(verbatim: "Recorded on this Host since 1 Jan 2026.")
                .redacted(reason: .placeholder)
                .agentUsageShimmer()
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .padding(.top, 14)
        .accessibilityHidden(true)
    }

    private func notIncluded(_ scope: AgentUsageScope) -> String {
        String(localized: "Not included: \(scope.excluded.map(\.name).formatted(.list(type: .and).locale(locale)))")
    }

    /// "Token Usage on this Host" or "Estimated API cost on these 2 Hosts".
    static func metricPlace(_ metric: AgentUsageMetric, hostCount: Int) -> String {
        switch metric {
        case .cost:
            hostCount == 1
                ? String(localized: "Estimated API cost on this Host")
                : String(localized: "Estimated API cost on these \(hostCount.formatted()) Hosts")
        case .tokens:
            hostCount == 1
                ? String(localized: "Token Usage on this Host")
                : String(localized: "Token Usage on these \(hostCount.formatted()) Hosts")
        }
    }

    /// What the scope's reports cover: since when, what each Host skipped,
    /// and the price table. The Hosts' time zones are the calendar's note.
    static func coverage(
        hosts: [(name: String, report: AgentUsageReport)], locale: Locale, calendar: Calendar
    ) -> String {
        let count = hosts.count
        var parts: [String] = []
        if let from = hosts.compactMap(\.report.scan?.coveredFrom).min() {
            let day = AgentUsageCalendarDay.text(from, locale: locale, calendar: calendar, includesYear: true)
            parts.append(count == 1
                ? String(localized: "Recorded on this Host since \(day).")
                : String(localized: "Recorded on these \(count.formatted()) Hosts since \(day)."))
        } else {
            parts.append(count == 1
                ? String(localized: "No Transcript coverage recorded on this Host yet.")
                : String(localized: "No Transcript coverage recorded on these \(count.formatted()) Hosts yet."))
        }
        for host in hosts {
            // Several Hosts name the one each note is about.
            func note(_ text: String) -> String {
                count == 1
                    ? text
                    : String(
                        localized: "Usage note about one Host", defaultValue: "\(host.name): \(text)",
                        comment: "A note about one of several Hosts: the Host's name, then the note")
            }
            let scan = host.report.scan
            if scan?.state == "partial" { parts.append(note(String(localized: "Token Usage is still being summarized."))) }
            if let skipped = scan?.skippedArchives, skipped > 0 {
                parts.append(note(skipped == 1
                    ? String(localized: "\(skipped.formatted()) compressed archive skipped.")
                    : String(localized: "\(skipped.formatted()) compressed archives skipped.")))
            }
            if let unreadable = scan?.unreadableFiles, unreadable > 0 {
                parts.append(note(unreadable == 1
                    ? String(localized: "\(unreadable.formatted()) Transcript or folder could not be read. It is retried on the next refresh.")
                    : String(localized: "\(unreadable.formatted()) Transcripts or folders could not be read. They are retried on the next refresh.")))
            }
        }
        let versions = Set(hosts.compactMap(\.report.pricingVersion))
        if !versions.isEmpty {
            parts.append(String(localized: "Price table: \(versions.sorted().joined(separator: ", "))."))
        }
        return parts.joinedAsSentences()
    }

    private func message(_ scope: AgentUsageScope) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if entries.isEmpty, usageConsole?.everyUsageHostIsOff == true {
                Text("Usage is off for every Host.")
                NavigationLink(value: AgentUsageSettingsRoute.usage) {
                    HStack(spacing: 4) {
                        Text("Usage Settings")
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    }
                }
                .foregroundStyle(.tint)
            } else if let entry = scopedEntries.first, scopedEntries.count == 1, entry.isConnected {
                AgentUsageContent(state: entry.store.state)
            } else {
                Text("No Host in this scope can report Usage right now.")
                ForEach(scope.excluded) { host in
                    Text("\(host.name) · \(host.reason)")
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(cardBackground)
        .padding(.top, 18)
    }

    /// One Host's suggested Account folders, under any failure.
    @ViewBuilder
    private var accountsNotice: some View {
        if scopedEntries.count == 1, let entry = scopedEntries.first, entry.isConnected,
            let title = AccountsListing.noticeTitle(
                state: entry.store.state, supportsAccounts: entry.store.supportsClaudeAccounts)
        {
            AccountsNotice(title: title) { accountsHostID = entry.id }
                .padding(.top, 14)
        }
    }

    private func failureBanner(_ host: AgentUsageScope.IncludedHost, isOnlyHost: Bool) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            AgentUsageRefreshFailureNote(
                message: isOnlyHost ? (host.refreshFailure ?? "") : "\(host.name): \(host.refreshFailure ?? "")",
                isRetrying: host.isRetryingRefresh)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground)
        .padding(.top, 14)
    }

    // MARK: Pieces

    private var cardBackground: some View {
        Color(uiColor: .secondarySystemGroupedBackground)
            .clipShape(.rect(cornerRadius: 24, style: .continuous))
    }

    private func sectionHeader(
        _ title: String, detail: String?, @ViewBuilder trailing: () -> some View = { EmptyView() }
    ) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).fontWeight(.semibold)
                + Text(detail.map { " · \($0)" } ?? "").foregroundStyle(.secondary)
            Spacer(minLength: 8)
            trailing()
        }
        .font(.subheadline)
        .lineLimit(1)
        .padding(.horizontal, 4)
        .padding(.bottom, 8)
        .accessibilityAddTraits(.isHeader)
    }

    private func dayText(_ day: String, includesYear: Bool = false) -> String {
        AgentUsageCalendarDay.text(day, locale: locale, calendar: calendar, includesYear: includesYear)
    }
}

/// The day a calendar tap opened, and the days its sheet can step through.
struct AgentUsageDaySelection: Identifiable, Equatable {
    var day: String
    let dates: [String]
    var id: String { "day" }
}

private struct AgentUsageTitleBar: ViewModifier {
    let usesInlineHeader: Bool
    let usesLargeTitle: Bool
    let subtitle: String?
    let isUnderBar: Bool

    func body(content: Content) -> some View {
        if usesInlineHeader {
            content
                .navigationTitle("Usage")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(removing: isUnderBar ? nil : .title)
                .modifier(AgentUsageNavigationSubtitle(text: isUnderBar ? subtitle : nil))
                .background(BarTitleFade(isShown: isUnderBar))
        } else if usesLargeTitle {
            content
                .navigationTitle("Usage")
                .navigationBarTitleDisplayMode(.large)
        } else {
            content
                .modifier(AgentUsageNavigationSubtitle(text: subtitle))
        }
    }
}

private struct AgentUsageNavigationSubtitle: ViewModifier {
    let text: String?

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.navigationSubtitle(text ?? "")
        } else {
            content
        }
    }
}

/// One readable Claude Code Account under its program in the Programs card:
/// its figure, its share of the program and a bar as long as that share.
struct AgentUsageAccountRow: View {
    let account: AgentUsageScope.AccountUsage
    let program: AgentUsageScope.Program
    /// The program's figures for the same range.
    let programSummary: AgentUsageReport.Summary
    let metric: AgentUsageMetric
    var isWide = false
    @Environment(\.locale) private var locale

    /// The bar's length at the whole program.
    private static let barWidth: CGFloat = 132

    var body: some View {
        let share = account.summary.map { Self.share($0, of: programSummary, metric: metric) } ?? 0
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(account.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if let summary = account.summary {
                    Text(AgentUsageStyle.value(summary, metric: metric, locale: locale))
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
            }
            .font(isWide ? .body : .subheadline)
            Text(Self.detail(account, programName: program.displayName, programSummary: programSummary,
                metric: metric, locale: locale))
                .font(isWide ? .footnote : .caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            AgentUsageStyle.color(for: program.program)
                .frame(width: max(Self.barWidth * share, 2), height: 2)
                .clipShape(.capsule)
                .padding(.top, 4)
                .accessibilityHidden(true)
        }
        .padding(.leading, 16)
        .padding(.vertical, isWide ? 6 : 9)
        .accessibilityElement(children: .combine)
    }

    /// The Account's part of its program in the metric, from 0 to 1.
    static func share(
        _ summary: AgentUsageReport.Summary, of program: AgentUsageReport.Summary, metric: AgentUsageMetric
    ) -> Double {
        let whole = metric.value(of: program)
        guard whole > 0 else { return 0 }
        return min(max(metric.value(of: summary) / whole, 0), 1)
    }

    /// "72% of Claude Code · 211M tokens", the other metric last.
    static func detail(
        _ account: AgentUsageScope.AccountUsage, programName: String, programSummary: AgentUsageReport.Summary,
        metric: AgentUsageMetric, locale: Locale
    ) -> String {
        guard let summary = account.summary else { return String(localized: "Token Usage could not be read.") }
        let share = AgentUsageStyle.share(metric.value(of: summary), of: metric.value(of: programSummary),
            locale: locale)
        let other = metric == .cost
            ? String(localized: "\(AgentUsageStyle.tokens(summary.tokens.total, locale: locale)) tokens")
            : AgentUsageStyle.cost(summary.estimatedCostUSD, locale: locale)
        return String(localized: "\(share) of \(programName) · \(other)")
    }
}

/// Two equal columns, aligned to the top.
private struct AgentUsageWideColumns<Leading: View, Trailing: View>: View {
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 30) {
            leading.frame(maxWidth: .infinity, alignment: .topLeading)
            trailing.frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }
}

@MainActor
@Observable
private final class AgentUsageBreakdownSelection {
    var kind = AgentUsageBreakdown.Kind.models
}

private struct AgentUsageBreakdownPicker: View {
    @Bindable var selection: AgentUsageBreakdownSelection

    var body: some View {
        Picker("Breakdown", selection: $selection.kind) {
            ForEach(AgentUsageBreakdown.Kind.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
    }
}

private struct AgentUsageCompactBreakdownSection: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scope == rhs.scope
            && lhs.metric == rhs.metric
            && lhs.range == rhs.range
            && lhs.selection === rhs.selection
    }

    let scope: AgentUsageScope
    let metric: AgentUsageMetric
    let range: AgentUsageRange
    let selection: AgentUsageBreakdownSelection
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        let kind = selection.kind
        let basePeriod = AgentUsagePeriod.range(range)
        let period = kind == .days ? basePeriod : scope.breakdownPeriod(for: basePeriod)
        let notes = kind == .days ? [] : scope.breakdownNotes(for: basePeriod)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Breakdown").fontWeight(.semibold)
                    + Text(verbatim: " · \(period.name(locale: locale, calendar: calendar))").foregroundStyle(.secondary)
                Spacer(minLength: 8)
            }
            .font(.subheadline)
            .lineLimit(1)
            .padding(.horizontal, 4)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
            AgentUsageBreakdownPicker(selection: selection)
                .padding(.bottom, 10)
            AgentUsageBreakdown(scope: scope, kind: kind, metric: metric, period: period, limit: 4)
                .equatable()
                .padding(.horizontal, 16)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground)
                        .clipShape(.rect(cornerRadius: 24, style: .continuous)))
            ForEach(notes, id: \.self) { note in
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.top, 7)
            }
        }
    }
}

private struct AgentUsageWideBreakdownSection: View, Equatable {
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.scope == rhs.scope
            && lhs.metric == rhs.metric
            && lhs.range == rhs.range
            && lhs.selectedDay == rhs.selectedDay
            && lhs.selection === rhs.selection
    }

    let scope: AgentUsageScope
    let metric: AgentUsageMetric
    let range: AgentUsageRange
    let selectedDay: String?
    let selection: AgentUsageBreakdownSelection

    var body: some View {
        let kind = selection.kind
        let basePeriod = selectedDay.map(AgentUsagePeriod.day) ?? .range(range)
        let period = kind == .days ? .range(range) : scope.breakdownPeriod(for: basePeriod)
        let notes = kind == .days ? [] : scope.breakdownNotes(for: basePeriod)
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("Breakdown")
                        .font(.title3.bold())
                        .fixedSize()
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    AgentUsageBreakdownPicker(selection: selection)
                        .fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Breakdown")
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    AgentUsageBreakdownPicker(selection: selection)
                }
            }
            AgentUsageBreakdownTable(scope: scope, kind: kind, metric: metric, period: period)
                .equatable()
                .padding(.horizontal, 16)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground)
                        .clipShape(.rect(cornerRadius: 24, style: .continuous)))
            ForEach(notes, id: \.self) { note in
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.top, 7)
            }
        }
    }
}

private struct AgentUsageLoadingWideBreakdownSection: View {
    let selection: AgentUsageBreakdownSelection
    let activeCount: Int
    let rangeName: String

    var body: some View {
        let kind = selection.kind
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text("Breakdown")
                        .font(.title3.bold())
                        .fixedSize()
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    AgentUsageBreakdownPicker(selection: selection)
                        .fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Breakdown")
                        .font(.title3.bold())
                        .accessibilityAddTraits(.isHeader)
                    AgentUsageBreakdownPicker(selection: selection)
                }
            }
            AgentUsageBreakdownTablePlaceholder(
                kind: kind,
                showsHost: kind == .directories && activeCount > 1,
                periodName: rangeName)
                .padding(.horizontal, 16)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground)
                        .clipShape(.rect(cornerRadius: 24, style: .continuous)))
        }
    }
}
