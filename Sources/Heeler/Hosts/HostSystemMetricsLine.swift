import SwiftUI
import HeelerCore

struct HostSystemMetricsLine: View {
    let metrics: HostSystemMetrics

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var cpu: MetricFigure? {
        guard let usage = metrics.cpu else { return nil }
        return MetricFigure(symbol: "cpu", usage: usage) { percent in
            String(localized: "CPU \(percent)", comment: "VoiceOver, Hosts list: a Host's CPU usage, as a percentage such as 42%")
        }
    }

    private var memory: MetricFigure? {
        guard let usage = metrics.memory else { return nil }
        return MetricFigure(symbol: "memorychip", usage: usage) { percent in
            String(localized: "Memory \(percent)", comment: "VoiceOver, Hosts list: a Host's memory usage, as a percentage such as 61%")
        }
    }

    private var disk: MetricFigure? {
        guard let usage = metrics.disk else { return nil }
        return MetricFigure(symbol: "internaldrive", usage: usage) { percent in
            String(localized: "Disk \(percent)", comment: "VoiceOver, Hosts list: a Host's disk usage, as a percentage such as 78%")
        }
    }

    var body: some View {
        let cpu = cpu
        let memory = memory
        let disk = disk
        ChipWrap(spacing: 10, lineSpacing: 2) {
            if let cpu { item(cpu) }
            if let memory { item(memory) }
            if let disk { item(disk) }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: metrics)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([cpu, memory, disk].compactMap { $0 }.map(\.spoken).joinedAsPhrases())
    }

    private func item(_ figure: MetricFigure) -> some View {
        HStack(spacing: 3) {
            Image(systemName: figure.symbol)
                .font(.system(size: 10, weight: .medium))
            Text(figure.percent)
                .font(.caption2.weight(figure.level == .normal ? .regular : .semibold))
                .monospacedDigit()
                .contentTransition(.numericText(value: figure.fraction))
        }
        .foregroundStyle(figure.level.ink)
    }
}

private struct MetricFigure {
    enum Level {
        case normal, high, critical

        var ink: Color {
            switch self {
            case .normal: Color.secondary
            case .high: HostStatusInk.warning
            case .critical: HostStatusInk.unavailable
            }
        }
    }

    let symbol: String
    let fraction: Double
    let percent: String
    let level: Level
    let spoken: String

    init(symbol: String, usage: Double, phrase: (String) -> String) {
        let fraction = (min(max(usage, 0), 1) * 100).rounded() / 100
        let percent = fraction.formatted(.percent.precision(.fractionLength(0)))
        self.symbol = symbol
        self.fraction = fraction
        self.percent = percent
        level = fraction >= 0.9 ? .critical : fraction >= 0.8 ? .high : .normal
        spoken = phrase(percent)
    }
}
