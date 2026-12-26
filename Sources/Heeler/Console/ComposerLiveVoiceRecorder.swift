import SwiftUI
import UIKit
import HeelerDomain

/// Streaming Voice Input in the Composer's input place (ADR 0043): what the
/// recognizer hears, then the microphone's level and time, Stop, and Send. Stop
/// puts the text in the draft; Send puts it there and sends the draft once
/// the last words settle. A failure or a model download shows here too,
/// until it is dismissed.
struct ComposerLiveVoiceRecorder: View {
    let voice: ComposerVoiceInput
    let draft: String
    let selection: NSRange
    var offersSend = true
    var blocksSend = false
    var textTrailingInset: CGFloat = 0
    let stop: () -> Void
    let send: () -> Void
    let downloadModel: () -> Void
    let restart: () -> Void
    /// Sends the kept recording again, after a service that streamed it
    /// could not turn it into text.
    let retry: () -> Void
    let openVoiceInputSettings: () -> Void
    @State private var showsSettlingHint = false

    var body: some View {
        Group {
            if let failure = voice.failure {
                ComposerLiveVoiceFailure(
                    failure: failure, downloadModel: downloadModel, restart: restart, retry: retry,
                    openVoiceInputSettings: openVoiceInputSettings,
                    dismiss: { voice.dismissFailure() })
            } else if case .downloadingModel(let progress) = voice.phase {
                ComposerLiveVoiceDownload(progress: progress, cancel: { voice.cancel() })
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ComposerLiveVoiceText(
                        draft: draft, selection: selection, heard: voice.heard, placeholder: placeholder,
                        showsCaret: voice.isRecording)
                        .padding(.trailing, textTrailingInset)
                    controls
                }
            }
        }
        .task(id: isSettling) {
            guard isSettling, !voice.sendsWhenSettled else {
                showsSettlingHint = false
                return
            }
            showsSettlingHint = false
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            showsSettlingHint = true
        }
    }

    private var controls: some View {
        HStack(spacing: 4) {
            HStack(spacing: 8) {
                if let hint {
                    Text(hint)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ComposerVoiceWaveform(levels: voice.levels, isLive: voice.isRecording)
                        .frame(maxWidth: .infinity)
                        .frame(height: 22)
                        .accessibilityHidden(true)
                }
                if voice.isRecording {
                    ComposerRecordingDot()
                }
                ComposerVoiceElapsed(voice: voice)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(Color(uiColor: .systemBackground).opacity(0.55), in: Capsule())
            stopButton
            if offersSend {
                sendButton
            }
        }
    }

    private var stopButton: some View {
        Button(action: stop) {
            ZStack {
                Circle()
                    .strokeBorder(Color(uiColor: .systemRed), lineWidth: 2)
                if isSettling, !voice.sendsWhenSettled {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(uiColor: .systemRed))
                        .frame(width: 12, height: 12)
                }
            }
            .frame(width: 32, height: 32)
            .frame(width: 44, height: 44)
            .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!canStop)
        .opacity(canStop || (isSettling && !voice.sendsWhenSettled) ? 1 : 0.4)
        .accessibilityLabel("Stop Recording")
        .accessibilityHint("Puts the text in the draft")
        .accessibilityIdentifier("composer.voice-stop")
    }

    private var sendButton: some View {
        Button(action: send) {
            Group {
                if isSettling, voice.sendsWhenSettled {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color(uiColor: .systemBackground))
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                }
            }
            .frame(width: 18, height: 18)
        }
        .buttonStyle(AgentComposerSendButtonStyle())
        .disabled(!canSend && !(isSettling && voice.sendsWhenSettled))
        .accessibilityLabel("Send")
        .accessibilityHint("Stops recording and sends the draft with its text")
        .accessibilityIdentifier("composer.voice-send")
    }

    private var isSettling: Bool { voice.phase == .transcribing }

    private var canStop: Bool {
        switch voice.phase {
        case .starting, .recording: true
        case .idle, .transcribing, .downloadingModel, .failed: false
        }
    }

    private var canSend: Bool {
        !blocksSend && voice.isRecording
            && (!voice.heard.text.isEmpty || draft.contains(where: { !$0.isWhitespace }))
    }

    /// Shown only in an empty draft, so it never covers the user's text.
    private var placeholder: String? {
        voice.isRecording ? String(localized: "Start speaking") : nil
    }

    private var hint: String? {
        switch voice.phase {
        case .starting:
            String(localized: "Getting the microphone ready…")
        case .transcribing:
            voice.sendsWhenSettled
                ? String(localized: "Sending once the last words settle")
                : (showsSettlingHint ? String(localized: "Settling the last words…") : nil)
        case .idle, .recording, .downloadingModel, .failed:
            nil
        }
    }

    static func attributedDraft(
        draft: String,
        selection: NSRange,
        heard: VoiceHeard,
        caret: AttributedString
    ) -> AttributedString {
        let characters = draft as NSString
        let location: Int
        let end: Int
        if selection.location == NSNotFound {
            location = characters.length
            end = characters.length
        } else {
            location = min(max(selection.location, 0), characters.length)
            end = location + min(max(selection.length, 0), characters.length - location)
        }
        let head = characters.substring(to: location)
        let tail = characters.substring(from: end)
        let joined = heard.text.isEmpty
            ? "" : VoiceInputSpacing.fitted(heard.text, after: head.last, before: tail.first)
        let leading = joined.hasPrefix(" ") && !heard.text.hasPrefix(" ") ? " " : ""
        let trailing = joined.hasSuffix(" ") && !heard.text.hasSuffix(" ") ? " " : ""
        let settled = AttributedString(heard.settled)
        var revising = AttributedString(heard.revising)
        revising.foregroundColor = .secondary
        revising.underlineStyle = Text.LineStyle(pattern: .dot)
        return AttributedString(head + leading) + settled + revising + caret + AttributedString(trailing + tail)
    }
}

struct ComposerLiveVoiceText: View {
    let draft: String
    let selection: NSRange
    let heard: VoiceHeard
    /// Shown only when there is neither draft nor heard text.
    let placeholder: String?
    let showsCaret: Bool
    var fillsHeight = false
    @State private var peakHeight: CGFloat = 0
    @State private var boxHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        draft: String, selection: NSRange, heard: VoiceHeard, placeholder: String?, showsCaret: Bool,
        fillsHeight: Bool = false
    ) {
        self.draft = draft
        self.selection = selection
        self.heard = heard
        self.placeholder = placeholder
        self.showsCaret = showsCaret
        self.fillsHeight = fillsHeight
    }

    private static let maximumLines: CGFloat = 3

    var body: some View {
        if fillsHeight {
            fillingBody
        } else {
            growingBody
        }
    }

    private var fadesFilled: Bool {
        ComposerLiveWordsBox.fadesAtTop(content: contentHeight, box: boxHeight)
    }

    private var fillingBody: some View {
        let _ = dynamicTypeSize
        let metrics = AgentComposerUITextView.typographyMetrics(for: .current)
        let lineHeight = metrics.bodyFont.lineHeight
        let verticalInset = AgentComposerUITextView.verticalTextInset(isMonospaced: false, traits: .current)
        return Color.clear
            .frame(minHeight: lineHeight, maxHeight: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { boxHeight = $0 }
            .overlay(alignment: .bottomLeading) {
                content
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .clipped()
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: fadesFilled ? .clear : .black, location: 0),
                        .init(color: .black, location: fadesFilled ? 0.35 : 0),
                    ],
                    startPoint: .top, endPoint: .bottom)
            }
            .padding(.top, verticalInset)
            .accessibilityElement(children: .combine)
    }

    private var growingBody: some View {
        let _ = dynamicTypeSize
        let metrics = AgentComposerUITextView.typographyMetrics(for: .current)
        let lineHeight = metrics.bodyFont.lineHeight
        let cap = (lineHeight * Self.maximumLines).rounded(.up)
        let verticalInset = AgentComposerUITextView.verticalTextInset(isMonospaced: false, traits: .current)
        let textHeight = ComposerLiveWordsBox.grownHeight(peak: peakHeight, content: 0, cap: cap, lineHeight: lineHeight)
        let containerHeight = max(metrics.bodySingleLineHeight, textHeight + verticalInset * 2)
        return content
            .font(.body)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                contentHeight = height
                peakHeight = max(peakHeight, min(height, cap))
            }
            .frame(height: textHeight, alignment: .bottom)
            .clipped()
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: ComposerLiveWordsBox.fadesAtTop(content: contentHeight, box: cap) ? .clear : .black, location: 0),
                        .init(color: .black, location: ComposerLiveWordsBox.fadesAtTop(content: contentHeight, box: cap) ? 0.35 : 0),
                    ],
                    startPoint: .top, endPoint: .bottom)
            }
            .padding(.top, verticalInset)
            .frame(minHeight: containerHeight, alignment: .topLeading)
            .accessibilityElement(children: .combine)
    }

    private var content: some View {
        // Blinks the caret by redrawing the text twice a second.
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let caretShows = showsCaret
                && Int(timeline.date.timeIntervalSinceReferenceDate * 2) % 2 == 0
            if draft.isEmpty, heard.text.isEmpty, let placeholder {
                Text(caret(shows: caretShows)) + Text(placeholder).foregroundStyle(.secondary)
            } else {
                Text(attributed(caret: caret(shows: caretShows)))
            }
        }
    }

    private func attributed(caret: AttributedString) -> AttributedString {
        ComposerLiveVoiceRecorder.attributedDraft(
            draft: draft, selection: selection, heard: heard, caret: caret)
    }

    /// A thin bar in the tint, like the input's caret; clear while it blinks
    /// off, so the text never shifts.
    private func caret(shows: Bool) -> AttributedString {
        var caret = AttributedString("\u{258F}")
        caret.foregroundColor = shows ? Color.accentColor : .clear
        return caret
    }
}

private struct ComposerRecordingDot: View {
    @State private var isDim = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(Color(uiColor: .systemRed))
            .frame(width: 8, height: 8)
            .opacity(reduceMotion ? 1 : (isDim ? 0.25 : 1))
            .animation(
                reduceMotion ? nil : .easeInOut(duration: 0.6).repeatForever(autoreverses: true),
                value: isDim)
            .onAppear {
                if !reduceMotion { isDim = true }
            }
            .onChange(of: reduceMotion) { _, reduced in
                isDim = !reduced
            }
            .accessibilityHidden(true)
    }
}

/// Why a streaming recording could not start or finish, with what can fix it.
private struct ComposerLiveVoiceFailure: View {
    let failure: VoiceInputFailure
    let downloadModel: () -> Void
    let restart: () -> Void
    let retry: () -> Void
    let openVoiceInputSettings: () -> Void
    let dismiss: () -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 6) {
                Image(systemName: failure.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(Color(uiColor: .systemBackground).opacity(0.55), in: Circle())
                    .accessibilityHidden(true)
                Text(failure.message)
                    .font(.headline)
                if let detail = failure.detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Dismiss", action: dismiss)
                    .buttonStyle(.borderless)
                if failure.opensMicrophoneSettings,
                    let url = URL(string: UIApplication.openSettingsURLString)
                {
                    Button("Open Settings") { openURL(url) }
                        .buttonStyle(.borderedProminent)
                }
                if failure.opensVoiceInputSettings {
                    Button("Voice Input Settings", action: openVoiceInputSettings)
                        .buttonStyle(.borderedProminent)
                }
                if failure.downloadsModel {
                    Button("Download", action: downloadModel)
                        .buttonStyle(.borderedProminent)
                }
                if failure.canRetry {
                    Button("Retry", action: retry)
                        .buttonStyle(.borderedProminent)
                }
                if failure.restarts {
                    Button("Try Again", action: restart)
                        .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.voice-failure")
    }
}

/// The speech model on its way; recording starts once it is installed.
private struct ComposerLiveVoiceDownload: View {
    let progress: Double
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 6) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(Color(uiColor: .systemBackground).opacity(0.55), in: Circle())
                    .accessibilityHidden(true)
                Text("Downloading Speech Model…")
                    .font(.headline)
                Text("Recording starts once it is installed.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ProgressView(value: progress)
                    .frame(maxWidth: 220)
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            HStack {
                Spacer(minLength: 0)
                Button("Cancel", action: cancel)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}

enum ComposerLiveWordsBox {
    static func fillingHeight(available: CGFloat, lineHeight: CGFloat) -> CGFloat {
        max(lineHeight, available)
    }

    static func grownHeight(peak: CGFloat, content: CGFloat, cap: CGFloat, lineHeight: CGFloat) -> CGFloat {
        max(lineHeight, max(peak, min(content, cap)))
    }

    static func fadesAtTop(content: CGFloat, box: CGFloat) -> Bool {
        content > box
    }
}
