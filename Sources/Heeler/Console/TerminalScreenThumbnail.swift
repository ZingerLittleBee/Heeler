import SwiftUI
import Synchronization
import UIKit
import HeelerCore

struct TerminalScreenColors: Equatable, Hashable, Sendable {
    let background: Color
    let foreground: Color
    private let ansi: [Int: Color]

    init(background: Color, foreground: Color, ansi: [Int: Color] = [:]) {
        self.background = background
        self.foreground = foreground
        self.ansi = ansi
    }

    func color(_ color: ScreenColor) -> Color {
        switch color {
        case .rgb(let red, let green, let blue):
            Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
        case .indexed(let index):
            ansi[Int(index)] ?? Self.xterm(Int(index))
        }
    }

    static func xterm(_ index: Int) -> Color {
        switch index {
        case 0..<16:
            let value = standard[index]
            return Color(
                red: Double(value >> 16 & 0xFF) / 255,
                green: Double(value >> 8 & 0xFF) / 255,
                blue: Double(value & 0xFF) / 255)
        case 16..<232:
            let cube = index - 16
            let levels: [Double] = [0, 95, 135, 175, 215, 255]
            return Color(
                red: levels[cube / 36] / 255, green: levels[cube / 6 % 6] / 255, blue: levels[cube % 6] / 255)
        default:
            let level = Double(8 + 10 * (min(index, 255) - 232)) / 255
            return Color(red: level, green: level, blue: level)
        }
    }

    private static let standard: [UInt32] = [
        0x000000, 0xCD0000, 0x00CD00, 0xCDCD00, 0x0000EE, 0xCD00CD, 0x00CDCD, 0xE5E5E5,
        0x7F7F7F, 0xFF0000, 0x00FF00, 0xFFFF00, 0x5C5CFF, 0xFF00FF, 0x00FFFF, 0xFFFFFF,
    ]
}

private final class TerminalScreenColorsCache: Sendable {
    struct Key: Hashable, Sendable {
        let option: TerminalThemeOption
        let isDark: Bool
    }

    static let shared = TerminalScreenColorsCache()
    private let storage = Mutex<[Key: TerminalScreenColors]>([:])

    func colors(for option: TerminalThemeOption, colorScheme: ColorScheme) -> TerminalScreenColors {
        let isDark = colorScheme == .dark
        let key = Key(option: option, isDark: isDark)
        if let cached = storage.withLock({ $0[key] }) {
            return cached
        }
        let themePalette = option.palette(for: colorScheme)
        let definition = TerminalThemeOption.definition(named: option.catalogName(isDark: isDark))
        var ansi: [Int: Color] = [:]
        ansi.reserveCapacity(16)
        for index in 0..<16 {
            if let hex = definition?.palette[index], let color = Color(hex: hex) {
                ansi[index] = color
            }
        }
        let built = TerminalScreenColors(
            background: themePalette.background, foreground: themePalette.foreground, ansi: ansi)
        storage.withLock { $0[key] = built }
        return built
    }
}

extension TerminalThemeOption {
    func screenColors(for colorScheme: ColorScheme) -> TerminalScreenColors {
        TerminalScreenColorsCache.shared.colors(for: self, colorScheme: colorScheme)
    }
}

struct TerminalScreenThumbnail: View {
    let screen: ANSIScreen
    let colors: TerminalScreenColors
    var zoomsToFill = false

    static let fontSize: CGFloat = 10
    private static let font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
    static let cellWidth: CGFloat = ("0" as NSString).size(withAttributes: [.font: font]).width
    private static let lineHeight: CGFloat = font.lineHeight
    private static let inset: CGFloat = 8
    private static let minimumColumns = 64
    private static let maximumZoom: CGFloat = 0.6

    var body: some View {
        let columns = CGFloat(max(screen.reportedColumns ?? screen.columns, Self.minimumColumns))
        let naturalWidth = columns * Self.cellWidth
        let zoomLimit = zoomsToFill ? Self.maximumZoom : 0
        GeometryReader { proxy in
            let width = max(proxy.size.width - 2 * Self.inset, 0)
            let height = max(proxy.size.height - 2 * Self.inset, 0)
            let fit = width / naturalWidth
            Text(Self.text(for: screen, colors: colors, fitting: Self.fittingRows(height: height, scale: fit)))
                .font(.system(size: Self.fontSize, design: .monospaced))
                .foregroundStyle(colors.foreground)
                .lineLimit(nil)
                .fixedSize()
                .frame(width: naturalWidth, alignment: .leading)
                .visualEffect { content, text in
                    content.scaleEffect(
                        Self.scale(fit: fit, textHeight: text.size.height, height: height, zoomLimit: zoomLimit),
                        anchor: .topLeading)
                }
                .frame(width: width, height: height, alignment: .topLeading)
                .padding(Self.inset)
        }
        .background(colors.background)
        .clipped()
        .accessibilityHidden(true)
    }

    nonisolated static func scale(
        fit: CGFloat, textHeight: CGFloat, height: CGFloat, zoomLimit: CGFloat
    ) -> CGFloat {
        guard textHeight > 0 else { return fit }
        return max(fit, min(height / textHeight, zoomLimit))
    }

    static func fittingRows(height: CGFloat, scale: CGFloat) -> Int {
        guard scale > 0 else { return 0 }
        let rows = height / scale / lineHeight
        guard rows.isFinite, rows >= 1 else { return 0 }
        return Int(min(rows, 400))
    }

    static func shownRows(_ rows: [ScreenRow], fitting: Int) -> ArraySlice<ScreenRow> {
        guard fitting > 0, let last = rows.lastIndex(where: { !$0.text.allSatisfy(\.isWhitespace) }) else {
            return []
        }
        return rows[max(rows.startIndex, last - fitting + 1)...last]
    }

    static func text(for screen: ANSIScreen, colors: TerminalScreenColors, fitting: Int) -> AttributedString {
        ThumbnailTextCache.text(for: screen, colors: colors, fitting: fitting)
    }

    fileprivate static func buildText(
        for rows: [ScreenRow], colors: TerminalScreenColors
    ) -> AttributedString {
        var text = AttributedString()
        for (offset, row) in rows.enumerated() {
            if offset > 0 { text.append(AttributedString("\n")) }
            var column = 0
            for run in row.runs {
                if run.column > column {
                    text.append(AttributedString(String(repeating: " ", count: run.column - column)))
                }
                text.append(piece(run, colors: colors))
                column = run.endColumn
            }
        }
        return text
    }

    private static func piece(_ run: ScreenRun, colors: TerminalScreenColors) -> AttributedString {
        var piece = AttributedString(run.text)
        let style = run.style
        var foreground = style.foreground.map(colors.color) ?? colors.foreground
        var background = style.background.map(colors.color)
        if style.isReverse {
            let swapped = background ?? colors.background
            background = foreground
            foreground = swapped
        }
        piece.foregroundColor = style.isDim ? foreground.opacity(0.6) : foreground
        if let background {
            piece.backgroundColor = background
        }
        if style.isBold {
            piece.font = .system(size: fontSize, weight: .bold, design: .monospaced)
        }
        return piece
    }
}

@MainActor
private enum ThumbnailTextCache {
    struct Key: Hashable {
        let rows: [ScreenRow]
        let colors: TerminalScreenColors
        let fitting: Int
    }

    private static var entries: [Key: AttributedString] = [:]
    private static var order: [Key] = []
    private static let limit = 64

    static func text(
        for screen: ANSIScreen, colors: TerminalScreenColors, fitting: Int
    ) -> AttributedString {
        let shown = Array(TerminalScreenThumbnail.shownRows(screen.rows, fitting: fitting))
        let key = Key(rows: shown, colors: colors, fitting: fitting)
        if let cached = entries[key] {
            return cached
        }
        let built = TerminalScreenThumbnail.buildText(for: shown, colors: colors)
        if entries.count >= limit, let oldest = order.first {
            order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
        entries[key] = built
        order.append(key)
        return built
    }
}
