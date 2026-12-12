import SwiftUI
import HeelerExtensionCore

extension AgentUsageStyle {
    private static let claudeColor = Color(
        light: UIColor(red: 0.851, green: 0.467, blue: 0.341, alpha: 1),
        dark: UIColor(red: 0.878, green: 0.541, blue: 0.427, alpha: 1))
    private static let codexColor = Color(
        light: UIColor(red: 0.110, green: 0.110, blue: 0.118, alpha: 1),
        dark: UIColor(red: 0.949, green: 0.949, blue: 0.969, alpha: 1))
    private static let agyColor = Color(
        light: UIColor(red: 0.192, green: 0.525, blue: 1.000, alpha: 1),
        dark: UIColor(red: 0.302, green: 0.592, blue: 1.000, alpha: 1))
    private static let ompColor = Color(
        light: UIColor(red: 0.118, green: 0.596, blue: 0.431, alpha: 1),
        dark: UIColor(red: 0.220, green: 0.761, blue: 0.573, alpha: 1))
    private static let piColor = Color(
        light: UIColor(red: 0.459, green: 0.314, blue: 0.878, alpha: 1),
        dark: UIColor(red: 0.620, green: 0.494, blue: 0.969, alpha: 1))
    private static let fallbackColors: [Color] = [
        Color(
            light: UIColor(red: 0.824, green: 0.310, blue: 0.522, alpha: 1),
            dark: UIColor(red: 0.949, green: 0.443, blue: 0.651, alpha: 1)),
        Color(
            light: UIColor(red: 0.086, green: 0.569, blue: 0.655, alpha: 1),
            dark: UIColor(red: 0.239, green: 0.745, blue: 0.831, alpha: 1)),
        Color(
            light: UIColor(red: 0.765, green: 0.514, blue: 0.055, alpha: 1),
            dark: UIColor(red: 0.945, green: 0.710, blue: 0.224, alpha: 1)),
        Color(
            light: UIColor(red: 0.369, green: 0.561, blue: 0.165, alpha: 1),
            dark: UIColor(red: 0.541, green: 0.761, blue: 0.298, alpha: 1)),
        Color(
            light: UIColor(red: 0.678, green: 0.333, blue: 0.769, alpha: 1),
            dark: UIColor(red: 0.816, green: 0.506, blue: 0.902, alpha: 1)),
    ]

    static func color(for program: String) -> Color {
        switch program {
        case "claude": return claudeColor
        case "codex": return codexColor
        case "agy": return agyColor
        case "omp": return ompColor
        case "pi": return piColor
        default:
            var hash: UInt64 = 14_695_981_039_346_656_037
            for byte in program.utf8 {
                hash ^= UInt64(byte)
                hash &*= 1_099_511_628_211
            }
            return fallbackColors[Int(hash % UInt64(fallbackColors.count))]
        }
    }
}

extension Color {
    init(light: UIColor, dark: UIColor) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}
