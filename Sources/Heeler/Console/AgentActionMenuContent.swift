import SwiftUI
import UIKit
import HeelerCore
import HeelerDomain

/// Shared Agent action-menu items for Composer and Direct Input. Ordering and
/// sectioning stay identical across both surfaces; Direct Input only adds a
/// restore-Composer hop for draft-owned actions.
enum AgentActionMenuItem: Equatable, Hashable, Sendable, CaseIterable {
    case backToConsole
    case addImage
    case takePhoto
    case pasteImage
    case addFile
    case showChat
    case showAgentTerminal
    case openTerminal
    case changes
    case newAgent
    case skills
    case snippets
    case worktreeDetails
    case renameAgent
    case renameWorkspace
    case closeAgent

    var title: String {
        switch self {
        case .backToConsole: String(localized: "Back to Console")
        case .addImage: String(localized: "Add Image")
        case .takePhoto: String(localized: "Take Photo")
        case .pasteImage: String(localized: "Paste Image")
        case .addFile: String(localized: "Add File")
        case .showChat: AgentDetailSurface.chat.showTitle
        case .showAgentTerminal: AgentDetailSurface.terminal.showTitle
        case .openTerminal: String(localized: "Open Terminal")
        case .changes: String(localized: "Changes")
        case .newAgent: String(localized: "New Agent")
        case .skills: String(localized: "Skills")
        case .snippets: String(localized: "Snippets")
        case .worktreeDetails: String(localized: "Worktree Details")
        case .renameAgent: String(localized: "Rename Agent")
        case .renameWorkspace: String(localized: "Rename Workspace")
        case .closeAgent: String(localized: "Close Agent")
        }
    }

    var glyph: AgentGlyph {
        switch self {
        case .backToConsole: .symbol("chevron.left")
        case .addImage: .symbol("photo")
        case .takePhoto: .symbol("camera")
        case .pasteImage: .symbol("doc.on.clipboard")
        case .addFile: .symbol("doc")
        case .showChat: AgentDetailSurface.chat.showGlyph
        case .showAgentTerminal: AgentDetailSurface.terminal.showGlyph
        case .openTerminal: .symbol("macwindow.badge.plus")
        case .changes: .symbol("plus.forwardslash.minus")
        case .newAgent: .symbol("plus")
        case .skills: .symbol("sparkles")
        case .snippets: .symbol("quote.bubble")
        case .worktreeDetails: .symbol("arrow.triangle.branch")
        case .renameAgent: .symbol("pencil")
        case .renameWorkspace: .symbol("pencil.line")
        case .closeAgent: .symbol("trash")
        }
    }

    var role: ButtonRole? {
        switch self {
        case .closeAgent: .destructive
        default: nil
        }
    }

    /// Draft-owned: Skills, Snippets, and Add touch the Composer draft, so
    /// Direct Input restores Composer before running them (ADR 0016).
    var isDraftOwned: Bool {
        switch self {
        case .addImage, .takePhoto, .pasteImage, .addFile, .skills, .snippets:
            true
        case .backToConsole, .showChat, .showAgentTerminal, .openTerminal, .changes, .newAgent,
            .worktreeDetails, .renameAgent, .renameWorkspace, .closeAgent:
            false
        }
    }
}

enum AgentActionMenuSection: Equatable, Hashable, Sendable, CaseIterable {
    /// Leaving the Agent, which the edge swipe also does; spelled out so the
    /// way back is discoverable without knowing the gesture.
    case navigation
    /// Attachments for the draft.
    case addAttachments
    /// Session tools: the Chat/terminal switch first, then the rest.
    case sessionTools
    /// Skills before Snippets matches the Keys keyboard tab order.
    case draftTools
    /// Rename / close / worktree lifecycle.
    case agentLifecycle

    var items: [AgentActionMenuItem] {
        switch self {
        case .navigation:
            [.backToConsole]
        case .addAttachments:
            [.addImage, .takePhoto, .pasteImage, .addFile]
        case .sessionTools:
            [.showChat, .showAgentTerminal, .openTerminal, .changes, .newAgent]
        case .draftTools:
            [.skills, .snippets]
        case .agentLifecycle:
            [.worktreeDetails, .renameAgent, .renameWorkspace, .closeAgent]
        }
    }
}

/// Availability and visibility rules shared by Composer Add and Direct
/// Input's combined More menu.
enum AgentActionMenuPolicy {
    static let composerAddSections: [AgentActionMenuSection] = [.addAttachments, .draftTools]
    static let headerAgentSections: [AgentActionMenuSection] = [.sessionTools, .agentLifecycle]
    static let headerAgentHiddenItems: Set<AgentActionMenuItem> = [
        .showChat, .showAgentTerminal, .openTerminal, .changes,
    ]
    static let directInputMoreSections: [AgentActionMenuSection] = [
        .navigation, .addAttachments, .sessionTools, .draftTools, .agentLifecycle,
    ]

    static func offersItems(
        in sections: [AgentActionMenuSection],
        actions: AgentComposerActions
    ) -> Bool {
        sections.contains { section in
            section.items.contains { isVisible($0, actions: actions) }
        }
    }

    /// Optional entries hide entirely when their action is absent.
    static func isVisible(
        _ item: AgentActionMenuItem,
        actions: AgentComposerActions
    ) -> Bool {
        switch item {
        case .addImage:
            actions.addImage != nil
        case .takePhoto:
            actions.takePhoto != nil
        case .pasteImage:
            actions.pasteImage != nil
        case .addFile:
            actions.addFile != nil
        case .newAgent:
            actions.startAgent != nil
        case .closeAgent:
            actions.closeAgent != nil
        case .showChat:
            actions.showChat != nil
        case .showAgentTerminal:
            actions.showAgentTerminal != nil
        case .changes:
            actions.showChanges != nil
        case .skills:
            actions.showSkills != nil
        case .worktreeDetails:
            actions.showWorktreeDetails != nil
        case .renameAgent:
            actions.renameAgent != nil
        case .renameWorkspace:
            actions.renameWorkspace != nil
        default:
            true
        }
    }

    static func title(
        of item: AgentActionMenuItem,
        actions: AgentComposerActions
    ) -> String {
        item == .closeAgent && actions.removesSavedChat ? SavedChatRemovalCopy.action : item.title
    }

    static func isEnabled(
        _ item: AgentActionMenuItem,
        actions: AgentComposerActions
    ) -> Bool {
        switch item {
        case .addImage, .takePhoto, .pasteImage, .addFile:
            actions.canBegin
        case .openTerminal:
            actions.openTerminal != nil && !actions.isOpeningTerminal
        default:
            true
        }
    }

    static func perform(
        _ item: AgentActionMenuItem,
        actions: AgentComposerActions
    ) {
        switch item {
        case .backToConsole:
            actions.backToConsole()
        case .addImage:
            actions.addImage?()
        case .takePhoto:
            actions.takePhoto?()
        case .pasteImage:
            actions.pasteImage?()
        case .addFile:
            actions.addFile?()
        case .showChat:
            actions.showChat?()
        case .showAgentTerminal:
            actions.showAgentTerminal?()
        case .openTerminal:
            actions.openTerminal?()
        case .changes:
            actions.showChanges?()
        case .newAgent:
            actions.startAgent?()
        case .skills:
            actions.showSkills?()
        case .snippets:
            actions.manageSnippets()
        case .worktreeDetails:
            actions.showWorktreeDetails?()
        case .renameAgent:
            actions.renameAgent?()
        case .renameWorkspace:
            actions.renameWorkspace?()
        case .closeAgent:
            actions.closeAgent?()
        }
    }

    /// Production dispatch for menu taps. Direct Input supplies
    /// `restoreComposerThen` so draft-owned actions restore Composer first.
    static func dispatch(
        _ item: AgentActionMenuItem,
        actions: AgentComposerActions,
        restoreComposerThen: ((@escaping () -> Void) -> Void)? = nil
    ) {
        let action = { perform(item, actions: actions) }
        if item.isDraftOwned, let restoreComposerThen {
            restoreComposerThen(action)
        } else {
            action()
        }
    }
}

struct AgentActionMenuSnapshot: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let item: AgentActionMenuItem
        let title: String
        let isEnabled: Bool
    }

    struct Group: Equatable, Sendable {
        let section: AgentActionMenuSection
        let entries: [Entry]
    }

    let groups: [Group]

    @MainActor
    init(
        actions: AgentComposerActions,
        sections: [AgentActionMenuSection],
        hiddenItems: Set<AgentActionMenuItem> = []
    ) {
        groups = sections.compactMap { section in
            let entries = section.items
                .filter { !hiddenItems.contains($0) && AgentActionMenuPolicy.isVisible($0, actions: actions) }
                .map { item in
                    Entry(
                        item: item,
                        title: AgentActionMenuPolicy.title(of: item, actions: actions),
                        isEnabled: AgentActionMenuPolicy.isEnabled(item, actions: actions))
                }
            return entries.isEmpty ? nil : Group(section: section, entries: entries)
        }
    }
}

@MainActor
final class AgentActionMenuDispatcher {
    private var actions: AgentComposerActions?
    private var restoreComposerThen: ((@escaping () -> Void) -> Void)?

    func update(
        actions: AgentComposerActions?,
        restoreComposerThen: ((@escaping () -> Void) -> Void)? = nil
    ) {
        self.actions = actions
        self.restoreComposerThen = restoreComposerThen
    }

    func perform(_ item: AgentActionMenuItem) {
        guard let actions else { return }
        AgentActionMenuPolicy.dispatch(item, actions: actions, restoreComposerThen: restoreComposerThen)
    }
}

struct AgentActionMenuContent: View {
    let snapshot: AgentActionMenuSnapshot
    let dispatcher: AgentActionMenuDispatcher

    var body: some View {
        ForEach(snapshot.groups, id: \.section) { @Sendable group in
            MainActorContent {
                Section {
                    ForEach(group.entries, id: \.item) { @Sendable entry in
                        MainActorContent { button(for: entry) }
                    }
                }
            }
        }
    }

    private func button(for entry: AgentActionMenuSnapshot.Entry) -> some View {
        Button(role: entry.item.role) {
            dispatcher.perform(entry.item)
        } label: {
            Label(entry.title, glyph: entry.item.glyph, role: entry.item.role)
        }
        .disabled(!entry.isEnabled)
    }
}

extension Label where Title == Text, Icon == Image {
    @MainActor
    init(_ title: String, glyph: AgentGlyph, role: ButtonRole? = nil) {
        switch glyph {
        case .symbol(let name) where role == .destructive:
            self.init {
                Text(title)
            } icon: {
                Image(
                    uiImage: UIImage(systemName: name)?
                        .withTintColor(.systemRed, renderingMode: .alwaysOriginal) ?? UIImage())
            }
        case .symbol(let name):
            self.init(title, systemImage: name)
        case .codeBubble:
            self.init {
                Text(title)
            } icon: {
                Image(uiImage: CodeBubbleGlyph.image(pointSize: 17))
            }
        }
    }
}

/// The `<>` that replaces `text.bubble`'s lines, laid over `bubble` (the
/// same outline without them) in the bubble image's own frame, so it
/// scales with whatever size the symbol is drawn at.
struct CodeBubbleMarks: Shape {
    func path(in rect: CGRect) -> Path {
        // Measured on `text.bubble` at 17 pt (a 23 x 21 canvas): its
        // lines centre at (11.44, 8.75) and are 1.15 thick.
        let unit = rect.width / 23
        let center = CGPoint(x: rect.minX + 11.44 * unit, y: rect.minY + 8.75 * unit)
        let halfHeight = 2.9 * unit, arm = 2.9 * unit, gap = 1.4 * unit
        var marks = Path()
        for side: CGFloat in [-1, 1] {
            marks.move(to: CGPoint(x: center.x + side * gap, y: center.y - halfHeight))
            marks.addLine(to: CGPoint(x: center.x + side * (gap + arm), y: center.y))
            marks.addLine(to: CGPoint(x: center.x + side * gap, y: center.y + halfHeight))
        }
        return marks.strokedPath(
            StrokeStyle(lineWidth: 1.15 * unit, lineCap: .round, lineJoin: .round))
    }
}

/// `bubble` with `CodeBubbleMarks`, flattened for menus, which take only an
/// image.
@MainActor
enum CodeBubbleGlyph {
    private static var cache: [CGFloat: UIImage] = [:]

    static func image(pointSize: CGFloat) -> UIImage {
        if let image = cache[pointSize] { return image }
        let configuration = UIImage.SymbolConfiguration(
            pointSize: pointSize, weight: .regular, scale: .medium)
        guard
            let bubble = UIImage(systemName: "bubble", withConfiguration: configuration)?
                .withTintColor(.black, renderingMode: .alwaysOriginal)
        else { return UIImage() }
        let size = bubble.size
        let drawn = UIGraphicsImageRenderer(size: size).image { _ in
            bubble.draw(at: .zero)
            UIColor.black.setFill()
            UIBezierPath(cgPath: CodeBubbleMarks().path(in: CGRect(origin: .zero, size: size)).cgPath)
                .fill()
        }
        let image = drawn.withRenderingMode(.alwaysTemplate)
        cache[pointSize] = image
        return image
    }
}
