import Charts
import SwiftUI
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

/// The Usage tab's daily chart: programs stacked, the last one at the
/// bottom (Codex below Claude Code). Touch and hold to read a day; the
/// selection is the plugin's day text.
struct AgentUsageDailyChart: View {
    let scope: AgentUsageScope
    let metric: AgentUsageMetric
    /// The newest days shown; Today keeps a week for context.
    let dates: [String]
    @Binding var selection: String?
    /// An iPad's wide layout: a tap picks a day and keeps it, shared with
    /// the calendar, and the program rows beside the chart are its legend.
    var pinsSelection = false
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.colorScheme) private var colorScheme

    private struct Point: Identifiable {
        let program: String
        let name: String
        let date: Date
        /// Where this program's band starts: the programs below it.
        let start: Double
        let end: Double
        var id: String { "\(program)\(date.timeIntervalSince1970)" }
    }

    private var points: [Point] {
        let parsedDates: [(day: String, date: Date)] = dates.compactMap { day in
            AgentUsageCalendarDay.date(day).map { (day, $0) }
        }
        var base: [String: Double] = [:]
        base.reserveCapacity(parsedDates.count)
        return scope.programs.reversed().flatMap { program in
            parsedDates.map { entry in
                let value = program.dailyEntry(for: entry.day).map { metric.value(of: $0.summary) } ?? 0
                let start = base[entry.day] ?? 0
                base[entry.day] = start + value
                return Point(
                    program: program.program, name: program.displayName,
                    date: entry.date.addingTimeInterval(Self.halfDay), start: start, end: start + value)
            }
        }
    }

    /// Codex's near-black needs a lighter wash than Claude Code's orange.
    private func fillOpacity(_ program: String) -> Double {
        switch (program, colorScheme) {
        case ("codex", .dark): 0.10
        case ("codex", _): 0.07
        case (_, .dark): 0.20
        default: 0.15
        }
    }

    private var programNames: [String] { scope.programs.map(\.displayName) }
    private var programColors: [Color] { scope.programs.map { AgentUsageStyle.color(for: $0.program) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !pinsSelection { legend }
            chart
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .leading) {
                HStack(spacing: 6) {
                    Circle().frame(width: 8, height: 8)
                    Text(verbatim: "Claude Code")
                }
                .hidden()
                AgentUsageLegendFlowLayout(horizontalSpacing: 14, verticalSpacing: 5) {
                    legendPrograms
                }
            }
            legendHint
        }
        .font(.footnote)
        .lineLimit(1)
        .accessibilityHidden(true)
    }

    private var legendPrograms: some View {
        ForEach(scope.programs) { program in
            HStack(spacing: 6) {
                Circle().fill(AgentUsageStyle.color(for: program.program)).frame(width: 8, height: 8)
                Text(program.displayName)
            }
        }
    }

    private var legendHint: some View {
        Text("Hold to read a day").foregroundStyle(.secondary)
    }

    private var chart: some View {
        let points = self.points
        let axisTicks = self.axisDates.map { $0.addingTimeInterval(Self.halfDay) }
        let selectedDate = self.selectedDate
        let programNames = self.programNames
        let programColors = self.programColors
        return Chart {
            ForEach(points) { point in
                AreaMark(
                    x: .value("Day", point.date),
                    yStart: .value(metric.title, point.start),
                    yEnd: .value(metric.title, point.end))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(by: .value("Program", point.name))
                    .opacity(fillOpacity(point.program))
                LineMark(
                    x: .value("Day", point.date),
                    y: .value(metric.title, point.end))
                    .interpolationMethod(.monotone)
                    .foregroundStyle(by: .value("Program", point.name))
                    .lineStyle(StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                if let selectedDate, Calendar.gmt.isDate(selectedDate, inSameDayAs: point.date) {
                    PointMark(
                        x: .value("Day", point.date),
                        y: .value(metric.title, point.end))
                        .symbol {
                            Circle()
                                .strokeBorder(AgentUsageStyle.color(for: point.program), lineWidth: 2)
                                .background(Circle().fill(Color(uiColor: .secondarySystemGroupedBackground)))
                                .frame(width: 10, height: 10)
                        }
                }
            }
            if let selectedDate, let selection {
                RuleMark(x: .value("Day", selectedDate.addingTimeInterval(Self.halfDay)))
                    .foregroundStyle(Color.secondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(
                        position: pinsSelection ? .leading : .top, alignment: .top, spacing: pinsSelection ? 8 : 4,
                        overflowResolution: .init(x: .fit(to: .chart), y: pinsSelection ? .fit(to: .chart) : .disabled)
                    ) {
                        AgentUsageDayReadout(scope: scope, day: selection, showsTotal: pinsSelection)
                    }
            }
        }
        .chartForegroundStyleScale(domain: programNames, range: programColors)
        .chartXScale(domain: dayDomain)
        .chartLegend(.hidden)
        .modifier(AgentUsageChartSelection(selection: selectionBinding, pins: pinsSelection))
        .chartXAxis {
            AxisMarks(values: Array(axisTicks.prefix(1))) { value in
                axisLabel(value, anchor: .topLeading)
            }
            AxisMarks(preset: .aligned, values: Array(axisTicks.dropFirst().dropLast())) { value in
                axisLabel(value, anchor: nil)
            }
            AxisMarks(values: Array(axisTicks.dropFirst().suffix(1))) { value in
                axisLabel(value, anchor: .topTrailing)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text(axisValue(number)) }
                }
            }
        }
        .frame(height: pinsSelection ? 230 : 150)
        .accessibilityLabel(metric == .cost ? String(localized: "Daily estimated API cost") : String(localized: "Daily tokens"))
    }

    private var selectedDate: Date? { selection.flatMap(AgentUsageCalendarDay.date) }

    private var selectionBinding: Binding<Date?> {
        Binding(
            get: { selectedDate },
            set: { date in selection = date.map(Self.day(of:)) })
    }

    /// Four labels, the newest always named.
    private var axisDates: [Date] {
        let all = dates.compactMap(AgentUsageCalendarDay.date)
        guard all.count > 4 else { return all }
        let step = max((all.count - 1) / 3, 1)
        return stride(from: all.count - 1, through: 0, by: -step).map { all[$0] }.reversed()
    }

    private func axisText(_ date: Date) -> String {
        AgentUsageCalendarDay.text(Self.day(of: date), locale: locale, calendar: calendar,
            includesYear: false)
    }

    private func axisLabel(_ value: AxisValue, anchor: UnitPoint?) -> some AxisMark {
        AxisValueLabel(anchor: anchor) {
            if let date = value.as(Date.self) { Text(axisText(date)) }
        }
    }

    private static let halfDay: TimeInterval = 12 * 60 * 60

    private var dayDomain: ClosedRange<Date> {
        let first = dates.first.flatMap(AgentUsageCalendarDay.date) ?? .now
        let last = dates.last.flatMap(AgentUsageCalendarDay.date) ?? first
        return first...max(last, first).addingTimeInterval(2 * Self.halfDay)
    }

    private func axisValue(_ value: Double) -> String {
        switch metric {
        case .cost:
            // Cents only for ticks between whole dollars, so $0.50 is not
            // shown as $0.
            value.formatted(AgentUsageStyle.usd(locale: locale)
                .precision(.fractionLength(value.rounded() == value ? 0 : 2)))
        case .tokens:
            value.formatted(.number.notation(.compactName).locale(locale))
        }
    }

    nonisolated static func day(of date: Date) -> String {
        let parts = Calendar.gmt.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

struct AgentUsageDailyChartPlaceholder: View {
    var pinsSelection = false

    private static let sampleHeights: [CGFloat] = [
        0.18, 0.34, 0.28, 0.22, 0.42, 0.25, 0.31, 0.20, 0.48, 0.36, 0.24, 0.29,
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !pinsSelection {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 14) {
                        legendItem("Claude Code")
                        legendItem("Codex")
                        legendItem("Antigravity")
                    }
                    .redacted(reason: .placeholder)
                    .agentUsageShimmer()
                    Text("Hold to read a day")
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
                .lineLimit(1)
            }
            plotPlaceholder
                .frame(height: pinsSelection ? 230 : 150)
        }
        .accessibilityHidden(true)
    }

    private func legendItem(_ name: String) -> some View {
        HStack(spacing: 6) {
            Circle().fill(Color.primary.opacity(0.18)).frame(width: 8, height: 8)
            Text(verbatim: name)
        }
    }

    private var plotPlaceholder: some View {
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                GeometryReader { proxy in
                    ZStack(alignment: .bottom) {
                        VStack(spacing: 0) {
                            gridLine
                            Spacer()
                            gridLine
                            Spacer()
                            gridLine
                        }
                        bars(height: proxy.size.height)
                            .overlay { AgentUsageShimmerSweep() }
                            .mask { bars(height: proxy.size.height) }
                    }
                }
                VStack(alignment: .trailing, spacing: 0) {
                    Text(verbatim: "US$0,000")
                    Spacer()
                    Text(verbatim: "US$0,000")
                    Spacer()
                    Text(verbatim: "US$0")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .redacted(reason: .placeholder)
                .agentUsageShimmer()
            }
            HStack {
                Text(verbatim: "00 Nov")
                Spacer()
                Text(verbatim: "00 Nov")
                Spacer()
                Text(verbatim: "00 Nov")
                Spacer()
                Text(verbatim: "00 Dec")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.trailing, 54)
            .redacted(reason: .placeholder)
            .agentUsageShimmer()
        }
    }

    private func bars(height: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: 6) {
            ForEach(Array(Self.sampleHeights.enumerated()), id: \.offset) { _, ratio in
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(0.09))
                    .frame(height: max(height * ratio, 8))
            }
        }
        .padding(.horizontal, 4)
    }

    private var gridLine: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
    }
}

/// Touch and hold to read a day, or, pinned, tap a day to keep it and tap
/// it again to let it go.
private struct AgentUsageChartSelection: ViewModifier {
    @Binding var selection: Date?
    let pins: Bool

    func body(content: Content) -> some View {
        if pins {
            content.chartOverlay { proxy in
                GeometryReader { geometry in
                    Rectangle().fill(.clear).contentShape(.rect)
                        .onTapGesture { location in
                            guard let plot = proxy.plotFrame else { return }
                            let x = location.x - geometry[plot].origin.x
                            guard let date: Date = proxy.value(atX: x) else { return }
                            let day = Calendar.gmt.startOfDay(for: date)
                            selection = selection.map { Calendar.gmt.isDate($0, inSameDayAs: day) } == true
                                ? nil : day
                        }
                }
            }
        } else {
            content.chartXSelection(value: $selection)
        }
    }
}

/// One day's figures while the chart is held: each program, then each Host.
struct AgentUsageDayReadout: View {
    let scope: AgentUsageScope
    let day: String
    /// A pinned day is read beside the period's total, so it adds its own.
    var showsTotal = false
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(AgentUsageCalendarDay.text(day, locale: locale, calendar: calendar, includesYear: false,
                    includesWeekday: true))
                    .font(.footnote.weight(.semibold))
                Spacer(minLength: 8)
                Text("Est. cost").fixedSize().frame(minWidth: 52, alignment: .trailing)
                Text("Tokens").frame(width: 44, alignment: .trailing)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            ForEach(scope.programs) { program in
                row(program.displayName,
                    summary: program.dailyEntry(for: day)?.summary) {
                    Circle().fill(AgentUsageStyle.color(for: program.program)).frame(width: 7, height: 7)
                }
            }
            if showsTotal {
                Divider().padding(.vertical, 2)
                row(String(localized: "Total"), summary: scope.day(day)) { EmptyView() }
                    .fontWeight(.semibold)
            }
            if scope.included.count > 1 {
                Divider().padding(.vertical, 2)
                ForEach(scope.included) { host in
                    row(host.name, summary: AgentUsageScope.sum(host.programs.compactMap { program in
                        program.okTotals == nil ? nil
                            : program.tokenUsage.daily?.first { $0.date == day }?.summary
                    })) {
                        Image(systemName: "desktopcomputer").font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 256)
        // A material renders as a dark slab inside a chart annotation.
        .background(Color(uiColor: .secondarySystemGroupedBackground),
            in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
    }

    private func row(
        _ name: String, summary: AgentUsageReport.Summary?, @ViewBuilder mark: () -> some View
    ) -> some View {
        HStack(spacing: 6) {
            mark().frame(width: 10)
            Text(name).lineLimit(1).layoutPriority(1)
            Spacer(minLength: 4)
            Text(summary.map { AgentUsageStyle.cost($0.estimatedCostUSD, locale: locale) } ?? "–")
                .fontWeight(.semibold)
                .fixedSize()
                .frame(minWidth: 52, alignment: .trailing)
            Text(summary.map { AgentUsageStyle.tokens($0.tokens.total, locale: locale) } ?? "–")
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
        .font(.caption.monospacedDigit())
        .accessibilityElement(children: .combine)
    }
}

/// The last 30 days as a month grid from the locale's first weekday,
/// tinted by each day's figure. Days before the earliest coverage are
/// hatched; tapping a day selects it.
struct AgentUsageCalendar: View, Equatable {
    let values: [String: Double]
    let today: String
    let coveredFrom: String?
    var selected: String? = nil
    var showsSelection = false
    var rangeStart: String? = nil
    var isLoading = false
    let select: (String) -> Void
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.colorScheme) private var colorScheme

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.values == rhs.values
            && lhs.today == rhs.today
            && lhs.coveredFrom == rhs.coveredFrom
            && lhs.selected == rhs.selected
            && lhs.showsSelection == rhs.showsSelection
            && lhs.rangeStart == rhs.rangeStart
            && lhs.isLoading == rhs.isLoading
    }

    private struct Cell: Identifiable {
        let day: String
        let number: String
        let level: Int?
        let isToday: Bool
        let isFuture: Bool
        let isUncovered: Bool
        let isSelected: Bool
        let isOutsideRange: Bool
        var id: String { day }
    }

    var body: some View {
        let cells = self.cells
        VStack(alignment: .leading, spacing: 12) {
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                        Text(symbol)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity)
                    }
                }
                ForEach(0..<(cells.count / 7), id: \.self) { row in
                    GridRow {
                        ForEach(cells[(row * 7)..<(row * 7 + 7)]) { cell in
                            cellView(cell)
                        }
                    }
                }
            }
            .overlay {
                if isLoading {
                    AgentUsageShimmerSweep()
                }
            }
            .clipped()
            legend(showsUncovered: cells.contains(where: \.isUncovered))
        }
    }

    @ViewBuilder
    private func cellView(_ cell: Cell) -> some View {
        if isLoading {
            Text(cell.number)
                .font(.footnote.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundStyle(Color(uiColor: .tertiaryLabel))
                .opacity(cell.isFuture || cell.isUncovered ? 0.5 : 0)
                .frame(maxWidth: .infinity, minHeight: 40)
                .background {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(cell.isUncovered || cell.isFuture ? Color.clear : Color.primary.opacity(0.08))
                        .overlay {
                            if cell.isUncovered { Hatch().clipShape(.rect(cornerRadius: 8, style: .continuous)) }
                        }
                }
                .overlay {
                    if cell.isToday {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 2)
                    }
                }
                .opacity(cell.isOutsideRange ? 0.35 : 1)
                .accessibilityHidden(true)
        } else {
            let fill = cell.level.map(Self.ramp) ?? .clear
            let isDark = (cell.level ?? 0) >= 3
            Button {
                select(cell.day)
            } label: {
                Text(cell.number)
                    .font(.footnote.monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(isDark ? Color(uiColor: .systemBackground)
                        : cell.isFuture || cell.isUncovered ? Color(uiColor: .tertiaryLabel) : .primary)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(cell.isUncovered ? Color.clear : fill)
                            .overlay {
                                if cell.isUncovered { Hatch().clipShape(.rect(cornerRadius: 8, style: .continuous)) }
                            }
                    }
                    .overlay {
                        if cell.isSelected {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary, lineWidth: 2)
                        } else if cell.isToday {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                        }
                    }
                    .opacity(cell.isOutsideRange ? 0.35 : 1)
            }
            .buttonStyle(.plain)
            .disabled(cell.isFuture || cell.isUncovered)
            .accessibilityLabel(AgentUsageCalendarDay.text(cell.day, locale: locale, calendar: calendar,
                includesYear: false))
            .accessibilityAddTraits(cell.isSelected ? .isSelected : [])
        }
    }

    private func legend(showsUncovered: Bool) -> some View {
        HStack(spacing: 4) {
            Text("Less")
            ForEach(0..<5) { level in
                RoundedRectangle(cornerRadius: 2.5).fill(Self.ramp(level)).frame(width: 10, height: 10)
            }
            Text("More")
            Spacer(minLength: 8)
            RoundedRectangle(cornerRadius: 2.5).strokeBorder(Color.accentColor, lineWidth: 1.5)
                .frame(width: 10, height: 10)
            Text("Today")
            if showsSelection {
                RoundedRectangle(cornerRadius: 2.5).strokeBorder(Color.primary, lineWidth: 1.5)
                    .frame(width: 10, height: 10)
                    .padding(.leading, 6)
                Text("Selected")
            }
            if showsUncovered {
                Hatch().frame(width: 10, height: 10).clipShape(.rect(cornerRadius: 2.5))
                    .padding(.leading, 6)
                Text("Not recorded")
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityHidden(true)
    }

    /// A neutral ramp from barely there to near black (near white in dark).
    static func ramp(_ level: Int) -> Color {
        let opacities = [0.06, 0.16, 0.30, 0.55, 0.85]
        return Color.primary.opacity(opacities[min(max(level, 0), 4)])
    }

    /// The locale's first weekday, 1 for Sunday.
    private var firstWeekday: Int { calendar.firstWeekday }

    private var weekdaySymbols: [String] {
        var calendar = calendar
        calendar.locale = locale
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let first = firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }

    private var cells: [Cell] {
        guard let end = AgentUsageCalendarDay.date(today),
            let start = Calendar.gmt.date(byAdding: .day, value: -29, to: end)
        else { return [] }
        // The first weekday of the first week through the last day of the last.
        let leading = (Calendar.gmt.component(.weekday, from: start) - firstWeekday + 7) % 7
        let trailing = 6 - (Calendar.gmt.component(.weekday, from: end) - firstWeekday + 7) % 7
        let first = Calendar.gmt.date(byAdding: .day, value: -leading, to: start) ?? start
        let count = leading + 30 + trailing
        let maximum = values.values.max() ?? 0
        let covered = coveredFrom.flatMap(AgentUsageCalendarDay.date)
        let rangeStart = rangeStart.flatMap(AgentUsageCalendarDay.date)
        return (0..<count).compactMap { offset in
            guard let date = Calendar.gmt.date(byAdding: .day, value: offset, to: first) else { return nil }
            let day = AgentUsageDailyChart.day(of: date)
            let dayOfMonth = Calendar.gmt.component(.day, from: date)
            let number = dayOfMonth == 1 || offset == leading
                ? AgentUsageCalendarDay.text(day, locale: locale, calendar: calendar, includesYear: false)
                : dayOfMonth.formatted()
            let value = values[day] ?? 0
            let level = maximum > 0 ? Int((value / maximum * 4).rounded(.up)) : 0
            return Cell(
                day: day, number: number, level: level, isToday: day == today, isFuture: date > end,
                isUncovered: date < start || covered.map { date < $0 } == true,
                isSelected: day == selected,
                isOutsideRange: rangeStart.map { date < $0 } == true)
        }
    }
}

/// Diagonal hairlines for days nothing was recorded on.
private struct Hatch: View {
    var body: some View {
        Canvas { context, size in
            var path = Path()
            var x = -size.height
            while x < size.width {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 4
            }
            context.stroke(path, with: .color(.secondary.opacity(0.45)), lineWidth: 1)
        }
        .accessibilityHidden(true)
    }
}

/// A token-type split, as one thin bar.
struct AgentUsageTokenSplit: View {
    let tokens: AgentUsageReport.Tokens

    var body: some View {
        GeometryReader { proxy in
            let total = max(Double(AgentUsageStyle.tokenTypes.reduce(Int64(0)) { $0 + tokens[keyPath: $1.keyPath] }), 1)
            let gaps = CGFloat(AgentUsageStyle.tokenTypes.count - 1) * 1.5
            HStack(spacing: 1.5) {
                ForEach(AgentUsageStyle.tokenTypes, id: \.id) { type in
                    type.color.frame(width: max((proxy.size.width - gaps)
                        * Double(tokens[keyPath: type.keyPath]) / total, 0))
                }
            }
        }
        .frame(height: 8)
        .clipShape(.rect(cornerRadius: 2))
        .accessibilityHidden(true)
    }
}

struct AgentUsageTokenLegend: View {
    var body: some View {
        HStack(spacing: 12) {
            ForEach(AgentUsageStyle.tokenTypes, id: \.id) { type in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2.5).fill(type.color).frame(width: 10, height: 10)
                    Text(type.title)
                }
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .accessibilityHidden(true)
    }
}

extension Calendar {
    static let gmt: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()
}

private struct AgentUsageLegendFlowLayout: Layout {
    let horizontalSpacing: CGFloat
    let verticalSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var lineWidth: CGFloat = 0
        var lineHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if lineWidth > 0 && lineWidth + horizontalSpacing + size.width > maxWidth {
                totalWidth = max(totalWidth, lineWidth)
                totalHeight += lineHeight + verticalSpacing
                lineWidth = size.width
                lineHeight = size.height
            } else {
                lineWidth = lineWidth > 0 ? lineWidth + horizontalSpacing + size.width : size.width
                lineHeight = max(lineHeight, size.height)
            }
        }
        totalWidth = max(totalWidth, lineWidth)
        totalHeight += lineHeight
        return CGSize(width: totalWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + verticalSpacing
                lineHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + horizontalSpacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}
