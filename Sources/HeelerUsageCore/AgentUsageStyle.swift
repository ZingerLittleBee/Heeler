import SwiftUI
import HeelerCore

extension AgentUsageStyle {
    static func color(for program: String) -> Color {
        switch program {
        case "claude":
            Color(light: UIColor(red: 0.851, green: 0.467, blue: 0.341, alpha: 1),
                dark: UIColor(red: 0.878, green: 0.541, blue: 0.427, alpha: 1))
        case "codex":
            Color(light: UIColor(red: 0.110, green: 0.110, blue: 0.118, alpha: 1),
                dark: UIColor(red: 0.949, green: 0.949, blue: 0.969, alpha: 1))
        case "agy":
            Color(light: UIColor(red: 0.192, green: 0.525, blue: 1.000, alpha: 1),
                dark: UIColor(red: 0.302, green: 0.592, blue: 1.000, alpha: 1))
        default:
            Color(uiColor: .systemGray)
        }
    }
}

extension Color {
    init(light: UIColor, dark: UIColor) {
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}
