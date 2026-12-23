import HeelerChatCore
import HeelerCore
import HeelerDomain
import SwiftUI
import UIKit

struct ChatSwarmTaskReports: Equatable {
    let earlier: [Int]
    let shown: [Int]

    init(task: AgySwarmTask, held: Int?) {
        let all = Set(task.earlierReports).union(task.report.map { [$0] } ?? []).sorted()
        let first = held.flatMap { all.contains($0) ? $0 : nil } ?? (task.state == .done ? task.report : nil)
        guard let first else {
            shown = []
            earlier = all.reversed()
            return
        }
        shown = all.filter { $0 >= first }
        earlier = all.filter { $0 < first }.reversed()
    }
}

struct ChatSwarmTaskDetail: View {
    let swarm: ChatSwarmModel
    let panel: ChatSwarmPanelState
    let task: AgySwarmTask
    let round: AgySwarmRound
    let clock: Date
    let isHostConnected: Bool
    let isKeyboardUp: Bool
    let actions: ChatSwarmPanelActions
    let font: ChatFontOption
    let commands: ChatSwarmTaskCommands
    let scroller: ChatSwarmScroller
    @State private var columnWidth: CGFloat = 316
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let shotHeight: CGFloat = 172
    private static let earlierShotHeight: CGFloat = 112

    var body: some View {
        let reports = ChatSwarmTaskReports(task: task, held: panel.heldReports[task.id])
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if case .trouble(_, detail: let detail?) = task.state, !detail.isEmpty {
                    ChatSwarmTaskError(text: detail)
                }
                if !reports.earlier.isEmpty {
                    earlier(reports.earlier)
                }
                shown(reports.shown)
                if task.state != .done {
                    ChatSwarmRecentSteps(
                        swarm: swarm, member: task.member, since: stepsStart(reports), actions: actions,
                        isHostConnected: isHostConnected)
                        .padding(.top, reports.shown.isEmpty ? 0 : 10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                if width > 0 { columnWidth = width }
            }
            .padding(.leading, ChatSwarmMetrics.textEdge(at: dynamicTypeSize))
            .padding(.trailing, ChatSwarmMetrics.layerEdge)
            ChatSwarmTaskFooter(
                task: task.id, text: footerText, copied: reports.shown.last.flatMap { swarm.post($0)?.reportText },
                offersConversation: swarm.member(task.member) != nil, isPinnable: !isKeyboardUp, scroller: scroller,
                openConversation: { commands.openMember(task.member, round: round.id) })
        }
        .coordinateSpace(.named(ChatSwarmSpace.detail))
        .onAppear(perform: hold)
        .onChange(of: task.report) { hold() }
        .onChange(of: task.state == .done) { hold() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.swarm.detail.\(task.id)")
    }

    private var footerText: String {
        ChatSwarmPresentation.taskFooter(task, in: round, swarm: swarm, now: max(clock, .now))
    }

    private var earlierKey: String { "older-\(task.id)" }

    private func hold() {
        guard task.state == .done, panel.heldReports[task.id] == nil, let report = task.report else { return }
        panel.heldReports[task.id] = report
    }

    private func stepsStart(_ reports: ChatSwarmTaskReports) -> Date? {
        let newest = reports.shown.last ?? reports.earlier.first
        return newest.flatMap { swarm.post($0)?.date } ?? task.startedAt
    }

    @ViewBuilder
    private func shown(_ reports: [Int]) -> some View {
        ForEach(reports, id: \.self) { @Sendable seq in
            MainActorContent {
                if seq != reports.first {
                    Text(
                        "New report",
                        comment: "Heading over a report that came while an older one of the same swarm task was open.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 14)
                        .padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                }
                report(seq, isMuted: false)
            }
        }
    }

    @ViewBuilder
    private func earlier(_ reports: [Int]) -> some View {
        let isOpen = panel.openTexts.contains(earlierKey)
        VStack(alignment: .leading, spacing: 0) {
            Button {
                commands.toggleText(earlierKey, row: .text(earlierKey))
            } label: {
                HStack(spacing: 5) {
                    earlierLabel(reports)
                    ChatSwarmChevron(isOpen: isOpen)
                }
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minHeight: 34)
                .padding(.vertical, 5)
                .contentShape(.rect)
                .padding(.vertical, -5)
            }
            .buttonStyle(ChatSwarmPressStyle())
            .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
            .accessibilityIdentifier("chat.swarm.earlier-reports")
            if isOpen {
                ForEach(reports, id: \.self) { @Sendable seq in
                    MainActorContent {
                        VStack(alignment: .leading, spacing: 2) {
                            if reports.count > 1, let date = swarm.post(seq)?.date {
                                Text(verbatim: moment(date))
                                    .font(.footnote)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                            report(seq, isMuted: true)
                        }
                        .padding(.bottom, 10)
                        .transition(.opacity)
                    }
                }
            }
        }
        .padding(.top, -6)
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named(ChatSwarmSpace.content))
        } action: { frame in
            scroller.moved(.text(earlierKey), to: frame)
        }
    }

    private func earlierLabel(_ reports: [Int]) -> Text {
        guard reports.count == 1, let only = reports.first else {
            return Text(
                "\(reports.count) earlier reports",
                comment: "Swarm task: opens the reports the member gave before the newest one.")
        }
        guard let date = swarm.post(only)?.date else {
            return Text("Earlier report", comment: "Swarm task: opens the report the member gave before the newest one.")
        }
        return Text(
            "Earlier report · \(moment(date))",
            comment: "Swarm task: opens the report the member gave before the newest one; the placeholder is its time.")
    }

    private func moment(_ date: Date) -> String {
        ChatSwarmTime.moment(date, now: max(clock, .now))
    }

    @ViewBuilder
    private func report(_ seq: Int, isMuted: Bool) -> some View {
        if let post = swarm.post(seq) {
            ChatSwarmReportView(
                post: post, key: ChatSwarmReportTexts.Key(swarm: swarm.id ?? "", seq: seq),
                owner: "report-\(task.id)-\(seq)", isMuted: isMuted,
                shotHeight: isMuted ? Self.earlierShotHeight : Self.shotHeight, columnWidth: columnWidth,
                openers: ChatSwarmReportOpeners(actions), swarm: swarm, panel: panel, actions: actions, font: font,
                commands: commands, scroller: scroller
            )
            .equatable()
        }
    }
}

private struct ChatSwarmTaskError: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.subheadline)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(ThemeVeil.strip, in: .rect(cornerRadius: 10))
            .padding(.bottom, 4)
            .accessibilityIdentifier("chat.swarm.error")
    }
}

private struct ChatSwarmTaskFooter: View {
    let task: Int
    let text: String
    let copied: String?
    let offersConversation: Bool
    let isPinnable: Bool
    let scroller: ChatSwarmScroller
    let openConversation: () -> Void
    @State private var isPinned = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.themeColors) private var themeColors

    var body: some View {
        let isPinnable = self.isPinnable && !dynamicTypeSize.isAccessibilitySize
        content
            .frame(minHeight: ChatSwarmMetrics.footerHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(themeColors.background)
            .overlay(alignment: .top) {
                Divider()
                    .padding(.leading, ChatSwarmMetrics.textEdge(at: dynamicTypeSize))
                    .opacity(isPinned ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isPinned)
            }
            .visualEffect { content, proxy in
                content.offset(y: isPinnable ? ChatSwarmPinning.footerOffset(proxy) : 0)
            }
            .onGeometryChange(for: Bool.self) { proxy in
                isPinnable && ChatSwarmPinning.footerOffset(proxy) < -0.5
            } action: { isPinned in
                pin(isPinned)
            }
            .onDisappear { pin(false) }
    }

    @ViewBuilder
    private var content: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    copyButton
                    time
                }
                .padding(.vertical, 9)
                conversation
                    .padding(.leading, ChatSwarmMetrics.textEdge(at: dynamicTypeSize))
            }
            .padding(.trailing, ChatSwarmMetrics.layerEdge)
        } else {
            HStack(spacing: 0) {
                copyButton
                time
                    .lineLimit(2)
                Spacer(minLength: 8)
                conversation
            }
            .padding(.trailing, ChatSwarmMetrics.layerEdge)
        }
    }

    private var time: some View {
        Text(verbatim: text)
            .font(.footnote)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var copyButton: some View {
        ZStack {
            if let copied {
                ChatSwarmReportCopyButton(text: copied)
            }
        }
        .frame(width: ChatSwarmMetrics.textEdge(at: dynamicTypeSize), alignment: .leading)
    }

    @ViewBuilder
    private var conversation: some View {
        if offersConversation {
            Button(action: openConversation) {
                HStack(spacing: 4) {
                    Text("Conversation", comment: "Swarm task: opens what the member did, step by step.")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                    ChatSwarmChevron()
                }
                .frame(minHeight: ChatSwarmMetrics.footerHeight)
                .contentShape(.rect)
            }
            .buttonStyle(ChatSwarmPressStyle())
            .hoverEffect(.highlight)
            .fixedSize()
            .accessibilityIdentifier("chat.swarm.conversation")
        }
    }

    private func pin(_ isPinned: Bool) {
        if self.isPinned != isPinned { self.isPinned = isPinned }
        scroller.setPinnedFooter(task, isPinned)
    }
}

private struct ChatSwarmReportCopyButton: View {
    let text: String
    @State private var copies = 0
    @State private var isCopied = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button {
            UIPasteboard.general.string = text
            copies += 1
            isCopied = true
        } label: {
            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: ChatSwarmMetrics.scaledIconColumn(at: dynamicTypeSize))
                .padding(.leading, ChatSwarmMetrics.layerEdge)
                .padding(.trailing, ChatSwarmMetrics.iconGap)
                .frame(minHeight: ChatSwarmMetrics.footerHeight)
                .contentShape(.rect)
        }
        .buttonStyle(ChatSwarmPressStyle())
        .accessibilityLabel(isCopied ? Text("Copied") : Text("Copy"))
        .accessibilityIdentifier("chat.swarm.copy-report")
        .task(id: copies) {
            guard copies > 0 else { return }
            try? await Task.sleep(for: .milliseconds(1300))
            guard !Task.isCancelled else { return }
            isCopied = false
        }
    }
}
