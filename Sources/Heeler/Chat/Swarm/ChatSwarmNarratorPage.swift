import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI
import UIKit

struct ChatSwarmNarratorPage: View {
    private struct ReadKey: Equatable {
        var lastPost: Int?
        var posts: Int
    }

    private static let messageSpacing: CGFloat = 22
    private static let nearEnd: CGFloat = 24

    let swarm: ChatSwarmModel
    let page: ChatSwarmPanelState.Page
    let actions: ChatSwarmPanelActions

    @State private var messages: [AgySwarmPost]?
    @State private var position = ScrollPosition(idType: Int.self)
    @State private var isAtEnd = true
    @State private var anchor = ChatSwarmViewAnchor()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let messages {
                if messages.isEmpty {
                    Text("No messages yet")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(minHeight: 34)
                        .padding(.horizontal, ChatSwarmMetrics.edge)
                } else {
                    list(messages)
                }
            } else {
                ChatSwarmLoadingNote()
                    .padding(.horizontal, ChatSwarmMetrics.edge)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { ChatSwarmViewAnchorProbe(anchor: anchor) }
        .modifier(ChatSwarmConversationLinks(actions: actions))
        .task(id: ReadKey(lastPost: swarm.posts.last?.seq, posts: swarm.posts.count)) {
            await read()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.conversation.\(page.member)")
    }

    private func list(_ messages: [AgySwarmPost]) -> some View {
        let showsTimes = messages.count > 1
        let nearEnd = Self.nearEnd
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: Self.messageSpacing) {
                ForEach(messages, id: \.seq) { @Sendable message in
                    MainActorContent {
                        self.message(message, showsTime: showsTimes)
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, ChatSwarmMetrics.edge)
            .padding(.top, 4)
            .padding(.bottom, 12)
            .frame(maxWidth: ChatTimelineMetrics.maximumContentWidth)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY < nearEnd
        } action: { _, isNearEnd in
            isAtEnd = isNearEnd
        }
        .overlay(alignment: .bottomTrailing) {
            ChatMessageJumpControl(
                showsPrevious: false, showsLatest: !isAtEnd, jumpPrevious: {}, jumpTop: {}, jumpNext: {},
                jumpLatest: jumpToLatest, latestOnly: true)
                .padding(.trailing, ChatSwarmMetrics.edge - ChatMessageJumpControl.hitInset)
                .padding(.bottom, 12 - ChatMessageJumpControl.hitInset)
        }
    }

    private func message(_ message: AgySwarmPost, showsTime: Bool) -> some View {
        let text = message.body.isEmpty ? message.text : message.body
        return VStack(alignment: .leading, spacing: 4) {
            if showsTime, let date = message.date {
                Text(verbatim: ChatSwarmTime.moment(date, now: .now))
                    .font(.footnote)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ChatSwarmText(
                source: text, id: "narrator|\(swarm.id ?? "")|\(message.seq)", isOpen: true, known: [],
                foldable: { _ in })
        }
        .contentShape(.contextMenuPreview, .rect(cornerRadius: 10))
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { copy(text) }
            Button("Select Text", systemImage: "selection.pin.in.out") { select(text) }
        }
        .accessibilityAction(named: Text("Copy")) { copy(text) }
        .accessibilityAction(named: Text("Select Text")) { select(text) }
    }

    private func read() async {
        let latest = await ChatSwarmConversation.messages(of: page.member, in: swarm.posts)
        guard !Task.isCancelled, messages != latest else { return }
        let isFirst = messages?.isEmpty != false
        let grew = latest.last?.seq != messages?.last?.seq
        messages = latest
        if isFirst {
            let opened = latest.last { page.roundID != nil && $0.roundID == page.roundID } ?? latest.last
            if let opened { position.scrollTo(id: opened.seq, anchor: .top) }
        } else if grew, isAtEnd, let newest = latest.last {
            position.scrollTo(id: newest.seq, anchor: .top)
        }
    }

    private func jumpToLatest() {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
            position.scrollTo(edge: .bottom)
        }
    }

    private func copy(_ text: String) {
        UIPasteboard.general.string = text
    }

    private func select(_ text: String) {
        guard let view = anchor.view else { return }
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(typeSize))
        TerminalTextSelectionPresenter.present(
            text: text, font: .preferredFont(forTextStyle: .body, compatibleWith: traits),
            adjustsFontForContentSizeCategory: false, accessibilityIdentifier: "chat.text-selection", from: view)
    }
}

@MainActor
private final class ChatSwarmViewAnchor {
    weak var view: UIView?
}

private struct ChatSwarmViewAnchorProbe: UIViewRepresentable {
    let anchor: ChatSwarmViewAnchor

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        anchor.view = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        anchor.view = view
    }
}

struct ChatSwarmConversationLinks: ViewModifier {
    let actions: ChatSwarmPanelActions

    func body(content: Content) -> some View {
        let timeline = actions.timeline
        let openImage = actions.openImage
        let opener = ChatImageOpener { path, title in
            if ChatImageLink.mediaKind(for: path) == .video {
                timeline.previewFile?(path, title)
            } else {
                openImage(path, timeline.thumbnails?.image(of: path))
            }
        }
        content
            .environment(\.chatImageOpener, opener)
            .environment(\.chatFileOpener, timeline.offersFiles ? timeline.previewFile : nil)
            .environment(\.chatHostLinkOpener, ChatHostLinkOpener(open: timeline.openHostLink))
    }
}
