import SwiftUI
import UIKit
import HeelerChatCore

struct ChatPinnedPrompt: Equatable {
    enum Content: Equatable {
        case message(command: String?, sender: String?, text: AttributedString)
        case images(Int)
        case attachments([String])
        case shell(prefix: String, command: String)
        case slash(String)
    }

    let line: Content
    let full: Content
    let accessibilityLabel: String
    let copyText: String?

    static let lineCharacterLimit = 600

    init?(row: ChatRow) {
        let marked = row.precomputedMarkedText ?? ChatRow.computeMarkedText(for: row.content) ?? AttributedString()
        switch row.content {
        case .user(let message):
            if let command = message.queuedShellCommand {
                self.init(
                    shellPrefix: "!", command: command,
                    accessibilityLabel: String(localized: "You: \("! \(command)")"),
                    copyText: row.copyText)
                return
            }
            let collapsed = marked.singleLine(limit: Self.lineCharacterLimit)
            let full: Content
            let line: Content
            if message.command != nil || !collapsed.characters.isEmpty {
                full = .message(command: message.command?.name, sender: message.sender, text: marked)
                line = .message(command: message.command?.name, sender: message.sender, text: collapsed)
            } else if message.imageCount > 0 {
                full = .images(message.imageCount)
                line = full
            } else if !message.attachmentLabels.isEmpty {
                full = .attachments(message.attachmentLabels)
                line = full
            } else {
                return nil
            }
            self.init(
                line: line, full: full,
                accessibilityLabel: message.accessibilityLabel(marked: marked),
                copyText: row.copyText)
        case .pending(let echo):
            if ChatRow.isShellCommand(echo.text) {
                let command = String(echo.text.dropFirst()).trimmingCharacters(in: .whitespaces)
                self.init(
                    shellPrefix: "!", command: command,
                    accessibilityLabel: String(localized: "You: \("! \(command)")"),
                    copyText: row.copyText)
                return
            }
            let collapsed = marked.singleLine(limit: Self.lineCharacterLimit)
            guard !collapsed.characters.isEmpty else { return nil }
            self.init(
                line: .message(command: nil, sender: nil, text: collapsed),
                full: .message(command: nil, sender: nil, text: marked),
                accessibilityLabel: String(localized: "You: \(String(marked.characters))"),
                copyText: row.copyText)
        case .notice(let notice):
            guard let command = notice.userCommandText else { return nil }
            let label = String(localized: "You: \(command)")
            switch notice.kind {
            case .shellCommand, .pythonCommand:
                self.init(
                    shellPrefix: notice.kind == .pythonCommand ? "$" : "!", command: notice.title,
                    accessibilityLabel: label, copyText: command)
            default:
                self.init(
                    line: .slash(command.singleLine(limit: Self.lineCharacterLimit)),
                    full: .slash(command), accessibilityLabel: label, copyText: command)
            }
        default:
            return nil
        }
    }

    private init(shellPrefix: String, command: String, accessibilityLabel: String, copyText: String?) {
        self.init(
            line: .shell(prefix: shellPrefix, command: command.singleLine(limit: Self.lineCharacterLimit)),
            full: .shell(prefix: shellPrefix, command: command),
            accessibilityLabel: accessibilityLabel, copyText: copyText)
    }

    private init(line: Content, full: Content, accessibilityLabel: String, copyText: String?) {
        self.line = line
        self.full = full
        self.accessibilityLabel = accessibilityLabel
        self.copyText = copyText
    }
}

extension String {
    fileprivate func singleLine(limit: Int) -> String {
        let window = count > limit * 4 ? String(prefix(limit * 2)) + " " + String(suffix(limit * 2)) : self
        let collapsed = window.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit / 2)) + String(collapsed.suffix(limit / 2))
    }
}

extension AttributedString {
    fileprivate func singleLine(limit: Int) -> AttributedString {
        keepingEnds(limit * 4).collapsingWhitespace().keepingEnds(limit)
    }

    func collapsingWhitespace() -> AttributedString {
        var result = AttributedString()
        var pendingSpace: AttributeContainer?
        for run in runs {
            var piece = ""
            for character in self[run.range].characters {
                if character.isWhitespace {
                    if pendingSpace == nil, !(result.characters.isEmpty && piece.isEmpty) {
                        pendingSpace = run.attributes
                    }
                    continue
                }
                if let space = pendingSpace {
                    if !piece.isEmpty {
                        result.append(AttributedString(piece, attributes: run.attributes))
                        piece = ""
                    }
                    result.append(AttributedString(" ", attributes: space))
                    pendingSpace = nil
                }
                piece.append(character)
            }
            if !piece.isEmpty { result.append(AttributedString(piece, attributes: run.attributes)) }
        }
        return result
    }

    fileprivate func keepingEnds(_ limit: Int) -> AttributedString {
        let count = characters.count
        guard count > limit else { return self }
        let half = limit / 2
        let head = characters.index(startIndex, offsetBy: half)
        let tail = characters.index(endIndex, offsetBy: -half)
        var result = AttributedString(self[startIndex..<head])
        result.append(AttributedString(self[tail..<endIndex]))
        return result
    }
}

struct ChatPinnedPromptView: View {
    enum Placement: Equatable {
        case header
        case band(trailingReserve: CGFloat)
    }

    let prompt: ChatPinnedPrompt?
    let placement: Placement
    let textSize: DynamicTypeSize
    let font: ChatFontOption
    @State private var shown: ChatPinnedPrompt?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.themeColors) private var themeColors

    var body: some View {
        let isVisible = prompt != nil
        let current = prompt ?? shown
        line(current)
            .fontDesign(font.design)
            .contextMenu {
                if let copyText = current?.copyText {
                    Button("Copy Message", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = copyText
                    }
                }
            } preview: {
                if let current {
                    ChatPinnedPromptPreview(
                        content: current.full, width: sizeClass == .regular ? 560 : 360, textSize: textSize, font: font)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(current?.accessibilityLabel ?? "")
            .accessibilityActions {
                if let copyText = current?.copyText {
                    Button("Copy Message") { UIPasteboard.general.string = copyText }
                }
            }
            .accessibilityIdentifier("chat.pinned-prompt")
            .opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isVisible)
            .onChange(of: prompt, initial: true) { _, prompt in
                if let prompt { shown = prompt }
            }
    }

    @ViewBuilder
    private func line(_ current: ChatPinnedPrompt?) -> some View {
        switch placement {
        case .header:
            ZStack {
                if let current {
                    ChatPinnedPromptText(content: current.line, textStyle: .subheadline, lineLimit: 1)
                }
            }
            .font(.subheadline)
            .foregroundStyle(Color.primary)
            .dynamicTypeSize(.large)
            .padding(.horizontal, 16)
            .frame(height: AgentDetailHeader.controlSize)
            .background {
                ZStack {
                    Capsule().fill(themeColors.background.opacity(0.9))
                    Capsule().fill(Color(uiColor: .secondarySystemFill))
                }
            }
            .headerGlass(in: .capsule)
            .contentShape(.contextMenuPreview, .capsule)
        case .band(let trailingReserve):
            Text(verbatim: " ")
                .hidden()
                .frame(maxWidth: .infinity)
                .overlay(alignment: .leading) {
                    if let current {
                        ChatPinnedPromptText(content: current.line, textStyle: .body, lineLimit: 1)
                            .allowsHitTesting(false)
                    }
                }
                .font(.body)
                .padding(.vertical, 8)
                .chatContentColumn()
                .padding(.trailing, trailingReserve)
                .frame(minHeight: 36)
                .contentShape(.rect)
                .dynamicTypeSize(textSize)
                .background {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        Color(uiColor: .quaternarySystemFill)
                    }
                    .mask(Rectangle().fill(.black.opacity(0.8)))
                }
                .overlay(alignment: .bottom) { Divider() }
        }
    }
}

private struct ChatPinnedPromptText: View {
    let content: ChatPinnedPrompt.Content
    let textStyle: Font
    let lineLimit: Int?

    var body: some View {
        switch content {
        case .message(let command, let sender, let text):
            let rendered = ChatMarkdownView.text(text, in: textStyle, opensImages: true)
            let commanded =
                command.map { name in
                    text.characters.isEmpty
                        ? Text("/\(name)").fontDesign(.monospaced).foregroundStyle(.tint)
                        : Text("/\(name)").fontDesign(.monospaced).foregroundStyle(.tint) + Text(verbatim: " ")
                            + rendered
                } ?? rendered
            let line = sender.map { Text(verbatim: "@\($0) ").foregroundStyle(.secondary) + commanded } ?? commanded
            line
                .lineLimit(lineLimit)
                .truncationMode(.middle)
        case .images(let count):
            Label(count == 1 ? "1 image" : "\(count) images", systemImage: "photo")
                .foregroundStyle(.secondary)
                .lineLimit(1)
        case .attachments(let labels):
            Label(labels.joined(separator: ", "), systemImage: "paperclip")
                .foregroundStyle(.secondary)
                .lineLimit(lineLimit)
                .truncationMode(.middle)
        case .shell(let prefix, let command):
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                ChatCommandPrefixBadge(prefix: prefix)
                Text(verbatim: command)
                    .fontDesign(.monospaced)
                    .lineLimit(lineLimit)
                    .truncationMode(.middle)
            }
        case .slash(let command):
            Text(verbatim: command)
                .fontDesign(.monospaced)
                .foregroundStyle(.tint)
                .lineLimit(lineLimit)
                .truncationMode(.middle)
        }
    }
}

private struct ChatPinnedPromptPreview: View {
    let content: ChatPinnedPrompt.Content
    let width: CGFloat
    let textSize: DynamicTypeSize
    let font: ChatFontOption

    var body: some View {
        ChatPinnedPromptText(content: content, textStyle: .body, lineLimit: nil)
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .frame(maxWidth: width, alignment: .leading)
            .dynamicTypeSize(textSize)
            .fontDesign(font.design)
    }
}
