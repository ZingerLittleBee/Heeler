import CoreGraphics
import Foundation
import HeelerExtensionCore
import HeelerCore

package struct AgentKindMark: Equatable, Sendable {
    package let label: String
    package let artwork: Artwork?

    package struct Artwork: Hashable, Sendable {
        package let template: String
        package let art: String?
        package let tint: Tint?

        fileprivate init(_ kind: SupportedAgentKind, art: Bool = false, tint: Tint? = nil) {
            self.init(name: kind.rawValue, art: art, tint: tint)
        }

        fileprivate init(name: String, art: Bool = false, tint: Tint? = nil) {
            template = "AgentMark/\(name)"
            self.art = art ? "AgentArt/\(name)" : nil
            self.tint = tint
        }
    }

    package struct Tint: Hashable, Sendable {
        package let light: UInt32
        package let dark: UInt32

        package init(_ light: UInt32, dark: UInt32? = nil) {
            self.light = light
            self.dark = dark ?? light
        }
    }

    package init(kind: SupportedAgentKind) {
        label = AgentNotificationIdentity.kindLabel(kind.rawValue)
        artwork = Self.artwork(for: kind)
    }

    package init(kind: String) {
        label = AgentNotificationIdentity.kindLabel(kind)
        let normalized = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        artwork = SupportedAgentKind(rawValue: normalized).flatMap(Self.artwork(for:))
            ?? Self.artwork(forGenericKind: normalized)
    }

    package static let menuImageSize = CGSize(width: 28, height: 20)

    package var monogram: String { label.first.map { String($0).uppercased() } ?? "?" }

    package static func names(kind: String) -> Bool { AgentKindMark(kind: kind).artwork != nil }

    package static func artwork(for kind: SupportedAgentKind) -> Artwork? {
        switch kind {
        case .claude: Artwork(kind, art: true, tint: Tint(0xD97757))
        case .codex: Artwork(kind, art: true, tint: Tint(0x5B6CFF))
        case .gemini: Artwork(kind, art: true, tint: Tint(0x207CFE))
        case .amp: Artwork(kind, art: true, tint: Tint(0xF34E3F))
        case .antigravity: Artwork(kind, art: true, tint: Tint(0x3186FF))
        case .devin: Artwork(kind, art: true, tint: Tint(0x0294DE))
        case .kimi: Artwork(kind, tint: Tint(0x1783FF))
        case .kiro: Artwork(kind, art: true, tint: Tint(0x9046FF, dark: 0x9955FF))
        case .qwen: Artwork(kind, art: true, tint: Tint(0x6336E7, dark: 0x8866ED))
        case .qodercli: Artwork(kind, art: true, tint: Tint(0x20A646, dark: 0x2ADB5C))
        case .pi: Artwork(kind, art: true, tint: Tint(0x4D9ABF, dark: 0x5EB0D8))
        case .omp: Artwork(kind, art: true, tint: Tint(0x9B4DFF, dark: 0xAD6BFF))
        case .opencode, .cursor, .copilot, .cline, .grok, .kilo, .mastracode, .hermes:
            Artwork(kind)
        case .droid, .maki, .muse: nil
        }
    }

    private static func artwork(forGenericKind kind: String) -> Artwork? {
        switch kind {
        case "dsh-tui": Artwork(name: "dsh-tui", tint: Tint(0x4D6BFE))
        default: nil
        }
    }
}

