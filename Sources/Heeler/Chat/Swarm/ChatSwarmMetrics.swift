import SwiftUI
import UIKit

enum ChatSwarmMetrics {
    static let edge: CGFloat = 18
    static let sideReach = ChatSwarmPanelLayout.sideMargin
    static let layerEdge = edge + sideReach
    static let iconColumn: CGFloat = 16
    static let iconGap: CGFloat = 10
    static let headerHeight: CGFloat = 44

    static let columnsWidth: CGFloat = 700
    static let listColumnWidth: CGFloat = 340 + sideReach * 2
    static let detailMaximumWidth: CGFloat = 646 + sideReach * 2
    static let listMaximumWidth = ChatTimelineMetrics.maximumContentWidth + sideReach * 2
    static let listBottomInset: CGFloat = 12
    static let fadeHeight: CGFloat = 16
    static let footerHeight: CGFloat = 42
    static let chevronWidth: CGFloat = 12
    static let pinningHeight: CGFloat = 200

    static func scaledIconColumn(at size: DynamicTypeSize) -> CGFloat {
        scaledColumns[size] ?? iconColumn
    }

    static func textEdge(at size: DynamicTypeSize) -> CGFloat {
        layerEdge + scaledIconColumn(at: size) + iconGap
    }

    static func hang(at size: DynamicTypeSize) -> ChatMarkdownHang {
        let center = iconGap + scaledIconColumn(at: size) / 2
        return ChatMarkdownHang(bulletCenter: center, numberTrailing: iconGap - 4, depthStep: center)
    }

    static let messageHang = ChatMarkdownHang(bulletCenter: 9.5, numberTrailing: 4, textIndent: 12)

    static func lineCenter(of style: UIFont.TextStyle, at size: DynamicTypeSize) -> CGFloat {
        font(style, at: size).capHeight / 2
    }

    static func font(_ style: UIFont.TextStyle, at size: DynamicTypeSize) -> UIFont {
        UIFont.preferredFont(forTextStyle: style, compatibleWith: traits(at: size))
    }

    private static func traits(at size: DynamicTypeSize) -> UITraitCollection {
        UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
    }

    private static let scaledColumns: [DynamicTypeSize: CGFloat] = Dictionary(
        uniqueKeysWithValues: DynamicTypeSize.allCases.map { size in
            let scaled = UIFontMetrics(forTextStyle: .subheadline)
                .scaledValue(for: ChatSwarmMetrics.iconColumn, compatibleWith: ChatSwarmMetrics.traits(at: size))
            return (size, max(ChatSwarmMetrics.iconColumn, scaled))
        })
}

enum ChatSwarmSpace {
    static let content = "chat.swarm.content"
    static let item = "chat.swarm.item"
    static let detail = "chat.swarm.detail"
}

struct ChatSwarmPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct ChatSwarmChevron: View {
    var isOpen = false

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .frame(minWidth: ChatSwarmMetrics.chevronWidth)
            .accessibilityHidden(true)
    }
}

struct ChatSwarmTaskReminderButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 32)
                .background(ThemeVeil.control, in: .capsule)
                .frame(minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(ChatSwarmPressStyle())
        .hoverEffect(.highlight)
        .fixedSize()
        .accessibilityIdentifier("chat.swarm.remind")
    }
}
