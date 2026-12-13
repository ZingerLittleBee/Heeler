import SwiftUI
import UIKit
import HeelerExtensionCore
import HeelerCore
import HeelerDomain

extension AgentKindMark {
    @MainActor
    func menuImage(style: UIUserInterfaceStyle) -> UIImage {
        let resolved: UIUserInterfaceStyle = style == .dark ? .dark : .light
        let key = AgentKindMenuGlyphCache.Key(label: label, artwork: artwork, style: resolved)
        if let cached = AgentKindMenuGlyphCache.images[key] { return cached }
        let image = renderMenuImage(style: resolved)
        AgentKindMenuGlyphCache.images[key] = image
        return image
    }

    private func renderMenuImage(style: UIUserInterfaceStyle) -> UIImage {
        let canvas = Self.menuImageSize
        let bounds = CGRect(x: 5, y: 1, width: 18, height: 18)
        let traits = UITraitCollection(traitsFrom: [
            UITraitCollection(displayScale: 3),
            UITraitCollection(userInterfaceStyle: style),
        ])
        let format = UIGraphicsImageRendererFormat(for: traits)
        format.scale = 3
        format.opaque = false

        if let artwork {
            if let art = artwork.art,
                let source = UIImage(named: art, in: nil, compatibleWith: traits)
            {
                let drawn = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
                    source.draw(in: Self.fittedRect(for: source.size, in: bounds))
                }
                return drawn.withRenderingMode(.alwaysOriginal)
            }
            if let tint = artwork.tint,
                let source = UIImage(named: artwork.template, in: nil, compatibleWith: traits)?
                    .withTintColor(
                        UIColor(rgb: style == .dark ? tint.dark : tint.light),
                        renderingMode: .alwaysOriginal)
            {
                let drawn = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
                    source.draw(in: Self.fittedRect(for: source.size, in: bounds))
                }
                return drawn.withRenderingMode(.alwaysOriginal)
            }
            if let source = UIImage(named: artwork.template, in: nil, compatibleWith: traits)?
                .withTintColor(.black, renderingMode: .alwaysOriginal)
            {
                let drawn = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
                    source.draw(in: Self.fittedRect(for: source.size, in: bounds))
                }
                return drawn.withRenderingMode(.alwaysTemplate)
            }
        }

        let drawn = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
            UIColor.black.setStroke()
            let border = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.7, dy: 0.7))
            border.lineWidth = 1.4
            border.stroke()

            let baseFont = UIFont.systemFont(ofSize: 10.5, weight: .bold)
            let font = baseFont.fontDescriptor.withDesign(.rounded)
                .map { UIFont(descriptor: $0, size: 10.5) } ?? baseFont
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.black,
            ]
            let textSize = (monogram as NSString).size(withAttributes: attributes)
            let origin = CGPoint(
                x: bounds.midX - textSize.width / 2,
                y: bounds.midY - textSize.height / 2)
            (monogram as NSString).draw(at: origin, withAttributes: attributes)
        }
        return drawn.withRenderingMode(.alwaysTemplate)
    }

    fileprivate static func fittedRect(for imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return bounds }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let size = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height)
    }
}


/// The mark at `size` points: the program's colors on a tile, its one-color
/// mark in the ring style's tint, or the monogram.
private struct AgentKindMarkImage: View {
    let mark: AgentKindMark
    let size: CGFloat
    let monogramSize: CGFloat
    var isTinted = false
    var usesBrandTintFallback = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if let artwork = mark.artwork {
            if let image = AgentKindMarkImageCache.image(
                for: artwork,
                size: size,
                scale: displayScale,
                style: colorScheme == .dark ? .dark : .light,
                isTinted: isTinted,
                usesBrandTintFallback: usesBrandTintFallback)
            {
                if image.renderingMode == .alwaysTemplate {
                    Image(uiImage: image)
                        .foregroundStyle(.primary)
                        .frame(width: size, height: size)
                } else {
                    Image(uiImage: image)
                        .frame(width: size, height: size)
                }
            } else if !isTinted, let art = artwork.art {
                Image(art)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                Image(artwork.template)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .foregroundStyle(
                        (isTinted || usesBrandTintFallback)
                            ? artwork.tint.map(Self.color) ?? .primary : .primary)
            }
        } else {
            Text(verbatim: mark.monogram)
                .font(.system(size: monogramSize, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
        }
    }

    private static func color(_ tint: AgentKindMark.Tint) -> Color {
        Color(light: UIColor(rgb: tint.light), dark: UIColor(rgb: tint.dark))
    }
}

@MainActor
private enum AgentKindMarkImageCache {
    struct Key: Hashable {
        let assetName: String
        let size: CGFloat
        let scale: CGFloat
        let style: UIUserInterfaceStyle
        let tintRGB: UInt32?
        let isTemplate: Bool
    }

    private static var images: [Key: UIImage] = [:]

    static func image(
        for artwork: AgentKindMark.Artwork,
        size: CGFloat,
        scale: CGFloat,
        style: UIUserInterfaceStyle,
        isTinted: Bool,
        usesBrandTintFallback: Bool
    ) -> UIImage? {
        guard size > 0 else { return nil }
        let effectiveScale = max(scale, 1)
        let usesArt = !isTinted && artwork.art != nil
        let assetName = usesArt ? (artwork.art ?? artwork.template) : artwork.template
        let tintRGB: UInt32? = if usesArt {
            nil
        } else if isTinted || usesBrandTintFallback {
            artwork.tint.map { style == .dark ? $0.dark : $0.light }
        } else {
            nil
        }
        let isTemplate = !usesArt && tintRGB == nil
        let key = Key(
            assetName: assetName,
            size: size,
            scale: effectiveScale,
            style: style,
            tintRGB: tintRGB,
            isTemplate: isTemplate)
        if let cached = images[key] { return cached }
        let traits = UITraitCollection(traitsFrom: [
            UITraitCollection(displayScale: effectiveScale),
            UITraitCollection(userInterfaceStyle: style),
        ])
        guard let rawSource = UIImage(named: assetName, in: nil, compatibleWith: traits) else {
            return nil
        }
        let source: UIImage
        if let tintRGB {
            source = rawSource.withTintColor(UIColor(rgb: tintRGB), renderingMode: .alwaysOriginal)
        } else if isTemplate {
            source = rawSource.withTintColor(.black, renderingMode: .alwaysOriginal)
        } else {
            source = rawSource
        }
        let canvas = CGSize(width: size, height: size)
        let format = UIGraphicsImageRendererFormat(for: traits)
        format.scale = effectiveScale
        format.opaque = false
        let drawn = UIGraphicsImageRenderer(size: canvas, format: format).image { _ in
            source.draw(
                in: AgentKindMark.fittedRect(
                    for: source.size, in: CGRect(origin: .zero, size: canvas)))
        }
        let result = drawn.withRenderingMode(isTemplate ? .alwaysTemplate : .alwaysOriginal)
        images[key] = result
        return result
    }
}

/// A harness's mark on a neutral rounded tile, without a status ring — for
/// lists such as Launch Presets where there is no live Agent status.
struct AgentKindBadge: View {
    let mark: AgentKindMark
    var size: CGFloat = 32

    init(kind: SupportedAgentKind, size: CGFloat = 32) {
        self.mark = AgentKindMark(kind: kind)
        self.size = size
    }

    init(mark: AgentKindMark, size: CGFloat = 32) {
        self.mark = mark
        self.size = size
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: (size * 0.25).rounded(), style: .continuous)
        ZStack {
            shape
                .fill(Color(uiColor: .tertiarySystemFill))
            AgentKindMarkImage(
                mark: mark,
                size: (size * 0.62).rounded(),
                monogramSize: (size * 0.45).rounded(),
                usesBrandTintFallback: true)
        }
        .frame(width: size, height: size)
    }
}

/// An Agents list row's lead: the mark on a disc, inside a ring that is the
/// Agent's status. Working's ring is an open arc that turns; Done, Blocked and
/// Error close it in their colors, and Blocked's and Error's break into dashes
/// where color must not carry them alone; Idle and any other status keep a
/// hairline.
struct AgentStatusAvatar: View {
    let mark: AgentKindMark
    let status: AgentStatus
    /// 34 points in a list row, the icon column's width in a card.
    let diameter: CGFloat

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiatesWithoutColor

    enum Ring: Equatable {
        case turning, closed, dashed, hairline
    }

    static func ring(for status: AgentStatus, differentiatingWithoutColor: Bool) -> Ring {
        switch status {
        case .working: .turning
        case .done: .closed
        case .blocked, .error: differentiatingWithoutColor ? .dashed : .closed
        default: .hairline
        }
    }

    private static let ringWidth: CGFloat = 2

    var body: some View {
        // A list row's 34-point avatar has a 2-point gap; a card's 28, 1.5.
        let gap = diameter >= 34 ? 2 : diameter * 1.5 / 28
        let disc = diameter - 2 * (Self.ringWidth + gap)
        ZStack {
            Circle()
                .fill(Color(uiColor: .tertiarySystemFill))
                .frame(width: disc, height: disc)
            AgentKindMarkImage(
                mark: mark, size: (disc * 0.68).rounded(), monogramSize: disc / 2, isTinted: true)
            ring
                .frame(width: diameter, height: diameter)
        }
        .frame(width: diameter, height: diameter)
    }

    @ViewBuilder
    private var ring: some View {
        switch Self.ring(for: status, differentiatingWithoutColor: differentiatesWithoutColor) {
        case .turning:
            AgentWorkingArc(lineWidth: Self.ringWidth)
        case .closed:
            Circle().strokeBorder(Color(uiColor: status.inkUIColor), lineWidth: Self.ringWidth)
        case .dashed:
            // Whole dashes around the ring, so none meets the start cut short.
            let circumference = .pi * (diameter - Self.ringWidth)
            let period = circumference / (circumference / 6).rounded()
            Circle().strokeBorder(
                Color(uiColor: status.inkUIColor),
                style: StrokeStyle(
                    lineWidth: Self.ringWidth, lineCap: .round, dash: [period * 0.4, period * 0.6]))
        case .hairline:
            Circle().strokeBorder(Color(uiColor: .separator), lineWidth: 1)
        }
    }
}

extension EnvironmentValues {
    /// False inside an iPad sidebar list hidden behind the active list tab.
    @Entry var isSidebarListShown = true
}

/// Working's ring: three quarters of a circle turning once every 1.2
/// seconds. Every arc phase-locks to `CACurrentMediaTime()` on the Core
/// Animation render server, so they turn in step with zero main-thread frame
/// ticks; reduced motion holds it still, still open where Done and Blocked
/// are closed.
struct AgentWorkingArc: View {
    let lineWidth: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isSidebarListShown) private var isSidebarListShown

    var body: some View {
        SpinningArcLayerView(
            lineWidth: lineWidth,
            strokeColor: AgentStatus.working.inkUIColor,
            startAngle: CGFloat(-50.0 * .pi / 180.0),
            trimFraction: 0.72,
            period: 1.2,
            isSpinning: !reduceMotion && scenePhase == .active && isSidebarListShown)
    }
}

struct SpinningArcLayerView: UIViewRepresentable {
    let lineWidth: CGFloat
    let strokeColor: UIColor
    let startAngle: CGFloat
    let trimFraction: CGFloat
    let period: CFTimeInterval
    let isSpinning: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    init(
        lineWidth: CGFloat,
        strokeColor: UIColor,
        startAngle: CGFloat,
        trimFraction: CGFloat,
        period: CFTimeInterval,
        isSpinning: Bool
    ) {
        self.lineWidth = lineWidth
        self.strokeColor = strokeColor
        self.startAngle = startAngle
        self.trimFraction = trimFraction
        self.period = period
        self.isSpinning = isSpinning
    }

    func makeUIView(context: Context) -> ArcView {
        ArcView(
            lineWidth: lineWidth,
            strokeColor: strokeColor,
            startAngle: startAngle,
            trimFraction: trimFraction,
            period: period,
            isSpinning: isSpinning,
            colorScheme: colorScheme,
            colorSchemeContrast: colorSchemeContrast)
    }

    func updateUIView(_ view: ArcView, context: Context) {
        view.configure(
            lineWidth: lineWidth,
            strokeColor: strokeColor,
            startAngle: startAngle,
            trimFraction: trimFraction,
            period: period,
            isSpinning: isSpinning,
            colorScheme: colorScheme,
            colorSchemeContrast: colorSchemeContrast)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize, uiView: ArcView, context: Context
    ) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }

    final class ArcView: UIView {
        private static let animationKey = "heeler.spinningArc.spin"

        private let shapeLayer = CAShapeLayer()
        private var lineWidth: CGFloat
        private var strokeColor: UIColor
        private var startAngle: CGFloat
        private var trimFraction: CGFloat
        private var period: CFTimeInterval
        private var isSpinning: Bool
        private var colorScheme: ColorScheme
        private var colorSchemeContrast: ColorSchemeContrast
        private var hasResolvedColorForWindow = false
        private var lastBoundsSize: CGSize = .zero

        init(
            lineWidth: CGFloat,
            strokeColor: UIColor,
            startAngle: CGFloat,
            trimFraction: CGFloat,
            period: CFTimeInterval,
            isSpinning: Bool,
            colorScheme: ColorScheme,
            colorSchemeContrast: ColorSchemeContrast
        ) {
            self.lineWidth = lineWidth
            self.strokeColor = strokeColor
            self.startAngle = startAngle
            self.trimFraction = trimFraction
            self.period = period
            self.isSpinning = isSpinning
            self.colorScheme = colorScheme
            self.colorSchemeContrast = colorSchemeContrast
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isOpaque = false
            clearsContextBeforeDrawing = false
            backgroundColor = .clear
            shapeLayer.fillColor = nil
            shapeLayer.lineCap = .round
            shapeLayer.lineWidth = lineWidth
            layer.addSublayer(shapeLayer)
            updateStrokeColor()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        func configure(
            lineWidth: CGFloat,
            strokeColor: UIColor,
            startAngle: CGFloat,
            trimFraction: CGFloat,
            period: CFTimeInterval,
            isSpinning: Bool,
            colorScheme: ColorScheme,
            colorSchemeContrast: ColorSchemeContrast
        ) {
            if self.lineWidth != lineWidth
                || self.startAngle != startAngle
                || self.trimFraction != trimFraction
            {
                self.lineWidth = lineWidth
                self.startAngle = startAngle
                self.trimFraction = trimFraction
                shapeLayer.lineWidth = lineWidth
                lastBoundsSize = .zero
                setNeedsLayout()
            }
            let appearanceChanged =
                self.colorScheme != colorScheme || self.colorSchemeContrast != colorSchemeContrast
            let colorChanged =
                self.strokeColor !== strokeColor && !self.strokeColor.isEqual(strokeColor)
            if colorChanged || appearanceChanged {
                self.strokeColor = strokeColor
                self.colorScheme = colorScheme
                self.colorSchemeContrast = colorSchemeContrast
                updateStrokeColor()
            }
            if self.period != period {
                self.period = period
                shapeLayer.removeAnimation(forKey: Self.animationKey)
                syncAnimation()
            }
            if self.isSpinning != isSpinning {
                self.isSpinning = isSpinning
                syncAnimation()
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                if !hasResolvedColorForWindow {
                    hasResolvedColorForWindow = true
                    updateStrokeColor()
                }
                if bounds.width > 0, bounds.height > 0 {
                    syncAnimation()
                }
            } else {
                hasResolvedColorForWindow = false
                if shapeLayer.animation(forKey: Self.animationKey) != nil {
                    shapeLayer.removeAnimation(forKey: Self.animationKey)
                }
            }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != lastBoundsSize else { return }
            lastBoundsSize = bounds.size
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shapeLayer.frame = bounds
            shapeLayer.path = SpinningArcPathCache.path(
                bounds: bounds,
                lineWidth: lineWidth,
                startAngle: startAngle,
                trimFraction: trimFraction)
            CATransaction.commit()
            syncAnimation()
        }

        private func updateStrokeColor() {
            shapeLayer.strokeColor = strokeColor
                .resolvedColor(with: traitCollection).cgColor
        }

        private func syncAnimation() {
            let shouldAnimate =
                isSpinning && window != nil && bounds.width > 0 && bounds.height > 0 && period > 0
            if shouldAnimate {
                guard shapeLayer.animation(forKey: Self.animationKey) == nil else { return }
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0.0
                spin.toValue = Double.pi * 2
                spin.duration = period
                spin.repeatCount = .infinity
                spin.isRemovedOnCompletion = false
                let mediaNow = CACurrentMediaTime()
                let layerNow = shapeLayer.convertTime(mediaNow, from: nil)
                let phase = mediaNow.truncatingRemainder(dividingBy: period)
                spin.beginTime = layerNow - phase
                shapeLayer.add(spin, forKey: Self.animationKey)
            } else if shapeLayer.animation(forKey: Self.animationKey) != nil {
                shapeLayer.removeAnimation(forKey: Self.animationKey)
            }
        }
    }
}

@MainActor
private enum SpinningArcPathCache {
    struct Key: Hashable {
        let width: CGFloat
        let height: CGFloat
        let lineWidth: CGFloat
        let startAngle: CGFloat
        let trimFraction: CGFloat
    }

    private static var paths: [Key: CGPath] = [:]

    static func path(
        bounds: CGRect, lineWidth: CGFloat, startAngle: CGFloat, trimFraction: CGFloat
    ) -> CGPath {
        let key = Key(
            width: bounds.width,
            height: bounds.height,
            lineWidth: lineWidth,
            startAngle: startAngle,
            trimFraction: trimFraction)
        if let cached = paths[key] { return cached }
        let radius = max(0, min(bounds.width, bounds.height) / 2 - lineWidth / 2)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let endAngle = startAngle + trimFraction * .pi * 2
        let path = UIBezierPath(
            arcCenter: center,
            radius: radius,
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: true
        ).cgPath
        paths[key] = path
        return path
    }
}

/// A `Picker` or `Menu` item's label leading (or trailing in `UIMenu`) with
/// the harness's mark.
struct AgentKindMenuLabel: View {
    private let title: String
    private let mark: AgentKindMark
    @Environment(\.colorScheme) private var colorScheme

    nonisolated init(_ title: String, kind: SupportedAgentKind) {
        self.title = title
        self.mark = AgentKindMark(kind: kind)
    }

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(uiImage: mark.menuImage(style: colorScheme == .dark ? .dark : .light))
        }
    }
}

@MainActor
private enum AgentKindMenuGlyphCache {
    struct Key: Hashable {
        let label: String
        let artwork: AgentKindMark.Artwork?
        let style: UIUserInterfaceStyle
    }

    static var images: [Key: UIImage] = [:]
}

extension UIColor {
    fileprivate convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1)
    }
}
