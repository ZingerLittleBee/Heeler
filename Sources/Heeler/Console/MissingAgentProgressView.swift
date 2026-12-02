import SwiftUI
import UIKit

struct MissingAgentProgressView: View {
    let presentation: MissingAgentPresentation
    let theme: TerminalThemeOption
    let appearance: ColorScheme
    var showsStatus = true

    @AppStorage("agent.back-header-expanded") private var isBackHeaderExpanded = false
    @State private var mountedWindow = WindowReference()
    @State private var windowControlsHeight: CGFloat = 0
    @Environment(\.sceneWindow) private var sceneWindow
    @Environment(\.detailTopChromeInset) private var topChromeInset
    @Environment(\.detailBarRow) private var barRow
    @Environment(\.detailSurfaceEdges) private var surfaceEdges
    @Environment(\.showsDetailBackButton) private var showsBackButton
    @Environment(\.usesVerticalToolbar) private var usesVerticalToolbar
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @Environment(\.self) private var environment

    var body: some View {
        let palette = theme.palette(for: appearance)
        let chromeScheme = theme.chromeColorScheme(for: appearance)
        ZStack {
            if showsStatus {
                HostLinkStatus(
                    link: link, hostName: presentation.hostName, title: presentation.title,
                    detail: presentation.detail, theme: theme, appearance: appearance)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .top) {
            if showsStatus {
                AgentDetailHeader(
                    palette: palette,
                    isExpanded: .constant(true),
                    onBack: showsBackButton && !usesVerticalToolbar ? { dismiss() } : nil,
                    title: AgentDetailHeaderTitle(
                        hostName: hostName, serverKind: presentation.serverKind),
                    controlPlacement: controlPlacement,
                    holdsControlRoom: true)
                .environment(\.colorScheme, chromeScheme)
                .padding(.horizontal, 12)
                .padding(.top, headerTop)
            }
        }
        .overlay {
            HostLinkRevealCover(
                covers: !showsStatus, fades: !reduceMotion,
                color: theme.surfaceBackground(for: appearance).resolve(in: environment).cgColor)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onWindowControlsHeightChange { windowControlsHeight = $0 }
        .background {
            WindowReader(onWindow: { mountedWindow.attach($0) })
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .background {
            theme.surfaceBackground(for: appearance)
                .ignoresSafeArea(.all, edges: surfaceEdges)
        }
        .ignoresSafeArea(.container, edges: .top)
        .toolbarColorScheme(chromeScheme, for: .navigationBar)
        .navigationBarBackButtonHidden(true)
        .interactivePopGestureEnabled(showsBackButton)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.clear, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar(.visible, for: .navigationBar)
        .detailHeaderBarControls(
            usesVerticalToolbar ? .verticalToolbar : .floating,
            palette: palette,
            isExpanded: $isBackHeaderExpanded,
            actions: [],
            onBack: showsBackButton && usesVerticalToolbar ? { dismiss() } : nil)
    }

    private var link: HostLink {
        switch presentation.cause {
        case .hostReconnecting: .broken
        case .hostLoadingAgents: .open
        default: .opening
        }
    }

    private var hostName: String {
        presentation.hostName ?? String(localized: "Host")
    }

    private var controlPlacement: AgentDetailHeaderControlPlacement {
        AgentDetailHeaderControlPlacement(
            headerSharesBar: AgentDetailHeader.levelsWithBar(barRow),
            usesVerticalToolbar: usesVerticalToolbar)
    }

    private var headerTop: CGFloat {
        let statusBarInset = (sceneWindow?.window ?? mountedWindow.window)?.safeAreaInsets.top ?? 0
        let outputTop = max(statusBarInset, topChromeInset, windowControlsHeight)
        return AgentDetailHeader.top(outputTop: outputTop, barRow: barRow)
    }
}

enum HostLink: Hashable {
    case opening
    case broken
    case open
}

struct HostLinkStatus<Actions: View>: View {
    let link: HostLink
    let hostName: String?
    let title: String
    let detail: String?
    let palette: TerminalThemePalette
    let colorScheme: ColorScheme?
    let backdrop: Bool
    let actions: Actions

    init(
        link: HostLink, hostName: String?, title: String, detail: String?,
        palette: TerminalThemePalette, colorScheme: ColorScheme?, backdrop: Bool = false,
        @ViewBuilder actions: () -> Actions
    ) {
        self.link = link
        self.hostName = hostName
        self.title = title
        self.detail = detail
        self.palette = palette
        self.colorScheme = colorScheme
        self.backdrop = backdrop
        self.actions = actions()
    }

    @State private var mountedWindow = WindowReference()
    @State private var area: CGRect = .zero
    @State private var contentHeight: CGFloat = 0
    @Environment(\.sceneWindow) private var sceneWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        status
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            .offset(y: anchoringOffset)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { area = $0 }
            .background {
                WindowReader(onWindow: { mountedWindow.attach($0) })
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }

    private var anchoringOffset: CGFloat {
        guard let window = sceneWindow?.window ?? mountedWindow.window, area.height > 0 else { return 0 }
        let slack = max(0, (area.height - contentHeight) / 2)
        let top = window.bounds.midY - Self.padding - HostLinkDiagram.height - Self.spacing / 2
        return min(max(top - (area.midY - contentHeight / 2), -slack), slack)
    }

    private static var padding: CGFloat { 24 }
    private static var spacing: CGFloat { 28 }

    private var status: some View {
        VStack(spacing: Self.spacing) {
            HostLinkDiagram(
                link: link, hostName: hostName ?? String(localized: "Host"), palette: palette)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: link)
                .accessibilityHidden(true)
            VStack(spacing: 20) {
                VStack(spacing: 4) {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(palette.foreground)
                    if let detail {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(palette.foreground.opacity(0.7))
                            .multilineTextAlignment(.center)
                    }
                }
                .accessibilityElement(children: .combine)
                actions
            }
        }
        .frame(maxWidth: 320)
        .padding(Self.padding)
        .background {
            if backdrop {
                palette.background
                    .opacity(0.92)
                    .padding(-8)
                    .blur(radius: 20)
            }
        }
        .transformEnvironment(\.colorScheme) { scheme in
            if let colorScheme { scheme = colorScheme }
        }
    }
}

extension HostLinkStatus where Actions == EmptyView {
    init(
        link: HostLink, hostName: String?, title: String, detail: String?,
        theme: TerminalThemeOption, appearance: ColorScheme, backdrop: Bool = false
    ) {
        self.init(
            link: link, hostName: hostName, title: title, detail: detail,
            palette: theme.palette(for: appearance),
            colorScheme: theme.chromeColorScheme(for: appearance),
            backdrop: backdrop
        ) { EmptyView() }
    }
}

private struct HostLinkDiagram: View {
    let link: HostLink
    let hostName: String
    let palette: TerminalThemePalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.self) private var environment

    private static let nodeSize: CGFloat = 52
    private static let labelRoom: CGFloat = 24
    static let height = nodeSize + labelRoom
    private static let labelWidth: CGFloat = 112

    var body: some View {
        let moves = !reduceMotion && scenePhase == .active
        HStack(spacing: 6) {
            node(systemImage: Self.deviceSymbol, label: UIDevice.current.localizedModel)
            line(moves: moves)
                .frame(maxWidth: .infinity)
                .frame(height: Self.nodeSize)
            node(systemImage: "desktopcomputer", label: hostName)
                .overlay {
                    HostLinkRing(
                        isShown: link == .open, moves: moves, fades: !reduceMotion,
                        color: resolved(palette.foreground.opacity(0.7)))
                    .frame(width: Self.nodeSize + 8, height: Self.nodeSize + 8)
                }
        }
        .frame(width: 268)
        .padding(.bottom, Self.labelRoom)
    }

    private static var deviceSymbol: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
    }

    private func resolved(_ color: Color) -> CGColor {
        color.resolve(in: environment).cgColor
    }

    private func node(systemImage: String, label: String) -> some View {
        Image(systemName: systemImage)
            .font(.system(size: 22))
            .foregroundStyle(palette.foreground.opacity(0.75))
            .frame(width: Self.nodeSize, height: Self.nodeSize)
            .headerGlass(in: .circle)
            .overlay(alignment: .bottom) {
                Text(verbatim: label)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(palette.foreground.opacity(0.6))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(width: Self.labelWidth)
                    .offset(y: 26)
            }
    }

    @ViewBuilder
    private func line(moves: Bool) -> some View {
        if link == .broken {
            HStack(spacing: 6) {
                Capsule().fill(Color.orange.opacity(0.4)).frame(height: 2)
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.orange)
                    .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion)
                    .frame(width: 22, height: 22)
                    .background(Color.orange.opacity(0.14), in: .circle)
                Capsule().fill(Color.orange.opacity(0.4)).frame(height: 2)
            }
            .transition(.opacity)
        } else {
            HostLinkLine(
                isOpen: link == .open, moves: moves, fades: !reduceMotion,
                dotColor: resolved(palette.foreground.opacity(0.5)),
                lineColor: resolved(palette.foreground.opacity(0.4)))
            .transition(.opacity)
        }
    }
}

@MainActor
private enum HostLinkMotion {
    static let fadeDuration: CFTimeInterval = 0.25
    static let fadeKey = "heeler.hostLink.fade"

    static func setOpacity(
        _ layer: CALayer, to value: Float, fades: Bool,
        duration: CFTimeInterval = fadeDuration, timing: CAMediaTimingFunctionName = .easeInEaseOut
    ) {
        let from = layer.presentation()?.opacity ?? layer.opacity
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = value
        CATransaction.commit()
        guard fades, from != value else {
            layer.removeAnimation(forKey: fadeKey)
            return
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = value
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: timing)
        layer.add(fade, forKey: fadeKey)
    }

    static func loop(_ animation: CABasicAnimation, on layer: CALayer, period: CFTimeInterval, key: String) {
        guard layer.animation(forKey: key) == nil else { return }
        animation.duration = period
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        let mediaNow = CACurrentMediaTime()
        animation.beginTime = layer.convertTime(mediaNow, from: nil) - mediaNow.truncatingRemainder(dividingBy: period)
        layer.add(animation, forKey: key)
    }
}

private struct HostLinkLine: UIViewRepresentable {
    let isOpen: Bool
    let moves: Bool
    let fades: Bool
    let dotColor: CGColor
    let lineColor: CGColor

    func makeUIView(context: Context) -> LineView {
        LineView()
    }

    func updateUIView(_ view: LineView, context: Context) {
        view.configure(isOpen: isOpen, moves: moves, fades: fades, dotColor: dotColor, lineColor: lineColor)
    }

    final class LineView: UIView {
        private static let dotSpacing: CGFloat = 12
        private static let dotWidth: CGFloat = 3
        private static let lineHeight: CGFloat = 2
        private static let pointsPerSecond: CGFloat = 20
        private static let flowKey = "heeler.hostLink.flow"

        private let dots = CAShapeLayer()
        private let solid = CALayer()
        private var isOpen: Bool?
        private var moves = false
        private var lastBoundsSize: CGSize = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            dots.fillColor = nil
            dots.lineCap = .round
            dots.lineWidth = Self.dotWidth
            dots.lineDashPattern = [0, NSNumber(value: Double(Self.dotSpacing))]
            solid.cornerRadius = Self.lineHeight / 2
            layer.addSublayer(dots)
            layer.addSublayer(solid)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        func configure(isOpen: Bool, moves: Bool, fades: Bool, dotColor: CGColor, lineColor: CGColor) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dots.strokeColor = dotColor
            solid.backgroundColor = lineColor
            CATransaction.commit()
            if self.isOpen != isOpen {
                let animated = fades && self.isOpen != nil
                self.isOpen = isOpen
                HostLinkMotion.setOpacity(dots, to: isOpen ? 0 : 1, fades: animated)
                HostLinkMotion.setOpacity(solid, to: isOpen ? 1 : 0, fades: animated)
            }
            self.moves = moves
            syncFlow()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            syncFlow()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != lastBoundsSize else { return }
            lastBoundsSize = bounds.size
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dots.frame = bounds
            let path = UIBezierPath()
            path.move(to: CGPoint(x: bounds.minX, y: bounds.midY))
            path.addLine(to: CGPoint(x: bounds.maxX, y: bounds.midY))
            dots.path = path.cgPath
            solid.frame = CGRect(
                x: bounds.minX, y: bounds.midY - Self.lineHeight / 2,
                width: bounds.width, height: Self.lineHeight)
            CATransaction.commit()
            syncFlow()
        }

        private func syncFlow() {
            if moves && window != nil && bounds.width > 0 {
                let flow = CABasicAnimation(keyPath: "lineDashPhase")
                flow.fromValue = 0
                flow.toValue = -Self.dotSpacing
                HostLinkMotion.loop(
                    flow, on: dots, period: Self.dotSpacing / Self.pointsPerSecond, key: Self.flowKey)
            } else {
                dots.removeAnimation(forKey: Self.flowKey)
            }
        }
    }
}

private struct HostLinkRing: UIViewRepresentable {
    let isShown: Bool
    let moves: Bool
    let fades: Bool
    let color: CGColor

    func makeUIView(context: Context) -> RingView {
        RingView()
    }

    func updateUIView(_ view: RingView, context: Context) {
        view.configure(isShown: isShown, moves: moves, fades: fades, color: color)
    }

    final class RingView: UIView {
        private static let lineWidth: CGFloat = 2.2
        private static let period: CFTimeInterval = 360.0 / 330.0
        private static let spinKey = "heeler.hostLink.spin"

        private let arc = CAShapeLayer()
        private var isShown: Bool?
        private var moves = false
        private var lastBoundsSize: CGSize = .zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
            arc.fillColor = nil
            arc.lineCap = .round
            arc.lineWidth = Self.lineWidth
            arc.opacity = 0
            layer.addSublayer(arc)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        func configure(isShown: Bool, moves: Bool, fades: Bool, color: CGColor) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            arc.strokeColor = color
            CATransaction.commit()
            if self.isShown != isShown {
                let animated = fades && self.isShown != nil
                self.isShown = isShown
                HostLinkMotion.setOpacity(arc, to: isShown ? 1 : 0, fades: animated)
            }
            self.moves = moves
            syncSpin()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            syncSpin()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != lastBoundsSize else { return }
            lastBoundsSize = bounds.size
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            arc.frame = bounds
            arc.path = UIBezierPath(
                arcCenter: CGPoint(x: bounds.midX, y: bounds.midY),
                radius: min(bounds.width, bounds.height) / 2,
                startAngle: 0, endAngle: .pi / 2, clockwise: true
            ).cgPath
            CATransaction.commit()
            syncSpin()
        }

        private func syncSpin() {
            if moves && window != nil && bounds.width > 0 {
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0.0
                spin.toValue = Double.pi * 2
                HostLinkMotion.loop(spin, on: arc, period: Self.period, key: Self.spinKey)
            } else {
                arc.removeAnimation(forKey: Self.spinKey)
            }
        }
    }
}

private struct HostLinkRevealCover: UIViewRepresentable {
    let covers: Bool
    let fades: Bool
    let color: CGColor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.layer.backgroundColor = color
        view.layer.opacity = covers ? 1 : 0
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer.backgroundColor = color
        CATransaction.commit()
        let opacity: Float = covers ? 1 : 0
        guard view.layer.opacity != opacity else { return }
        HostLinkMotion.setOpacity(
            view.layer, to: opacity, fades: fades && !covers, duration: 0.2, timing: .easeOut)
    }
}
