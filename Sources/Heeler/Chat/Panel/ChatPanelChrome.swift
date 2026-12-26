import SwiftUI

enum ChatPanelMotion {
    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.9)
}

struct ChatPanelChrome: ViewModifier {
    let identifier: String
    let isFullScreen: Bool
    let showsTopEdge: Bool
    let isModalInFullScreen: Bool
    let screenMargins: EdgeInsets
    let underlap: () -> CGFloat
    let pull: ChatPanelPull
    var isRecording = false
    var isDropTargeted = false
    var isKeyboardPresented = false
    var hideKeyboard: () -> Void = {}
    var headerPullHeight: CGFloat?
    let setFullScreen: (Bool) -> Void
    let close: () -> Void
    var escape: (() -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.themeColors) private var themeColors
    @Environment(\.displayScale) private var displayScale

    static let grabberInset: CGFloat = 12

    private static let cardCornerRadius: CGFloat = 24
    private static let fullScreenCornerRadius: CGFloat = 38

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let colors = themeColors.panel(for: colorScheme)
        content
            .clipShape(shape.inset(by: isFullScreen ? -max(screenMargins.leading, screenMargins.trailing) : 0))
            .background {
                ChatPanelSurface(
                    cornerRadius: cornerRadius, color: colors.background, isFullScreen: isFullScreen,
                    showsTopEdge: showsTopEdge, isRecording: isRecording, isDropTargeted: isDropTargeted,
                    screenMargins: screenMargins, underlap: underlap)
            }
            .contentShape(.accessibility, shape)
            .contentShape(.interaction, shape.inset(by: isFullScreen ? -(screenMargins.bottom + cornerRadius) : 0))
            .overlay(alignment: .top) {
                KeyboardPullGrabber(
                    isKeyboardPresented: !isFullScreen && isKeyboardPresented,
                    isAlwaysVisible: isFullScreen && showsTopEdge,
                    hideKeyboard: hideKeyboard,
                    pullUp: { setFullScreen(true) })
                    .onTapGesture(perform: close)
                    .geometryGroup()
                    .offset(x: isFullScreen ? (screenMargins.trailing - screenMargins.leading) / 2 : 0)
            }
            .gesture(panelPull)
            .environment(\.themeColors, colors)
            .modifier(ChatPanelPullOffset(offset: max(0, pull.offset), scale: displayScale))
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(isFullScreen && isModalInFullScreen ? .isModal : [])
            .accessibilityIdentifier(identifier)
            .accessibilityAction(.escape) { (escape ?? close)() }
    }

    private var cornerRadius: CGFloat {
        isFullScreen ? Self.fullScreenCornerRadius : Self.cardCornerRadius
    }

    private var panelPull: PullDownGesture {
        PullDownGesture(
            isEnabled: isFullScreen || headerPullHeight != nil,
            handleHeight: isFullScreen ? nil : headerPullHeight,
            changed: { distance in
                if isFullScreen {
                    pull.offset = max(0, distance)
                } else {
                    pull.follow(distance)
                }
            },
            ended: {
                pull.end(
                    at: $0, isFullScreen: isFullScreen, reduceMotion: reduceMotion,
                    setFullScreen: setFullScreen, close: close)
            })
    }
}

private struct ChatPanelSurface: View {
    let cornerRadius: CGFloat
    let color: Color
    let isFullScreen: Bool
    let showsTopEdge: Bool
    let isRecording: Bool
    let isDropTargeted: Bool
    let screenMargins: EdgeInsets
    let underlap: () -> CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let cardOpacity: Double = 0.92

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        Group {
            if #available(iOS 26, *) {
                Color.clear.glassEffect(.regular, in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
        }
        .overlay {
            shape.fill(color.opacity(isFullScreen ? 1 : Self.cardOpacity))
                .shadow(color: .black.opacity(isFullScreen && !showsTopEdge ? 0 : 0.12), radius: 20, y: 6)
        }
        .overlay {
            outline(shape, color: Color(uiColor: .systemRed), isShown: isRecording)
            outline(shape, color: Color.accentColor.opacity(0.72), isShown: isDropTargeted)
        }
        .padding(outset)
    }

    private func outline(_ shape: RoundedRectangle, color: Color, isShown: Bool) -> some View {
        shape.stroke(color, lineWidth: 1.5)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                $0.opacity(isShown && !isFullScreen ? 1 : 0)
            }
    }

    private var outset: EdgeInsets {
        guard isFullScreen else { return EdgeInsets() }
        return EdgeInsets(
            top: showsTopEdge ? 0 : -(screenMargins.top + cornerRadius), leading: -screenMargins.leading,
            bottom: -(screenMargins.bottom + underlap() + cornerRadius), trailing: -screenMargins.trailing)
    }
}

struct ChatPanelHeaderGlyph: View {
    let systemImage: String

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: 40, height: 44)
            .contentShape(.rect)
    }
}

struct ChatPanelHeaderButton: View {
    let systemImage: String
    let label: LocalizedStringKey
    let identifier: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ChatPanelHeaderGlyph(systemImage: systemImage)
                .contentTransition(.symbolEffect(.replace))
                .geometryGroup()
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text(label))
        .accessibilityIdentifier(identifier)
    }
}

struct ChatPanelContentLayout: Layout {
    let fillsHeight: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(
            width: proposal.width ?? ideal.width,
            height: fillsHeight
                ? proposal.height ?? ideal.height : min(ideal.height, proposal.height ?? ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

struct ChatPanelReadingColumn: ViewModifier {
    static func inset(in width: CGFloat) -> CGFloat {
        max(0, (width - ChatTimelineMetrics.maximumContentWidth) / 2)
    }

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
            .frame(maxWidth: .infinity)
    }
}

struct CoveredByChatPanel: ViewModifier {
    let isCovered: Bool
    var isFocused = false

    @Environment(\.isSidebarListShown) private var isShown
    @State private var hasFadedOut = false

    private static let fadeDuration: TimeInterval = 0.15

    func body(content: Content) -> some View {
        content
            .environment(\.isSidebarListShown, isShown && !(isCovered && hasFadedOut))
            .animation(.easeOut(duration: Self.fadeDuration)) { $0.opacity(isCovered ? 0 : 1) }
            .allowsHitTesting(!isCovered || isFocused)
            .accessibilityHidden(isCovered)
            .task(id: isCovered) {
                guard isCovered else {
                    hasFadedOut = false
                    return
                }
                try? await Task.sleep(for: .seconds(Self.fadeDuration))
                if !Task.isCancelled { hasFadedOut = true }
            }
    }
}

extension AnyTransition {
    static var replacingText: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.08)),
            removal: .opacity.animation(.easeOut(duration: 0.1)))
    }
}

extension ThemeColors {
    func panel(for scheme: ColorScheme) -> ThemeColors {
        ThemeColors(
            colorScheme: colorScheme,
            background: scheme == .dark ? raised : background,
            raised: ThemeVeil.strip,
            diffSurface: diffSurface)
    }
}
