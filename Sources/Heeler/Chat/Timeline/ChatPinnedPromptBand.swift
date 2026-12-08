import SwiftUI
import UIKit

struct ChatPinnedPrompt: Equatable {
    enum Content: Equatable {
        case message(command: String?, sender: String?, text: AttributedString)
        case images(Int)
        case attachments([String])
        case shell(prefix: String, command: String)
        case slash(String)
    }

    let rowID: ChatRowID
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
                    rowID: row.id, shellPrefix: "!", command: command,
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
                rowID: row.id, line: line, full: full,
                accessibilityLabel: message.accessibilityLabel(marked: marked),
                copyText: row.copyText)
        case .pending(let echo):
            if ChatRow.isShellCommand(echo.text) {
                let command = String(echo.text.dropFirst()).trimmingCharacters(in: .whitespaces)
                self.init(
                    rowID: row.id, shellPrefix: "!", command: command,
                    accessibilityLabel: String(localized: "You: \("! \(command)")"),
                    copyText: row.copyText)
                return
            }
            let collapsed = marked.singleLine(limit: Self.lineCharacterLimit)
            guard !collapsed.characters.isEmpty else { return nil }
            self.init(
                rowID: row.id,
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
                    rowID: row.id, shellPrefix: notice.kind == .pythonCommand ? "$" : "!", command: notice.title,
                    accessibilityLabel: label, copyText: command)
            default:
                self.init(
                    rowID: row.id, line: .slash(command.singleLine(limit: Self.lineCharacterLimit)),
                    full: .slash(command), accessibilityLabel: label, copyText: command)
            }
        default:
            return nil
        }
    }

    private init(rowID: ChatRowID, shellPrefix: String, command: String, accessibilityLabel: String, copyText: String?) {
        self.init(
            rowID: rowID,
            line: .shell(prefix: shellPrefix, command: command.singleLine(limit: Self.lineCharacterLimit)),
            full: .shell(prefix: shellPrefix, command: command),
            accessibilityLabel: accessibilityLabel, copyText: copyText)
    }

    private init(rowID: ChatRowID, line: Content, full: Content, accessibilityLabel: String, copyText: String?) {
        self.rowID = rowID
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

struct ChatPinnedPromptBand: View {
    let prompt: ChatPinnedPrompt?
    let trailingReserve: CGFloat
    let textSize: DynamicTypeSize
    let font: ChatFontOption
    let jump: (ChatRowID) -> Void
    @State private var shown: ChatPinnedPrompt?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        let isVisible = prompt != nil
        let current = prompt ?? shown
        Button {
            guard let prompt else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            jump(prompt.rowID)
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: " ")
                    .hidden()
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .leading) {
                        if let current {
                            ChatPinnedPromptText(content: current.line, lineLimit: 1)
                                .allowsHitTesting(false)
                        }
                    }
                    .font(.body)
                Image(systemName: "chevron.up")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 8)
            .chatContentColumn()
            .padding(.trailing, trailingReserve)
            .frame(minHeight: 36)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .dynamicTypeSize(textSize)
        .fontDesign(font.design)
        .background {
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                Color(uiColor: .quaternarySystemFill)
            }
        }
        .overlay(alignment: .bottom) { Divider() }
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
        .accessibilityLabel(current?.accessibilityLabel ?? "")
        .accessibilityHint("Scrolls the Agent to the previous message you sent")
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
}

private struct ChatPinnedPromptText: View {
    let content: ChatPinnedPrompt.Content
    let lineLimit: Int?

    var body: some View {
        switch content {
        case .message(let command, let sender, let text):
            let rendered = ChatMarkdownView.text(text, in: .body, opensImages: true)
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
        ChatPinnedPromptText(content: content, lineLimit: nil)
            .font(.body)
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .frame(maxWidth: width, alignment: .leading)
            .dynamicTypeSize(textSize)
            .fontDesign(font.design)
    }
}
