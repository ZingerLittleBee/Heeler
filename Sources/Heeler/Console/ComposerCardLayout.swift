import HeelerCore
import SwiftUI

struct ComposerCardLayout: Layout {
    enum Part: Equatable {
        case card
        case content
        case suggestions
    }

    struct PartKey: LayoutValueKey {
        static let defaultValue = Part.content
    }

    var suggestionOverlap: CGFloat = 0
    var suggestionTop: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        subviews.first { $0[PartKey.self] == .content }?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let suggestions = suggestionTop.map { max(0, bounds.height - $0) }
            ?? subviews.first { $0[PartKey.self] == .suggestions }?
            .sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height ?? 0
        let rise = suggestionTop == nil ? max(0, suggestions - suggestionOverlap) : 0
        let top = CGPoint(x: bounds.minX, y: bounds.minY - rise)
        for subview in subviews {
            switch subview[PartKey.self] {
            case .card:
                subview.place(
                    at: top, anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: bounds.height + rise))
            case .content:
                subview.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
            case .suggestions:
                subview.place(
                    at: CGPoint(x: top.x, y: top.y + (suggestionTop ?? 0)), anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: suggestions))
            }
        }
    }
}

struct ComposerSuggestionPlace: Equatable {
    static let minimumRoom: CGFloat = 56
    static let screenMargin: CGFloat = 4

    var room = CGFloat.infinity
    var isBelowText = false
}

extension EnvironmentValues {
    @Entry var composerSuggestionPlace = ComposerSuggestionPlace()
}

struct ComposerSuggestionPanel<Content: View>: View {
    let isBelowText: Bool
    let ceiling: CGFloat
    let coversCeiling: (Bool) -> Void
    @ViewBuilder let content: Content

    @Environment(\.themeColors) private var themeColors
    @State private var bottom: CGFloat?
    @State private var height: CGFloat?

    private static var comfortableRoom: CGFloat { 124 }

    private var isCramped: Bool {
        guard let bottom, !isBelowText else { return false }
        return bottom - ceiling < Self.comfortableRoom
    }

    private var room: CGFloat {
        if isBelowText { return height ?? 0 }
        guard let bottom else { return .infinity }
        return max(
            ComposerSuggestionPlace.minimumRoom,
            isCramped ? bottom - ComposerSuggestionPlace.screenMargin : bottom - ceiling)
    }

    var body: some View {
        content
            .environment(\.composerSuggestionPlace, ComposerSuggestionPlace(room: room, isBelowText: isBelowText))
            .frame(minHeight: isBelowText ? 0 : nil, maxHeight: isBelowText ? .infinity : nil, alignment: .top)
            .background {
                if isBelowText {
                    themeColors.background.overlay(ThemeVeil.card)
                }
            }
            .contentShape(.rect)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottom = $0 }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .onChange(of: isCramped, initial: true) { _, isCramped in coversCeiling(isCramped) }
            .onDisappear { coversCeiling(false) }
    }
}

struct ComposerSuggestionList<Accessory: View, Rows: View>: View {
    let title: LocalizedStringKey
    let dismissLabel: LocalizedStringKey
    let showsTitle: Bool
    let onDismiss: () -> Void
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let rows: Rows

    @Environment(\.composerSuggestionPlace) private var place
    @State private var listHeight = CGFloat.zero
    @State private var headerHeight = CGFloat.zero

    private static var maximumListHeight: CGFloat { 176 }
    private static var dividerRoom: CGFloat { 5 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if place.isBelowText { Divider() }
            if showsTitle {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(.secondary)
                    accessory
                    Spacer(minLength: 0)
                    dismissButton
                }
                .padding(.top, 10)
                .padding(.horizontal, 16)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            }
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) { rows }
                        .padding(.top, showsTitle || place.isBelowText ? 0 : 6)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                }
                .frame(height: visibleListHeight)
                .scrollBounceBehavior(.basedOnSize)
                if !showsTitle {
                    dismissButton
                        .padding(.top, 8)
                        .padding(.trailing, 16)
                }
            }
            if !place.isBelowText {
                Divider()
                    .padding(.top, 4)
            }
        }
    }

    private var visibleListHeight: CGFloat {
        max(0, min(listHeight, Self.maximumListHeight, place.room - (showsTitle ? headerHeight : 0) - Self.dividerRoom))
    }

    private var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28, alignment: .trailing)
                .contentShape(.rect.inset(by: -8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(dismissLabel))
    }
}
