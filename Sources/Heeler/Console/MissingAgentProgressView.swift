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

    var body: some View {
        let palette = theme.palette(for: appearance)
        let chromeScheme = theme.chromeColorScheme(for: appearance)
        ZStack {
            if showsStatus {
                HostLinkStatus(
                    link: link, hostName: presentation.hostName, title: presentation.title,
                    detail: presentation.detail, theme: theme, appearance: appearance)
                .transition(.opacity)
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
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsStatus)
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

struct HostLinkStatus: View {
    let link: HostLink
    let hostName: String?
    let title: String
    let detail: String?
    let theme: TerminalThemeOption
    let appearance: ColorScheme
    var backdrop = false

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

    private static let padding: CGFloat = 24
    private static let spacing: CGFloat = 28

    private var status: some View {
        let palette = theme.palette(for: appearance)
        return VStack(spacing: Self.spacing) {
            HostLinkDiagram(
                link: link, hostName: hostName ?? String(localized: "Host"), palette: palette)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: link)
                .accessibilityHidden(true)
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
        .environment(\.colorScheme, theme.chromeColorScheme(for: appearance))
    }
}

private struct HostLinkDiagram: View {
    let link: HostLink
    let hostName: String
    let palette: TerminalThemePalette

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let nodeSize: CGFloat = 52
    private static let labelRoom: CGFloat = 24
    static let height = nodeSize + labelRoom
    private static let labelWidth: CGFloat = 112
    private static let dotSpacing: CGFloat = 12

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let seconds = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 6) {
                node(systemImage: Self.deviceSymbol, label: UIDevice.current.localizedModel)
                line(seconds: seconds)
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.nodeSize)
                node(systemImage: "desktopcomputer", label: hostName)
                    .overlay {
                        if link == .open {
                            Circle()
                                .trim(from: 0, to: 0.25)
                                .stroke(
                                    palette.foreground.opacity(0.7),
                                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                                .frame(width: Self.nodeSize + 8, height: Self.nodeSize + 8)
                                .rotationEffect(.degrees(seconds * 330))
                                .transition(.opacity)
                        }
                    }
            }
            .frame(width: 268)
            .padding(.bottom, Self.labelRoom)
        }
    }

    private static var deviceSymbol: String {
        UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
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
    private func line(seconds: TimeInterval) -> some View {
        switch link {
        case .opening:
            let phase = CGFloat((seconds * 20).truncatingRemainder(dividingBy: Double(Self.dotSpacing)))
            HorizontalRule()
                .stroke(
                    palette.foreground.opacity(0.5),
                    style: StrokeStyle(
                        lineWidth: 3, lineCap: .round, dash: [0, Self.dotSpacing], dashPhase: -phase))
                .frame(height: 3)
                .transition(.opacity)
        case .broken:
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
        case .open:
            Capsule()
                .fill(palette.foreground.opacity(0.4))
                .frame(height: 2)
                .transition(.opacity)
        }
    }
}

private struct HorizontalRule: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        }
    }
}
