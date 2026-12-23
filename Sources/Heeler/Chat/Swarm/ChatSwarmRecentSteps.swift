import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI

struct ChatSwarmRecentSteps: View {
    private struct ReadKey: Equatable {
        var conversation: String?
        var since: Date?
        var isConnected: Bool
        var isWorking: Bool
        var isOnScreen: Bool
    }

    static let count = 3

    let swarm: ChatSwarmModel
    let member: String
    let since: Date?
    let actions: ChatSwarmPanelActions
    let isHostConnected: Bool

    @State private var steps: [ChatEntry]?
    @State private var hasFailed = false
    @State private var isOnScreen = false

    private var conversation: String? { swarm.member(member)?.conversationID }

    private var isWorking: Bool {
        if case .working? = swarm.member(member)?.state { return true }
        return false
    }

    private var firstBrief: Int? {
        for round in swarm.rounds {
            if let task = round.tasks.first(where: { $0.member == member }) { return task.brief }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let steps {
                let isLive = isHostConnected && isWorking
                ForEach(steps) { @Sendable step in
                    MainActorContent {
                        ChatSwarmStepRow(step: step, conversation: conversation ?? "", isLive: isLive)
                    }
                }
            } else if isHostConnected, conversation != nil, !hasFailed {
                Text("Reading…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(minHeight: ChatSwarmStepRow.height)
                    .frame(
                        maxWidth: .infinity, minHeight: CGFloat(Self.count) * ChatSwarmStepRow.height,
                        alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(ChatSwarmLinks(actions: actions))
        .onGeometryChange(for: Bool.self) { proxy in
            guard let viewport = proxy.bounds(of: .scrollView(axis: .vertical)) else { return true }
            return viewport.maxY >= 0 && viewport.minY <= proxy.size.height
        } action: {
            isOnScreen = $0
        }
        .task(
            id: ReadKey(
                conversation: conversation, since: since, isConnected: isHostConnected, isWorking: isWorking,
                isOnScreen: isOnScreen)
        ) {
            await follow()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.recent-steps.\(member)")
    }

    private func follow() async {
        guard let conversation else { return }
        let queue = ChatSwarmReaderQueue.shared
        if let kept = queue.kept(conversation) { await show(kept) }
        guard isHostConnected, isOnScreen else { return }
        while !Task.isCancelled {
            let result = await queue.read(for: .recentSteps) {
                await actions.loadConversation(conversation, isWorking, false)
            }
            guard !Task.isCancelled, let result else { return }
            switch result {
            case .success(let transcript):
                queue.keep(transcript, of: conversation)
                await show(transcript)
                hasFailed = false
            case .failure:
                hasFailed = true
            }
            guard isWorking else { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    private func show(_ transcript: ChatTranscript) async {
        let latest = await ChatSwarmConversation.recentSteps(
            in: transcript, posts: swarm.posts, member: member, isFork: swarm.member(member)?.isFork == true,
            firstBrief: firstBrief, since: since, limit: Self.count)
        guard !Task.isCancelled, steps != latest else { return }
        steps = latest
    }
}

private struct ChatSwarmStepRow: View {
    static let height: CGFloat = 36

    let step: ChatEntry
    let conversation: String
    let isLive: Bool
    @ScaledMetric(relativeTo: .subheadline) private var iconColumn: CGFloat = ChatSwarmMetrics.iconColumn

    var body: some View {
        switch step.content {
        case .assistant(let message):
            ChatSwarmText(
                source: message.text, id: "step|\(conversation)|\(step.id.rawValue)", isOpen: false,
                foldsOver: ChatSwarmRecentSteps.count, foldedTo: ChatSwarmRecentSteps.count, known: [],
                foldable: { _ in })
                .padding(.vertical, 6)
        case .tool(let tool):
            toolRow(tool)
        case .user, .reasoning, .plan, .questions, .notice, .divider:
            EmptyView()
        }
    }

    private static func title(of tool: ChatToolActivity) -> String {
        switch tool.kind {
        case .fileRead, .fileEdit, .fileWrite, .listing:
            RemoteHostPath.isAbsolute(tool.title) ? RemoteHostPath.lastComponent(of: tool.title) : tool.title
        default:
            tool.title
        }
    }

    private func toolRow(_ tool: ChatToolActivity) -> some View {
        let column = max(iconColumn, ChatSwarmMetrics.iconColumn)
        let isRunning = tool.status == .running
        return HStack(alignment: .firstTextBaseline, spacing: ChatSwarmMetrics.iconGap) {
            ChatToolKindIcon(kind: tool.imagePath == nil ? tool.kind : .image)
                .frame(width: column)
            Text(verbatim: Self.title(of: tool))
                .modifier(ChatFontDesign(isCode: tool.titleIsCode))
                .lineLimit(1)
            if let diff = tool.diff {
                ChatDiffBadge(diff: diff)
            }
            if isRunning ? !isLive : tool.status != .succeeded {
                ChatToolStatusBadge(status: tool.status, exitCode: tool.exitCode, isNotUpdating: isRunning)
            }
            Spacer(minLength: 0)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, minHeight: Self.height, alignment: .leading)
        .padding(.leading, -(column + ChatSwarmMetrics.iconGap))
        .accessibilityElement(children: .combine)
        .accessibilityValue(isRunning && isLive ? String(localized: "Running") : "")
    }
}
