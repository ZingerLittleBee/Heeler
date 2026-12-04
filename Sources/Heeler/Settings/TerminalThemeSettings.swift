import Foundation
import GhosttyTerminal
import Observation
import SwiftUI
import Synchronization

/// A curated theme choice. Paired options resolve to different catalog themes
/// per appearance; single options render the same theme in both.
enum TerminalThemeOption: String, CaseIterable, Identifiable, Sendable {
    case followSystem = "follow-system"
    case vesper
    case appleSystemColors = "apple-system-colors"
    case dracula
    case solarized
    case catppuccin
    case tokyoNight = "tokyo-night"
    case gruvbox
    case nord
    case monokaiPro = "monokai-pro"
    case rosePine = "rose-pine"
    case ayu
    case oneHalf = "one-half"
    case kanagawa
    case everforest
    case github
    case nightOwl = "night-owl"
    case iceberg
    case flexoki
    case selenized
    case modus
    case tomorrow
    case melange
    case zenbones
    case atomOneDark = "atom-one-dark"
    case snazzy
    case oceanicNext = "oceanic-next"
    case poimandres
    case horizon
    case zenburn

    var id: Self { self }

    var title: String {
        switch self {
        case .followSystem: String(localized: "Default")
        case .vesper: "Vesper"
        case .appleSystemColors: String(localized: "Apple System Colors")
        case .dracula: "Dracula"
        case .solarized: "Solarized"
        case .catppuccin: "Catppuccin"
        case .tokyoNight: String(localized: "Tokyo Night")
        case .gruvbox: "Gruvbox"
        case .nord: "Nord"
        case .monokaiPro: String(localized: "Monokai Pro")
        case .rosePine: String(localized: "Rosé Pine")
        case .ayu: "Ayu"
        case .oneHalf: String(localized: "One Half")
        case .kanagawa: "Kanagawa"
        case .everforest: "Everforest"
        case .github: "GitHub"
        case .nightOwl: String(localized: "Night Owl")
        case .iceberg: "Iceberg"
        case .flexoki: "Flexoki"
        case .selenized: "Selenized"
        case .modus: "Modus"
        case .tomorrow: "Tomorrow"
        case .melange: "Melange"
        case .zenbones: "Zenbones"
        case .atomOneDark: String(localized: "One Dark")
        case .snazzy: "Snazzy"
        case .oceanicNext: String(localized: "Oceanic Next")
        case .poimandres: "Poimandres"
        case .horizon: "Horizon"
        case .zenburn: "Zenburn"
        }
    }

    var detail: String {
        switch self {
        case .followSystem: String(localized: "Alabaster in Light Mode, Afterglow in Dark Mode")
        case .vesper: String(localized: "A warm, low-contrast dark theme")
        case .appleSystemColors: String(localized: "Apple's terminal palette for each appearance")
        case .dracula: String(localized: "The classic high-contrast dark palette")
        case .solarized: String(localized: "Paired iTerm2 Solarized light and dark themes")
        case .catppuccin: String(localized: "Latte in Light Mode, Mocha in Dark Mode")
        case .tokyoNight: String(localized: "Day in Light Mode, Night in Dark Mode")
        case .gruvbox: String(localized: "A warm retro palette for both appearances")
        case .nord: String(localized: "A calm arctic palette for both appearances")
        case .monokaiPro: String(localized: "The popular editor palette for both appearances")
        case .rosePine: String(localized: "Dawn in Light Mode, the classic in Dark Mode")
        case .ayu: String(localized: "Light and dark halves of the Ayu palette")
        case .oneHalf: String(localized: "One Half Light and One Half Dark")
        case .kanagawa: String(localized: "Lotus in Light Mode, Wave in Dark Mode")
        case .everforest: String(localized: "Forest greens for each appearance")
        case .github: String(localized: "GitHub's default palettes for each appearance")
        case .nightOwl: String(localized: "Owlish Light in Light Mode, Night Owl in Dark Mode")
        case .iceberg: String(localized: "Paired Iceberg light and dark themes")
        case .flexoki: String(localized: "Paired inky light and dark themes")
        case .selenized: String(localized: "A Solarized descendant for each appearance")
        case .modus: String(localized: "Operandi in Light Mode, Vivendi in Dark Mode")
        case .tomorrow: String(localized: "Tomorrow in Light Mode, Tomorrow Night in Dark Mode")
        case .melange: String(localized: "Warm paired light and dark themes")
        case .zenbones: String(localized: "Paired low-contrast light and dark themes")
        case .atomOneDark: String(localized: "Atom's One Dark for both appearances")
        case .snazzy: String(localized: "A vivid dark theme for both appearances")
        case .oceanicNext: String(localized: "A deep sea-blue dark theme for both appearances")
        case .poimandres: String(localized: "A cool minimal dark theme for both appearances")
        case .horizon: String(localized: "A warm dusk dark theme for both appearances")
        case .zenburn: String(localized: "The classic low-contrast dark theme for both appearances")
        }
    }

    /// The single source of the option → catalog-theme mapping. Everything
    /// else — rendering configurations, swatches, chrome colours — derives
    /// from this, so an option cannot render one theme and preview another.
    /// The names are catalog keys, never localized; `title` is what shows.
    func catalogName(isDark: Bool) -> String {
        switch self {
        // libghostty's built-in default pair; the catalog carries themes of
        // the same names, matching backgrounds but not every accent — see
        // `configuration(isDark:)`.
        case .followSystem: isDark ? "Afterglow" : "Alabaster"
        case .vesper: "Vesper"
        case .appleSystemColors:
            isDark ? "Apple System Colors" : "Apple System Colors Light"
        case .dracula: "Dracula"
        case .solarized: isDark ? "iTerm2 Solarized Dark" : "iTerm2 Solarized Light"
        case .catppuccin: isDark ? "Catppuccin Mocha" : "Catppuccin Latte"
        case .tokyoNight: isDark ? "TokyoNight Night" : "TokyoNight Day"
        case .gruvbox: isDark ? "Gruvbox Dark" : "Gruvbox Light"
        case .nord: isDark ? "Nord" : "Nord Light"
        case .monokaiPro: isDark ? "Monokai Pro" : "Monokai Pro Light"
        case .rosePine: isDark ? "Rose Pine" : "Rose Pine Dawn"
        case .ayu: isDark ? "Ayu" : "Ayu Light"
        case .oneHalf: isDark ? "One Half Dark" : "One Half Light"
        case .kanagawa: isDark ? "Kanagawa Wave" : "Kanagawa Lotus"
        case .everforest: isDark ? "Everforest Dark Hard" : "Everforest Light Med"
        case .github: isDark ? "GitHub Dark Default" : "GitHub Light Default"
        case .nightOwl: isDark ? "Night Owl" : "Night Owlish Light"
        case .iceberg: isDark ? "Iceberg Dark" : "Iceberg Light"
        case .flexoki: isDark ? "Flexoki Dark" : "Flexoki Light"
        case .selenized: isDark ? "Selenized Dark" : "Selenized Light"
        case .modus: isDark ? "Modus Vivendi" : "Modus Operandi"
        case .tomorrow: isDark ? "Tomorrow Night" : "Tomorrow"
        case .melange: isDark ? "Melange Dark" : "Melange Light"
        case .zenbones: isDark ? "Zenbones Dark" : "Zenbones Light"
        case .atomOneDark: "Atom One Dark"
        case .snazzy: "Snazzy"
        case .oceanicNext: "Oceanic Next"
        case .poimandres: "Poimandres"
        case .horizon: "Horizon"
        case .zenburn: "Zenburn"
        }
    }

    private struct ThemeCacheKey: Hashable, Sendable {
        let option: TerminalThemeOption
        let isDark: Bool
    }

    private static let definitionCache = Mutex<[String: TerminalThemeDefinition]>([:])
    private static let configurationCache = Mutex<[ThemeCacheKey: TerminalConfiguration]>([:])
    private static let terminalThemeCache = Mutex<[ThemeCacheKey: TerminalTheme]>([:])
    private static let colorsCache = Mutex<[ThemeCacheKey: TerminalThemeColors?]>([:])

    func configuration(isDark: Bool) -> TerminalConfiguration {
        let key = ThemeCacheKey(option: self, isDark: isDark)
        if let cached = Self.configurationCache.withLock({ $0[key] }) {
            return cached
        }
        let resolved: TerminalConfiguration
        if self == .followSystem {
            resolved = isDark ? .afterglow : .alabaster
        } else {
            resolved = Self.definition(named: catalogName(isDark: isDark))?
                .toTerminalConfiguration() ?? .default
        }
        Self.configurationCache.withLock { $0[key] = resolved }
        return resolved
    }

    func cachedTerminalTheme(isDark: Bool) -> TerminalTheme {
        let key = ThemeCacheKey(option: self, isDark: isDark)
        if let cached = Self.terminalThemeCache.withLock({ $0[key] }) {
            return cached
        }
        let configuration = configuration(isDark: isDark)
        let theme = TerminalTheme(light: configuration, dark: configuration)
        Self.terminalThemeCache.withLock { $0[key] = theme }
        return theme
    }

    func colors(isDark: Bool) -> TerminalThemeColors? {
        let key = ThemeCacheKey(option: self, isDark: isDark)
        if let cached = Self.colorsCache.withLock({ $0[key] }) {
            return cached
        }
        let resolved = packedTheme(isDark: isDark).map(TerminalThemeColors.init(packed:))
        Self.colorsCache.withLock { $0[key] = resolved }
        return resolved
    }

    func packedTheme(isDark: Bool) -> PackedTerminalTheme? {
        PackedTerminalTheme.named(catalogName(isDark: isDark))
    }

    static var requiredCatalogThemeNames: [String] {
        var seen = Set<String>()
        return allCases.flatMap { option in
            [option.catalogName(isDark: false), option.catalogName(isDark: true)]
        }.filter { seen.insert($0).inserted }
    }

    static var missingCatalogThemeNames: [String] {
        requiredCatalogThemeNames.filter { PackedTerminalTheme.named($0) == nil }
    }

    static func definition(named name: String) -> TerminalThemeDefinition? {
        if let cached = definitionCache.withLock({ $0[name] }) {
            return cached
        }
        guard let materialized = PackedTerminalTheme.named(name)?.materialize() else {
            return nil
        }
        definitionCache.withLock { $0[name] = materialized }
        return materialized
    }

    static let definitions: [String: TerminalThemeDefinition] =
        PackedTerminalTheme.catalog.reduce(into: Dictionary(minimumCapacity: PackedTerminalTheme.catalog.count)) {
            result, entry in
            let definition = entry.materialize()
            result[definition.name] = definition
        }
}

struct TerminalThemeDefinition: Sendable, Hashable, Identifiable {
    var id: String { name }
    let name: String
    let background: String
    let foreground: String
    let cursorColor: String?
    let cursorText: String?
    let selectionBackground: String?
    let selectionForeground: String?
    let palette: [Int: String]

    init(
        name: String,
        background: String,
        foreground: String,
        cursorColor: String? = nil,
        cursorText: String? = nil,
        selectionBackground: String? = nil,
        selectionForeground: String? = nil,
        palette: [Int: String] = [:]
    ) {
        self.name = name
        self.background = background
        self.foreground = foreground
        self.cursorColor = cursorColor
        self.cursorText = cursorText
        self.selectionBackground = selectionBackground
        self.selectionForeground = selectionForeground
        self.palette = palette
    }

    func toTerminalConfiguration() -> TerminalConfiguration {
        TerminalConfiguration { builder in
            builder.withBackground(background)
            builder.withForeground(foreground)
            if let cursorColor {
                builder.withCursorColor(cursorColor)
            }
            if let cursorText {
                builder.withCursorText(cursorText)
            }
            if let selectionBackground {
                builder.withSelectionBackground(selectionBackground)
            }
            if let selectionForeground {
                builder.withSelectionForeground(selectionForeground)
            }
            for (index, color) in palette.sorted(by: { $0.key < $1.key }) {
                builder.withPalette(index, color: "#\(color)")
            }
        }
    }
}

struct PackedTerminalTheme: Sendable {
    static let absent: UInt32 = 0xFF00_0000

    let name: StaticString
    let bg: UInt32
    let fg: UInt32
    let cursor: UInt32
    let cursorText: UInt32
    let selBg: UInt32
    let selFg: UInt32
    let p0: UInt32
    let p1: UInt32
    let p2: UInt32
    let p3: UInt32
    let p4: UInt32
    let p5: UInt32
    let p6: UInt32
    let p7: UInt32
    let p8: UInt32
    let p9: UInt32
    let p10: UInt32
    let p11: UInt32
    let p12: UInt32
    let p13: UInt32
    let p14: UInt32
    let p15: UInt32

    func materialize() -> TerminalThemeDefinition {
        let colors = [p0, p1, p2, p3, p4, p5, p6, p7, p8, p9, p10, p11, p12, p13, p14, p15]
        var palette = Dictionary<Int, String>(minimumCapacity: 16)
        for (index, value) in colors.enumerated() where value != Self.absent {
            palette[index] = Self.hex(value)
        }
        return TerminalThemeDefinition(
            name: String(describing: name),
            background: Self.hex(bg),
            foreground: Self.hex(fg),
            cursorColor: cursor == Self.absent ? nil : Self.hex(cursor),
            cursorText: cursorText == Self.absent ? nil : Self.hex(cursorText),
            selectionBackground: selBg == Self.absent ? nil : Self.hex(selBg),
            selectionForeground: selFg == Self.absent ? nil : Self.hex(selFg),
            palette: palette
        )
    }

    func matches(_ target: String) -> Bool {
        guard name.hasPointerRepresentation else { return target == name.description }
        return target.utf8.elementsEqual(
            UnsafeBufferPointer(start: name.utf8Start, count: name.utf8CodeUnitCount))
    }

    static func named(_ target: String) -> PackedTerminalTheme? {
        catalog.first { $0.matches(target) }
    }

    static func hex(_ value: UInt32) -> String {
        let digits: [UInt8] = [
            0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
            0x38, 0x39, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66,
        ]
        let bytes: [UInt8] = [
            digits[Int((value >> 20) & 0xF)],
            digits[Int((value >> 16) & 0xF)],
            digits[Int((value >> 12) & 0xF)],
            digits[Int((value >> 8) & 0xF)],
            digits[Int((value >> 4) & 0xF)],
            digits[Int(value & 0xF)],
        ]
        return String(decoding: bytes, as: UTF8.self)
    }

    static let catalog: [PackedTerminalTheme] = [
        PackedTerminalTheme(
            name: "Alabaster",
            bg: 0xf7f7f7, fg: 0x000000, cursor: 0x007acc, cursorText: 0xbfdbfe, selBg: 0xbfdbfe, selFg: 0x000000,
            p0: 0x000000, p1: 0xaa3731, p2: 0x448c27, p3: 0xcb9000, p4: 0x325cc0, p5: 0x7a3e9d, p6: 0x0083b2, p7: 0xb7b7b7,
            p8: 0x777777, p9: 0xf05050, p10: 0x60cb00, p11: 0xf2af50, p12: 0x007acc, p13: 0xe64ce6, p14: 0x00aacb, p15: 0xf7f7f7),
        PackedTerminalTheme(
            name: "Afterglow",
            bg: 0x212121, fg: 0xd0d0d0, cursor: 0xd0d0d0, cursorText: 0x151515, selBg: 0x303030, selFg: 0xd0d0d0,
            p0: 0x151515, p1: 0xac4142, p2: 0x7e8e50, p3: 0xe5b567, p4: 0x6c99bb, p5: 0x9f4e85, p6: 0x7dd6cf, p7: 0xd0d0d0,
            p8: 0x505050, p9: 0xac4142, p10: 0x7e8e50, p11: 0xe5b567, p12: 0x6c99bb, p13: 0x9f4e85, p14: 0x7dd6cf, p15: 0xf5f5f5),
        PackedTerminalTheme(
            name: "Vesper",
            bg: 0x101010, fg: 0xffffff, cursor: 0xacb1ab, cursorText: 0xffffff, selBg: 0x988049, selFg: 0xb9beb8,
            p0: 0x101010, p1: 0xf5a191, p2: 0x90b99f, p3: 0xe6b99d, p4: 0xaca1cf, p5: 0xe29eca, p6: 0xea83a5, p7: 0xa0a0a0,
            p8: 0x7e7e7e, p9: 0xff8080, p10: 0x99ffe4, p11: 0xffc799, p12: 0xb9aeda, p13: 0xecaad6, p14: 0xf591b2, p15: 0xffffff),
        PackedTerminalTheme(
            name: "Apple System Colors Light",
            bg: 0xfeffff, fg: 0x000000, cursor: 0x98989d, cursorText: 0xffffff, selBg: 0xabd8ff, selFg: 0x000000,
            p0: 0x1a1a1a, p1: 0xcc372e, p2: 0x26a439, p3: 0xcdac08, p4: 0x0869cb, p5: 0x9647bf, p6: 0x479ec2, p7: 0x98989d,
            p8: 0x464646, p9: 0xff453a, p10: 0x32d74b, p11: 0xe5bc00, p12: 0x0a84ff, p13: 0xbf5af2, p14: 0x69c9f2, p15: 0xffffff),
        PackedTerminalTheme(
            name: "Apple System Colors",
            bg: 0x1e1e1e, fg: 0xffffff, cursor: 0x98989d, cursorText: 0xffffff, selBg: 0x3f638b, selFg: 0xffffff,
            p0: 0x1a1a1a, p1: 0xcc372e, p2: 0x26a439, p3: 0xcdac08, p4: 0x0869cb, p5: 0x9647bf, p6: 0x479ec2, p7: 0x98989d,
            p8: 0x464646, p9: 0xff453a, p10: 0x32d74b, p11: 0xffd60a, p12: 0x0a84ff, p13: 0xbf5af2, p14: 0x76d6ff, p15: 0xffffff),
        PackedTerminalTheme(
            name: "Dracula",
            bg: 0x282a36, fg: 0xf8f8f2, cursor: 0xf8f8f2, cursorText: 0x282a36, selBg: 0x44475a, selFg: 0xffffff,
            p0: 0x21222c, p1: 0xff5555, p2: 0x50fa7b, p3: 0xf1fa8c, p4: 0xbd93f9, p5: 0xff79c6, p6: 0x8be9fd, p7: 0xf8f8f2,
            p8: 0x6272a4, p9: 0xff6e6e, p10: 0x69ff94, p11: 0xffffa5, p12: 0xd6acff, p13: 0xff92df, p14: 0xa4ffff, p15: 0xffffff),
        PackedTerminalTheme(
            name: "iTerm2 Solarized Light",
            bg: 0xfdf6e3, fg: 0x657b83, cursor: 0x657b83, cursorText: 0xeee8d5, selBg: 0xeee8d5, selFg: 0x586e75,
            p0: 0x073642, p1: 0xdc322f, p2: 0x859900, p3: 0xb58900, p4: 0x268bd2, p5: 0xd33682, p6: 0x2aa198, p7: 0xbbb5a2,
            p8: 0x002b36, p9: 0xcb4b16, p10: 0x586e75, p11: 0x657b83, p12: 0x839496, p13: 0x6c71c4, p14: 0x93a1a1, p15: 0xfdf6e3),
        PackedTerminalTheme(
            name: "iTerm2 Solarized Dark",
            bg: 0x002b36, fg: 0x839496, cursor: 0x839496, cursorText: 0x073642, selBg: 0x073642, selFg: 0x93a1a1,
            p0: 0x073642, p1: 0xdc322f, p2: 0x859900, p3: 0xb58900, p4: 0x268bd2, p5: 0xd33682, p6: 0x2aa198, p7: 0xeee8d5,
            p8: 0x335e69, p9: 0xcb4b16, p10: 0x586e75, p11: 0x657b83, p12: 0x839496, p13: 0x6c71c4, p14: 0x93a1a1, p15: 0xfdf6e3),
        PackedTerminalTheme(
            name: "Catppuccin Latte",
            bg: 0xeff1f5, fg: 0x4c4f69, cursor: 0xdc8a78, cursorText: 0xeff1f5, selBg: 0xacb0be, selFg: 0x4c4f69,
            p0: 0x5c5f77, p1: 0xd20f39, p2: 0x40a02b, p3: 0xdf8e1d, p4: 0x1e66f5, p5: 0xea76cb, p6: 0x179299, p7: 0xacb0be,
            p8: 0x6c6f85, p9: 0xde293e, p10: 0x49af3d, p11: 0xeea02d, p12: 0x456eff, p13: 0xfe85d8, p14: 0x2d9fa8, p15: 0xbcc0cc),
        PackedTerminalTheme(
            name: "Catppuccin Mocha",
            bg: 0x1e1e2e, fg: 0xcdd6f4, cursor: 0xf5e0dc, cursorText: 0x1e1e2e, selBg: 0x585b70, selFg: 0xcdd6f4,
            p0: 0x45475a, p1: 0xf38ba8, p2: 0xa6e3a1, p3: 0xf9e2af, p4: 0x89b4fa, p5: 0xf5c2e7, p6: 0x94e2d5, p7: 0xa6adc8,
            p8: 0x585b70, p9: 0xf37799, p10: 0x89d88b, p11: 0xebd391, p12: 0x74a8fc, p13: 0xf2aede, p14: 0x6bd7ca, p15: 0xbac2de),
        PackedTerminalTheme(
            name: "TokyoNight Day",
            bg: 0xe1e2e7, fg: 0x3760bf, cursor: 0x3760bf, cursorText: 0xe1e2e7, selBg: 0x99a7df, selFg: 0x3760bf,
            p0: 0xe9e9ed, p1: 0xf52a65, p2: 0x587539, p3: 0x8c6c3e, p4: 0x2e7de9, p5: 0x9854f1, p6: 0x007197, p7: 0x6172b0,
            p8: 0xa1a6c5, p9: 0xf52a65, p10: 0x587539, p11: 0x8c6c3e, p12: 0x2e7de9, p13: 0x9854f1, p14: 0x007197, p15: 0x3760bf),
        PackedTerminalTheme(
            name: "TokyoNight Night",
            bg: 0x1a1b26, fg: 0xc0caf5, cursor: 0xc0caf5, cursorText: 0x1a1b26, selBg: 0x283457, selFg: 0xc0caf5,
            p0: 0x15161e, p1: 0xf7768e, p2: 0x9ece6a, p3: 0xe0af68, p4: 0x7aa2f7, p5: 0xbb9af7, p6: 0x7dcfff, p7: 0xa9b1d6,
            p8: 0x414868, p9: 0xf7768e, p10: 0x9ece6a, p11: 0xe0af68, p12: 0x7aa2f7, p13: 0xbb9af7, p14: 0x7dcfff, p15: 0xc0caf5),
        PackedTerminalTheme(
            name: "Gruvbox Light",
            bg: 0xfbf1c7, fg: 0x3c3836, cursor: 0x3c3836, cursorText: 0xfbf1c7, selBg: 0x3c3836, selFg: 0xfbf1c7,
            p0: 0xfbf1c7, p1: 0xcc241d, p2: 0x98971a, p3: 0xd79921, p4: 0x458588, p5: 0xb16286, p6: 0x689d6a, p7: 0x7c6f64,
            p8: 0x928374, p9: 0x9d0006, p10: 0x79740e, p11: 0xb57614, p12: 0x076678, p13: 0x8f3f71, p14: 0x427b58, p15: 0x3c3836),
        PackedTerminalTheme(
            name: "Gruvbox Dark",
            bg: 0x282828, fg: 0xebdbb2, cursor: 0xebdbb2, cursorText: 0x282828, selBg: 0x665c54, selFg: 0xebdbb2,
            p0: 0x282828, p1: 0xcc241d, p2: 0x98971a, p3: 0xd79921, p4: 0x458588, p5: 0xb16286, p6: 0x689d6a, p7: 0xa89984,
            p8: 0x928374, p9: 0xfb4934, p10: 0xb8bb26, p11: 0xfabd2f, p12: 0x83a598, p13: 0xd3869b, p14: 0x8ec07c, p15: 0xebdbb2),
        PackedTerminalTheme(
            name: "Nord Light",
            bg: 0xe5e9f0, fg: 0x414858, cursor: 0x7bb3c3, cursorText: 0x3b4252, selBg: 0xd8dee9, selFg: 0x4c556a,
            p0: 0x3b4252, p1: 0xbf616a, p2: 0x96b17f, p3: 0xc5a565, p4: 0x81a1c1, p5: 0xb48ead, p6: 0x7bb3c3, p7: 0xa5abb6,
            p8: 0x4c566a, p9: 0xbf616a, p10: 0x96b17f, p11: 0xc5a565, p12: 0x81a1c1, p13: 0xb48ead, p14: 0x82afae, p15: 0xeceff4),
        PackedTerminalTheme(
            name: "Nord",
            bg: 0x2e3440, fg: 0xd8dee9, cursor: 0xeceff4, cursorText: 0x282828, selBg: 0xeceff4, selFg: 0x4c566a,
            p0: 0x3b4252, p1: 0xbf616a, p2: 0xa3be8c, p3: 0xebcb8b, p4: 0x81a1c1, p5: 0xb48ead, p6: 0x88c0d0, p7: 0xe5e9f0,
            p8: 0x596377, p9: 0xbf616a, p10: 0xa3be8c, p11: 0xebcb8b, p12: 0x81a1c1, p13: 0xb48ead, p14: 0x8fbcbb, p15: 0xeceff4),
        PackedTerminalTheme(
            name: "Monokai Pro Light",
            bg: 0xfaf4f2, fg: 0x29242a, cursor: 0x706b6e, cursorText: 0xa39ea1, selBg: 0xbfb9ba, selFg: 0x29242a,
            p0: 0xfaf4f2, p1: 0xe14775, p2: 0x269d69, p3: 0xcc7a0a, p4: 0xe16032, p5: 0x7058be, p6: 0x1c8ca8, p7: 0x29242a,
            p8: 0xa59fa0, p9: 0xe14775, p10: 0x269d69, p11: 0xcc7a0a, p12: 0xe16032, p13: 0x7058be, p14: 0x1c8ca8, p15: 0x29242a),
        PackedTerminalTheme(
            name: "Monokai Pro",
            bg: 0x2d2a2e, fg: 0xfcfcfa, cursor: 0xc1c0c0, cursorText: 0x8e8d8d, selBg: 0x5b595c, selFg: 0xfcfcfa,
            p0: 0x2d2a2e, p1: 0xff6188, p2: 0xa9dc76, p3: 0xffd866, p4: 0xfc9867, p5: 0xab9df2, p6: 0x78dce8, p7: 0xfcfcfa,
            p8: 0x727072, p9: 0xff6188, p10: 0xa9dc76, p11: 0xffd866, p12: 0xfc9867, p13: 0xab9df2, p14: 0x78dce8, p15: 0xfcfcfa),
        PackedTerminalTheme(
            name: "Rose Pine Dawn",
            bg: 0xfaf4ed, fg: 0x575279, cursor: 0x575279, cursorText: 0xfaf4ed, selBg: 0xdfdad9, selFg: 0x575279,
            p0: 0xf2e9e1, p1: 0xb4637a, p2: 0x286983, p3: 0xea9d34, p4: 0x56949f, p5: 0x907aa9, p6: 0xd7827e, p7: 0x575279,
            p8: 0x9893a5, p9: 0xb4637a, p10: 0x286983, p11: 0xea9d34, p12: 0x56949f, p13: 0x907aa9, p14: 0xd7827e, p15: 0x575279),
        PackedTerminalTheme(
            name: "Rose Pine",
            bg: 0x191724, fg: 0xe0def4, cursor: 0xe0def4, cursorText: 0x191724, selBg: 0x403d52, selFg: 0xe0def4,
            p0: 0x26233a, p1: 0xeb6f92, p2: 0x31748f, p3: 0xf6c177, p4: 0x9ccfd8, p5: 0xc4a7e7, p6: 0xebbcba, p7: 0xe0def4,
            p8: 0x6e6a86, p9: 0xeb6f92, p10: 0x31748f, p11: 0xf6c177, p12: 0x9ccfd8, p13: 0xc4a7e7, p14: 0xebbcba, p15: 0xe0def4),
        PackedTerminalTheme(
            name: "Ayu Light",
            bg: 0xf8f9fa, fg: 0x5c6166, cursor: 0xffaa33, cursorText: 0xf8f9fa, selBg: 0x035bd6, selFg: 0xf8f9fa,
            p0: 0x000000, p1: 0xea6c6d, p2: 0x6cbf43, p3: 0xeca944, p4: 0x3199e1, p5: 0x9e75c7, p6: 0x46ba94, p7: 0xbababa,
            p8: 0x686868, p9: 0xf07171, p10: 0x86b300, p11: 0xf2ae49, p12: 0x399ee6, p13: 0xa37acc, p14: 0x4cbf99, p15: 0xd1d1d1),
        PackedTerminalTheme(
            name: "Ayu",
            bg: 0x0b0e14, fg: 0xbfbdb6, cursor: 0xe6b450, cursorText: 0x0b0e14, selBg: 0x409fff, selFg: 0x0b0e14,
            p0: 0x11151c, p1: 0xea6c73, p2: 0x7fd962, p3: 0xf9af4f, p4: 0x53bdfa, p5: 0xcda1fa, p6: 0x90e1c6, p7: 0xc7c7c7,
            p8: 0x686868, p9: 0xf07178, p10: 0xaad94c, p11: 0xffb454, p12: 0x59c2ff, p13: 0xd2a6ff, p14: 0x95e6cb, p15: 0xffffff),
        PackedTerminalTheme(
            name: "One Half Light",
            bg: 0xfafafa, fg: 0x383a42, cursor: 0xa5b4e5, cursorText: 0x383a42, selBg: 0xbfceff, selFg: 0x383a42,
            p0: 0x383a42, p1: 0xe45649, p2: 0x50a14f, p3: 0xc18401, p4: 0x0184bc, p5: 0xa626a4, p6: 0x0997b3, p7: 0xbababa,
            p8: 0x4f525e, p9: 0xe06c75, p10: 0x98c379, p11: 0xd8b36e, p12: 0x61afef, p13: 0xc678dd, p14: 0x56b6c2, p15: 0xffffff),
        PackedTerminalTheme(
            name: "One Half Dark",
            bg: 0x282c34, fg: 0xdcdfe4, cursor: 0xa3b3cc, cursorText: 0xe9ecf1, selBg: 0x474e5d, selFg: 0xdcdfe4,
            p0: 0x282c34, p1: 0xe06c75, p2: 0x98c379, p3: 0xe5c07b, p4: 0x61afef, p5: 0xc678dd, p6: 0x56b6c2, p7: 0xdcdfe4,
            p8: 0x5d677a, p9: 0xe06c75, p10: 0x98c379, p11: 0xe5c07b, p12: 0x61afef, p13: 0xc678dd, p14: 0x56b6c2, p15: 0xdcdfe4),
        PackedTerminalTheme(
            name: "Kanagawa Lotus",
            bg: 0xf2ecbc, fg: 0x545464, cursor: 0x43436c, cursorText: 0xf2ecbc, selBg: 0x545464, selFg: 0xf2ecbc,
            p0: 0x1f1f28, p1: 0xc84053, p2: 0x6f894e, p3: 0x77713f, p4: 0x4d699b, p5: 0xb35b79, p6: 0x597b75, p7: 0x545464,
            p8: 0x8a8980, p9: 0xd7474b, p10: 0x6e915f, p11: 0x836f4a, p12: 0x6693bf, p13: 0x624c83, p14: 0x5e857a, p15: 0x43436c),
        PackedTerminalTheme(
            name: "Kanagawa Wave",
            bg: 0x1f1f28, fg: 0xdcd7ba, cursor: 0xdcd7ba, cursorText: 0x1f1f28, selBg: 0xdcd7ba, selFg: 0x1f1f28,
            p0: 0x090618, p1: 0xc34043, p2: 0x76946a, p3: 0xc0a36e, p4: 0x7e9cd8, p5: 0x957fb8, p6: 0x6a9589, p7: 0xc8c093,
            p8: 0x727169, p9: 0xe82424, p10: 0x98bb6c, p11: 0xe6c384, p12: 0x7fb4ca, p13: 0x938aa9, p14: 0x7aa89f, p15: 0xdcd7ba),
        PackedTerminalTheme(
            name: "Everforest Light Med",
            bg: 0xefebd4, fg: 0x5c6a72, cursor: 0xf57d26, cursorText: 0xeaedc8, selBg: 0xeaedc8, selFg: 0x5c6a72,
            p0: 0x7a8478, p1: 0xe67e80, p2: 0x9ab373, p3: 0xc1a266, p4: 0x7fbbb3, p5: 0xd699b6, p6: 0x83c092, p7: 0xb2af9f,
            p8: 0xa6b0a0, p9: 0xf85552, p10: 0x8da101, p11: 0xdfa000, p12: 0x3a94c5, p13: 0xdf69ba, p14: 0x35a77c, p15: 0xfffbef),
        PackedTerminalTheme(
            name: "Everforest Dark Hard",
            bg: 0x1e2326, fg: 0xd3c6aa, cursor: 0xe69875, cursorText: 0x4c3743, selBg: 0x4c3743, selFg: 0xd3c6aa,
            p0: 0x7a8478, p1: 0xe67e80, p2: 0xa7c080, p3: 0xdbbc7f, p4: 0x7fbbb3, p5: 0xd699b6, p6: 0x83c092, p7: 0xf2efdf,
            p8: 0xa6b0a0, p9: 0xf85552, p10: 0x8da101, p11: 0xdfa000, p12: 0x3a94c5, p13: 0xdf69ba, p14: 0x35a77c, p15: 0xfffbef),
        PackedTerminalTheme(
            name: "GitHub Light Default",
            bg: 0xffffff, fg: 0x1f2328, cursor: 0x0969da, cursorText: 0x3c9cff, selBg: 0x1f2328, selFg: 0xffffff,
            p0: 0x24292f, p1: 0xcf222e, p2: 0x116329, p3: 0x4d2d00, p4: 0x0969da, p5: 0x8250df, p6: 0x1b7c83, p7: 0x6e7781,
            p8: 0x57606a, p9: 0xa40e26, p10: 0x1a7f37, p11: 0x633c01, p12: 0x218bff, p13: 0xa475f9, p14: 0x3192aa, p15: 0x8c959f),
        PackedTerminalTheme(
            name: "GitHub Dark Default",
            bg: 0x0d1117, fg: 0xe6edf3, cursor: 0x2f81f7, cursorText: 0x6fc1ff, selBg: 0xe6edf3, selFg: 0x0d1117,
            p0: 0x484f58, p1: 0xff7b72, p2: 0x3fb950, p3: 0xd29922, p4: 0x58a6ff, p5: 0xbc8cff, p6: 0x39c5cf, p7: 0xb1bac4,
            p8: 0x6e7681, p9: 0xffa198, p10: 0x56d364, p11: 0xe3b341, p12: 0x79c0ff, p13: 0xd2a8ff, p14: 0x56d4dd, p15: 0xffffff),
        PackedTerminalTheme(
            name: "Night Owlish Light",
            bg: 0xffffff, fg: 0x403f53, cursor: 0x403f53, cursorText: 0xfbfbfb, selBg: 0xf2f2f2, selFg: 0x403f53,
            p0: 0x011627, p1: 0xd3423e, p2: 0x2aa298, p3: 0xdaaa01, p4: 0x4876d6, p5: 0x403f53, p6: 0x08916a, p7: 0x7a8181,
            p8: 0x7a8181, p9: 0xf76e6e, p10: 0x49d0c5, p11: 0xdac26b, p12: 0x5ca7e4, p13: 0x697098, p14: 0x00c990, p15: 0x989fb1),
        PackedTerminalTheme(
            name: "Night Owl",
            bg: 0x011627, fg: 0xd6deeb, cursor: 0x7e57c2, cursorText: 0xffffff, selBg: 0x5f7e97, selFg: 0xdfe5ee,
            p0: 0x011627, p1: 0xef5350, p2: 0x22da6e, p3: 0xaddb67, p4: 0x82aaff, p5: 0xc792ea, p6: 0x21c7a8, p7: 0xffffff,
            p8: 0x575656, p9: 0xef5350, p10: 0x22da6e, p11: 0xffeb95, p12: 0x82aaff, p13: 0xc792ea, p14: 0x7fdbca, p15: 0xffffff),
        PackedTerminalTheme(
            name: "Iceberg Light",
            bg: 0xe8e9ec, fg: 0x33374c, cursor: 0x33374c, cursorText: 0xe8e9ec, selBg: 0x33374c, selFg: 0xe8e9ec,
            p0: 0xdcdfe7, p1: 0xcc517a, p2: 0x668e3d, p3: 0xc57339, p4: 0x2d539e, p5: 0x7759b4, p6: 0x3f83a6, p7: 0x33374c,
            p8: 0x8389a3, p9: 0xcc3768, p10: 0x598030, p11: 0xb6662d, p12: 0x22478e, p13: 0x6845ad, p14: 0x327698, p15: 0x262a3f),
        PackedTerminalTheme(
            name: "Iceberg Dark",
            bg: 0x161821, fg: 0xc6c8d1, cursor: 0xc6c8d1, cursorText: 0x161821, selBg: 0xc6c8d1, selFg: 0x161821,
            p0: 0x1e2132, p1: 0xe27878, p2: 0xb4be82, p3: 0xe2a478, p4: 0x84a0c6, p5: 0xa093c7, p6: 0x89b8c2, p7: 0xc6c8d1,
            p8: 0x6b7089, p9: 0xe98989, p10: 0xc0ca8e, p11: 0xe9b189, p12: 0x91acd1, p13: 0xada0d3, p14: 0x95c4ce, p15: 0xd2d4de),
        PackedTerminalTheme(
            name: "Flexoki Light",
            bg: 0xfffcf0, fg: 0x100f0f, cursor: 0x100f0f, cursorText: 0xfffcf0, selBg: 0xcecdc3, selFg: 0x100f0f,
            p0: 0x100f0f, p1: 0xaf3029, p2: 0x66800b, p3: 0xad8301, p4: 0x205ea6, p5: 0xa02f6f, p6: 0x24837b, p7: 0x6f6e69,
            p8: 0xb7b5ac, p9: 0xd14d41, p10: 0x879a39, p11: 0xd0a215, p12: 0x4385be, p13: 0xce5d97, p14: 0x3aa99f, p15: 0xcecdc3),
        PackedTerminalTheme(
            name: "Flexoki Dark",
            bg: 0x100f0f, fg: 0xcecdc3, cursor: 0xcecdc3, cursorText: 0x100f0f, selBg: 0x403e3c, selFg: 0xcecdc3,
            p0: 0x100f0f, p1: 0xd14d41, p2: 0x879a39, p3: 0xd0a215, p4: 0x4385be, p5: 0xce5d97, p6: 0x3aa99f, p7: 0x878580,
            p8: 0x575653, p9: 0xaf3029, p10: 0x66800b, p11: 0xad8301, p12: 0x205ea6, p13: 0xa02f6f, p14: 0x24837b, p15: 0xcecdc3),
        PackedTerminalTheme(
            name: "Selenized Light",
            bg: 0xfbf3db, fg: 0x53676d, cursor: 0x53676d, cursorText: 0xfbf3db, selBg: 0xece3cc, selFg: 0x00978a,
            p0: 0xece3cc, p1: 0xd2212d, p2: 0x489100, p3: 0xad8900, p4: 0x0072d4, p5: 0xca4898, p6: 0x009c8f, p7: 0x53676d,
            p8: 0x909995, p9: 0xcc1729, p10: 0x428b00, p11: 0xa78300, p12: 0x006dce, p13: 0xc44392, p14: 0x00978a, p15: 0x3a4d53),
        PackedTerminalTheme(
            name: "Selenized Dark",
            bg: 0x103c48, fg: 0xadbcbc, cursor: 0xadbcbc, cursorText: 0x103c48, selBg: 0x184956, selFg: 0x53d6c7,
            p0: 0x184956, p1: 0xfa5750, p2: 0x75b938, p3: 0xdbb32d, p4: 0x4695f7, p5: 0xf275be, p6: 0x41c7b9, p7: 0xadbcbc,
            p8: 0x72898f, p9: 0xff665c, p10: 0x84c747, p11: 0xebc13d, p12: 0x58a3ff, p13: 0xff84cd, p14: 0x53d6c7, p15: 0xcad8d9),
        PackedTerminalTheme(
            name: "Modus Operandi",
            bg: 0xffffff, fg: 0x000000, cursor: 0x000000, cursorText: 0xffffff, selBg: 0xbdbdbd, selFg: 0x000000,
            p0: 0x000000, p1: 0xa60000, p2: 0x006800, p3: 0x6f5500, p4: 0x0031a9, p5: 0x721045, p6: 0x005e8b, p7: 0xa6a6a6,
            p8: 0x595959, p9: 0x972500, p10: 0x00663f, p11: 0x884900, p12: 0x3548cf, p13: 0x531ab6, p14: 0x005f5f, p15: 0x595959),
        PackedTerminalTheme(
            name: "Modus Vivendi",
            bg: 0x000000, fg: 0xffffff, cursor: 0xffffff, cursorText: 0x000000, selBg: 0x5a5a5a, selFg: 0xffffff,
            p0: 0x000000, p1: 0xff5f59, p2: 0x44bc44, p3: 0xd0bc00, p4: 0x2fafff, p5: 0xfeacd0, p6: 0x00d3d0, p7: 0xa6a6a6,
            p8: 0x595959, p9: 0xff7f9f, p10: 0x00c06f, p11: 0xfec43f, p12: 0x79a8ff, p13: 0xb6a0ff, p14: 0x6ae4b9, p15: 0xffffff),
        PackedTerminalTheme(
            name: "Tomorrow",
            bg: 0xffffff, fg: 0x4d4d4c, cursor: 0x4d4d4c, cursorText: 0xffffff, selBg: 0xd6d6d6, selFg: 0x4d4d4c,
            p0: 0x000000, p1: 0xc82829, p2: 0x718c00, p3: 0xeab700, p4: 0x4271ae, p5: 0x8959a8, p6: 0x3e999f, p7: 0xbfbfbf,
            p8: 0x000000, p9: 0xc82829, p10: 0x718c00, p11: 0xeab700, p12: 0x4271ae, p13: 0x8959a8, p14: 0x3e999f, p15: 0xffffff),
        PackedTerminalTheme(
            name: "Tomorrow Night",
            bg: 0x1d1f21, fg: 0xc5c8c6, cursor: 0xc5c8c6, cursorText: 0x1d1f21, selBg: 0x373b41, selFg: 0xc5c8c6,
            p0: 0x000000, p1: 0xcc6666, p2: 0xb5bd68, p3: 0xf0c674, p4: 0x81a2be, p5: 0xb294bb, p6: 0x8abeb7, p7: 0xffffff,
            p8: 0x4c4c4c, p9: 0xcc6666, p10: 0xb5bd68, p11: 0xf0c674, p12: 0x81a2be, p13: 0xb294bb, p14: 0x8abeb7, p15: 0xffffff),
        PackedTerminalTheme(
            name: "Melange Light",
            bg: 0xf1f1f1, fg: 0x54433a, cursor: 0x54433a, cursorText: 0xf1f1f1, selBg: 0x54433a, selFg: 0xd9d3ce,
            p0: 0xe9e1db, p1: 0xc77b8b, p2: 0x6e9b72, p3: 0xbc5c00, p4: 0x7892bd, p5: 0xbe79bb, p6: 0x739797, p7: 0x7d6658,
            p8: 0xa98a78, p9: 0xbf0021, p10: 0x3a684a, p11: 0xa06d00, p12: 0x465aa4, p13: 0x904180, p14: 0x3d6568, p15: 0x54433a),
        PackedTerminalTheme(
            name: "Melange Dark",
            bg: 0x292522, fg: 0xece1d7, cursor: 0xece1d7, cursorText: 0x292522, selBg: 0xece1d7, selFg: 0x403a36,
            p0: 0x34302c, p1: 0xbd8183, p2: 0x78997a, p3: 0xe49b5d, p4: 0x7f91b2, p5: 0xb380b0, p6: 0x7b9695, p7: 0xc1a78e,
            p8: 0x867462, p9: 0xd47766, p10: 0x85b695, p11: 0xebc06d, p12: 0xa3a9ce, p13: 0xcf9bc2, p14: 0x89b3b6, p15: 0xece1d7),
        PackedTerminalTheme(
            name: "Zenbones Light",
            bg: 0xf0edec, fg: 0x2c363c, cursor: 0x2c363c, cursorText: 0xf0edec, selBg: 0xcbd9e3, selFg: 0x2c363c,
            p0: 0xf0edec, p1: 0xa8334c, p2: 0x4f6c31, p3: 0x944927, p4: 0x286486, p5: 0x88507d, p6: 0x3b8992, p7: 0x2c363c,
            p8: 0xb5a7a0, p9: 0x94253e, p10: 0x3f5a22, p11: 0x803d1c, p12: 0x1d5573, p13: 0x7b3b70, p14: 0x2b747c, p15: 0x4f5e68),
        PackedTerminalTheme(
            name: "Zenbones Dark",
            bg: 0x1c1917, fg: 0xb4bdc3, cursor: 0xc4cacf, cursorText: 0x1c1917, selBg: 0x3d4042, selFg: 0xb4bdc3,
            p0: 0x1c1917, p1: 0xde6e7c, p2: 0x819b69, p3: 0xb77e64, p4: 0x6099c0, p5: 0xb279a7, p6: 0x66a5ad, p7: 0xb4bdc3,
            p8: 0x4d4540, p9: 0xe8838f, p10: 0x8bae68, p11: 0xd68c67, p12: 0x61abda, p13: 0xcf86c1, p14: 0x65b8c1, p15: 0x888f94),
        PackedTerminalTheme(
            name: "Atom One Dark",
            bg: 0x21252b, fg: 0xabb2bf, cursor: 0xabb2bf, cursorText: 0x21252b, selBg: 0x323844, selFg: 0xabb2bf,
            p0: 0x21252b, p1: 0xe06c75, p2: 0x98c379, p3: 0xe5c07b, p4: 0x61afef, p5: 0xc678dd, p6: 0x56b6c2, p7: 0xabb2bf,
            p8: 0x767676, p9: 0xe06c75, p10: 0x98c379, p11: 0xe5c07b, p12: 0x61afef, p13: 0xc678dd, p14: 0x56b6c2, p15: 0xabb2bf),
        PackedTerminalTheme(
            name: "Snazzy",
            bg: 0x1e1f29, fg: 0xebece6, cursor: 0xe4e4e4, cursorText: 0xa9a9a9, selBg: 0x81aec6, selFg: 0x000000,
            p0: 0x000000, p1: 0xfc4346, p2: 0x50fb7c, p3: 0xf0fb8c, p4: 0x49baff, p5: 0xfc4cb4, p6: 0x8be9fe, p7: 0xededec,
            p8: 0x555555, p9: 0xfc4346, p10: 0x50fb7c, p11: 0xf0fb8c, p12: 0x49baff, p13: 0xfc4cb4, p14: 0x8be9fe, p15: 0xededec),
        PackedTerminalTheme(
            name: "Oceanic Next",
            bg: 0x162c35, fg: 0xc0c5ce, cursor: 0xc0c5ce, cursorText: 0x1b2b34, selBg: 0x4f5b66, selFg: 0xc0c5ce,
            p0: 0x162c35, p1: 0xec5f67, p2: 0x99c794, p3: 0xfac863, p4: 0x6699cc, p5: 0xc594c5, p6: 0x5fb3b3, p7: 0xffffff,
            p8: 0x65737e, p9: 0xec5f67, p10: 0x99c794, p11: 0xfac863, p12: 0x6699cc, p13: 0xc594c5, p14: 0x5fb3b3, p15: 0xffffff),
        PackedTerminalTheme(
            name: "Poimandres",
            bg: 0x1a1e28, fg: 0xa6accd, cursor: 0xffffff, cursorText: 0x1a1e29, selBg: 0xa6accd, selFg: 0xffffff,
            p0: 0x1a1e28, p1: 0xd0679d, p2: 0x5de4c7, p3: 0xfffac2, p4: 0x89ddff, p5: 0xfcc5e9, p6: 0xadd7ff, p7: 0xffffff,
            p8: 0xa6accd, p9: 0xd0679d, p10: 0x5de4c7, p11: 0xfffac2, p12: 0xadd7ff, p13: 0xfae4fc, p14: 0x89ddff, p15: 0xffffff),
        PackedTerminalTheme(
            name: "Horizon",
            bg: 0x1c1e26, fg: 0xd5d8da, cursor: 0x6c6f93, cursorText: 0x9fa2c6, selBg: 0x6c6f93, selFg: 0x1c1e26,
            p0: 0x000000, p1: 0xe95678, p2: 0x29d398, p3: 0xfab795, p4: 0x26bbd9, p5: 0xee64ac, p6: 0x59e1e3, p7: 0xe5e5e5,
            p8: 0x666666, p9: 0xec6a88, p10: 0x3fdaa4, p11: 0xfbc3a7, p12: 0x3fc4de, p13: 0xf075b5, p14: 0x6be4e6, p15: 0xe5e5e5),
        PackedTerminalTheme(
            name: "Zenburn",
            bg: 0x3f3f3f, fg: 0xdcdccc, cursor: 0x73635a, cursorText: 0x000000, selBg: 0x21322f, selFg: 0xc2d87a,
            p0: 0x4d4d4d, p1: 0x7d5d5d, p2: 0x60b48a, p3: 0xf0dfaf, p4: 0x5d6d7d, p5: 0xdc8cc3, p6: 0x8cd0d3, p7: 0xdcdccc,
            p8: 0x709080, p9: 0xdca3a3, p10: 0xc3bf9f, p11: 0xe0cf9f, p12: 0x94bff3, p13: 0xec93d3, p14: 0x93e0e3, p15: 0xffffff),
    ]
}

/// A theme's colors in the `#rrggbb` form a herdr-core attach reports.
struct TerminalThemeColors: Sendable, Equatable {
    let foreground: String?
    let background: String?
    let cursor: String?

    init(_ definition: TerminalThemeDefinition) {
        foreground = Self.normalized(definition.foreground)
        background = Self.normalized(definition.background)
        cursor = definition.cursorColor.flatMap(Self.normalized)
    }

    init(packed: PackedTerminalTheme) {
        foreground = "#" + PackedTerminalTheme.hex(packed.fg)
        background = "#" + PackedTerminalTheme.hex(packed.bg)
        cursor = packed.cursor == PackedTerminalTheme.absent ? nil : "#" + PackedTerminalTheme.hex(packed.cursor)
    }

    private static func normalized(_ hex: String) -> String? {
        var digits = hex.trimmingCharacters(in: .whitespaces).lowercased()
        if digits.hasPrefix("#") { digits.removeFirst() }
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + digits
    }
}

/// Two independent theme slots, one per system appearance. A paired option in
/// a slot contributes the half matching that slot; a single dark option in the
/// light slot is how "dark terminal even in Light Mode" is expressed.
@MainActor
@Observable
final class TerminalThemeSettings {
    /// Pre-slot releases persisted a single selection under this key; it seeds
    /// both slots on first launch so the rendered pair does not change.
    private static let legacyDefaultsKey = "terminal-theme"
    private static let lightDefaultsKey = "terminal-theme-light"
    private static let darkDefaultsKey = "terminal-theme-dark"
    /// A slot nobody chose shows a theme as light or dark as its appearance,
    /// so an untouched app is lit as the system is (ADR 0042).
    static let defaultLightSelection = TerminalThemeOption.followSystem
    static let defaultDarkSelection = TerminalThemeOption.vesper

    private(set) var lightSelection: TerminalThemeOption
    private(set) var darkSelection: TerminalThemeOption
    @ObservationIgnored private nonisolated(unsafe) let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let legacy =
            defaults.string(forKey: Self.legacyDefaultsKey)
            .flatMap(TerminalThemeOption.init(rawValue:))
        lightSelection =
            defaults.string(forKey: Self.lightDefaultsKey)
            .flatMap(TerminalThemeOption.init(rawValue:)) ?? legacy ?? Self.defaultLightSelection
        darkSelection =
            defaults.string(forKey: Self.darkDefaultsKey)
            .flatMap(TerminalThemeOption.init(rawValue:)) ?? legacy ?? Self.defaultDarkSelection
    }

    /// What a terminal shows: `appearance`'s slot in both halves, so a
    /// terminal drawn in the other appearance (a dark theme for Light Mode
    /// darkens the app) still shows that slot's theme.
    func terminalTheme(for appearance: ColorScheme) -> TerminalTheme {
        selection(for: appearance).cachedTerminalTheme(isDark: appearance == .dark)
    }

    func selection(for colorScheme: ColorScheme) -> TerminalThemeOption {
        colorScheme == .dark ? darkSelection : lightSelection
    }

    /// The colors the terminal shows in this appearance.
    func colors(for colorScheme: ColorScheme) -> TerminalThemeColors? {
        selection(for: colorScheme).colors(isDark: colorScheme == .dark)
    }

    func select(_ option: TerminalThemeOption, for colorScheme: ColorScheme) {
        if colorScheme == .dark {
            guard option != darkSelection else { return }
            darkSelection = option
            defaults.set(option.rawValue, forKey: Self.darkDefaultsKey)
        } else {
            guard option != lightSelection else { return }
            lightSelection = option
            defaults.set(option.rawValue, forKey: Self.lightDefaultsKey)
        }
    }
}
