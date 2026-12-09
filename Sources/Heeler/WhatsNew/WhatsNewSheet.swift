import SwiftUI
import HeelerCore

struct WhatsNewSheet: View {
    let highlights: [WhatsNewHighlight]
    let presentation: ConsoleSheetPresentation
    let onAction: @MainActor (WhatsNewAction) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selection: WhatsNewHighlight.ID?
    @State private var fittedHeight: CGFloat?
    @State private var measure = ConsoleSheetPageMeasure()

    private var currentIndex: Int {
        highlights.firstIndex { $0.id == selection } ?? 0
    }

    private var current: WhatsNewHighlight? {
        highlights.indices.contains(currentIndex) ? highlights[currentIndex] : nil
    }

    private var isLast: Bool { currentIndex >= highlights.count - 1 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                pages
                footer
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: PageGeometry.self) { geometry in
            PageGeometry(
                content: geometry.contentSize.height + geometry.contentInsets.top,
                bottomInset: geometry.contentInsets.bottom,
                isPlaced: geometry.containerSize.height > 0)
        } action: { _, page in
            let height = measure.height(
                content: page.content, bottomInset: page.bottomInset, isPlaced: page.isPlaced
            ).rounded(.up)
            if page.isPlaced, abs(height - (fittedHeight ?? 0)) >= 1 { fittedHeight = height }
        }
        .consoleSheetPage()
        .modifier(WhatsNewSheetSizing(presentation: presentation, fittedHeight: fittedHeight))
    }

    private var header: some View {
        HStack(alignment: .center) {
            Text("New in Heeler \(current?.version ?? "")", comment: "What's New sheet heading; the argument is a version number")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color(.tertiarySystemFill), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close"))
        }
        .padding(.horizontal, 24)
        .padding(.top, 18)
        .padding(.bottom, 14)
    }

    private var pages: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(highlights) { highlight in
                    WhatsNewPage(highlight: highlight, isActive: highlight.id == (selection ?? highlights.first?.id))
                        .padding(.horizontal, 24)
                        .containerRelativeFrame(.horizontal)
                        .id(highlight.id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $selection)
        .scrollIndicators(.hidden)
        .scrollDisabled(highlights.count < 2)
        .padding(.bottom, 20)
    }

    private var footer: some View {
        VStack(spacing: 18) {
            if highlights.count > 1 {
                WhatsNewPageDots(count: highlights.count, index: currentIndex)
            }
            HStack(spacing: 12) {
                if let action = current?.action {
                    Button {
                        onAction(action)
                    } label: {
                        Text(action.title).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                Button {
                    advance()
                } label: {
                    Text(isLast ? String(localized: "Done") : String(localized: "Next"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
    }

    private func advance() {
        guard !isLast else {
            dismiss()
            return
        }
        let next = highlights[currentIndex + 1].id
        withAnimation(.smooth) { selection = next }
    }

    private struct PageGeometry: Equatable {
        let content: CGFloat
        let bottomInset: CGFloat
        let isPlaced: Bool
    }
}

private struct WhatsNewSheetSizing: ViewModifier {
    let presentation: ConsoleSheetPresentation
    let fittedHeight: CGFloat?

    @ViewBuilder
    func body(content: Content) -> some View {
        switch presentation {
        case .form:
            content.modifier(ConsoleFittedFormModifier(presentation: presentation))
        case .inheritedSheet:
            let detent: PresentationDetent = fittedHeight.map { .height($0) } ?? .large
            content
                .presentationDetents([detent])
                .presentationDragIndicator(.hidden)
        }
    }
}

struct WhatsNewPage: View {
    let highlight: WhatsNewHighlight
    let isActive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WhatsNewMediaView(media: highlight.media, isActive: isActive, cornerRadius: 22)
            Text(highlight.title)
                .font(.title2.bold())
                .padding(.top, 20)
                .accessibilityAddTraits(.isHeader)
            Text(highlight.summary)
                .font(.body)
                .foregroundStyle(.secondary)
                .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct WhatsNewPageDots: View {
    let count: Int
    let index: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(0..<count, id: \.self) { dot in
                Circle()
                    .fill(Color(uiColor: dot == index ? .label : .tertiaryLabel))
                    .frame(width: 7, height: 7)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.smooth, value: index)
        .accessibilityElement()
        .accessibilityLabel(
            Text("Page \(index + 1) of \(count)", comment: "What's New: which highlight is shown"))
    }
}

struct WhatsNewPrompt: ViewModifier {
    static let settleDelay: Duration = .seconds(2)
    static let routedWindow: TimeInterval = 10

    let store: WhatsNewStore?
    let isEligible: Bool
    let lastRoutedAt: @MainActor () -> Date?
    let isCovered: @MainActor () -> Bool
    let perform: @MainActor (WhatsNewAction) -> Void

    @State private var shown: WhatsNewPromptPages?
    @State private var pendingAction: WhatsNewAction?
    @State private var activatedAt = Date()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var isDue: Bool {
        store?.isPromptDue == true && isEligible && scenePhase == .active
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: $shown, onDismiss: performPendingAction) { pages in
                ConsoleSheetContent(ConsoleSheetPresentation(horizontalSizeClass: horizontalSizeClass)) { presentation in
                    WhatsNewSheet(highlights: pages.highlights, presentation: presentation) { action in
                        pendingAction = action
                        shown = nil
                    }
                }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active { activatedAt = Date() }
            }
            .task(id: isDue) {
                guard isDue, (try? await Task.sleep(for: Self.settleDelay)) != nil else { return }
                while isDue, !Task.isCancelled {
                    if wasRouted { return }
                    if !isCovered() {
                        present()
                        return
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
    }

    private var wasRouted: Bool {
        guard let routed = lastRoutedAt() else { return false }
        return routed >= activatedAt.addingTimeInterval(-Self.routedWindow)
    }

    private func present() {
        guard let store, store.isPromptDue else { return }
        let highlights = store.promptHighlights
        guard !highlights.isEmpty else { return }
        store.promptDidShow(highlights)
        shown = WhatsNewPromptPages(highlights: highlights)
    }

    private func performPendingAction() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        perform(action)
    }
}

private struct WhatsNewPromptPages: Identifiable {
    let id = UUID()
    let highlights: [WhatsNewHighlight]
}
