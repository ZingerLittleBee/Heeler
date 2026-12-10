import SwiftUI
import UIKit

extension EnvironmentValues {
    /// Whose terminal theme is in force: Settings › Appearance › Mode, or
    /// the system's light or dark. Theme lookups read this, never
    /// `\.colorScheme`, which follows the theme's own background
    /// (`appAppearance(_:themes:)`).
    @Entry var themeAppearance: ColorScheme = .light
}

extension View {
    func appAppearance(
        _ appearance: AppAppearanceSettings,
        themes: TerminalThemeSettings,
        window: WindowReference? = nil
    ) -> some View {
        modifier(AppAppearanceModifier(appearance: appearance, themes: themes, window: window))
    }
}

private struct AppAppearanceModifier: ViewModifier {
    let appearance: AppAppearanceSettings
    let themes: TerminalThemeSettings
    let window: WindowReference?
    @State private var scene = SceneAppearance()

    func body(content: Content) -> some View {
        let themeAppearance = appearance.preferredColorScheme ?? scene.system
        let drawn = themes.selection(for: themeAppearance).chromeColorScheme(for: themeAppearance)
        content
            .environment(\.themeAppearance, themeAppearance)
            .environment(\.themeColors, ThemeColors(themes: themes, appearance: themeAppearance))
            .onChange(of: drawn, initial: true) { _, drawn in scene.draw(drawn) }
            .background {
                WindowReader { attached in
                    window?.attach(attached)
                    scene.attach(attached)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

@MainActor
@Observable
final class SceneAppearance {
    private(set) var system: ColorScheme
    @ObservationIgnored private weak var window: UIWindow?
    @ObservationIgnored private weak var registeredScene: UIWindowScene?
    @ObservationIgnored private var drawn: ColorScheme?
    @ObservationIgnored private var registration: (any UITraitChangeRegistration)?

    init() {
        system = Self.initialColorScheme()
    }

    private static func initialColorScheme() -> ColorScheme {
        if let style = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.traitCollection.userInterfaceStyle })
            .first(where: { $0 != .unspecified })
        {
            return style == .dark ? .dark : .light
        }
        if UITraitCollection.current.userInterfaceStyle != .unspecified {
            return colorScheme(of: UITraitCollection.current)
        }
        return UIScreen.main.traitCollection.userInterfaceStyle == .dark ? .dark : .light
    }

    /// Idempotent per window. Runs from `WindowReader`, before the frame
    /// commits, so the scene's first reading lands on the next turn.
    func attach(_ window: UIWindow) {
        guard window !== self.window, let scene = window.windowScene else { return }
        self.window = window
        applyDrawn()
        if scene !== registeredScene {
            if let registration, let registeredScene {
                registeredScene.unregisterForTraitChanges(registration)
            }
            registeredScene = scene
            registration = scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
                [weak self] (scene: UIWindowScene, _: UITraitCollection) in
                self?.readSystem(scene.traitCollection)
            }
        }
        Task { @MainActor [weak self] in self?.readSystem(scene.traitCollection) }
    }

    func draw(_ scheme: ColorScheme) {
        drawn = scheme
        applyDrawn()
    }

    private func applyDrawn() {
        guard let window, let drawn else { return }
        window.overrideUserInterfaceStyle = drawn == .dark ? .dark : .light
    }

    private func readSystem(_ traits: UITraitCollection) {
        let scheme = Self.colorScheme(of: traits)
        if scheme != system { system = scheme }
    }

    private static func colorScheme(of traits: UITraitCollection) -> ColorScheme {
        traits.userInterfaceStyle == .dark ? .dark : .light
    }
}
