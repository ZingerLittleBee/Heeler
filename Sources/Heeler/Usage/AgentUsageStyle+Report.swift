import SwiftUI
import HeelerExtensionCore
import HeelerCore

extension AgentUsageStyle {
    /// The token types a split bar shows, darkest last: a stable id, and the
    /// legend's name.
    @MainActor static let tokenTypes: [(
        id: String, title: String, keyPath: KeyPath<AgentUsageReport.Tokens, Int64>, color: Color
    )] = [
        ("input", String(localized: "Input"), \.input,
            Color(light: UIColor(white: 0.42, alpha: 1), dark: UIColor(white: 0.63, alpha: 1))),
        ("cacheRead", String(localized: "Cache read"), \.cacheRead,
            Color(light: UIColor(white: 0.71, alpha: 1), dark: UIColor(white: 0.36, alpha: 1))),
        ("cacheWrite", String(localized: "Cache write"), \.cacheWrite,
            Color(light: UIColor(white: 0.28, alpha: 1), dark: UIColor(white: 0.79, alpha: 1))),
        ("output", String(localized: "Output"), \.output,
            Color(light: UIColor(white: 0.12, alpha: 1), dark: UIColor(white: 0.95, alpha: 1))),
    ]
}

enum AgentUsageLocalCalendar {
    static func todayString(calendar: Calendar, now: Date = .now) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", parts.year ?? 2026, parts.month ?? 1, parts.day ?? 1)
    }

    static func firstDayString(endingOn today: String) -> String {
        guard let end = AgentUsageCalendarDay.date(today),
            let start = Calendar.gmt.date(byAdding: .day, value: -29, to: end)
        else { return today }
        return AgentUsageDailyChart.day(of: start)
    }

    static func rangeStartString(endingOn today: String, range: AgentUsageRange) -> String? {
        guard range != .last30Days,
            let end = AgentUsageCalendarDay.date(today),
            let start = Calendar.gmt.date(byAdding: .day, value: -(range.dayCount - 1), to: end)
        else { return nil }
        return AgentUsageDailyChart.day(of: start)
    }
}

struct AgentUsageShimmerSweep: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    var body: some View {
        if !reduceMotion {
            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: Color.primary.opacity(0.08), location: 0.5),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(width: width * 0.8)
                .offset(x: phase * width * 1.4)
                .onAppear {
                    phase = -1
                    withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                        phase = 1
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

private struct AgentUsageShimmerPulseModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    func body(content: Content) -> some View {
        if reduceMotion {
            content.opacity(0.68)
        } else {
            content
                .opacity(dimmed ? 0.45 : 0.92)
                .onAppear {
                    guard !dimmed else { return }
                    withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                        dimmed = true
                    }
                }
        }
    }
}

extension View {
    func agentUsageShimmer() -> some View {
        modifier(AgentUsageShimmerPulseModifier())
    }
}
