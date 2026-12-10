import SwiftUI
import HeelerCore

struct WhatsNewChatResumeTip: View {
    static let maximumWidth: CGFloat = 380

    let store: WhatsNewStore
    let keyboardInset: TerminalKeyboardInset
    let isInputFocused: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var highlight: WhatsNewHighlight? {
        store.highlights.first { $0.id == WhatsNewHighlight.chatResumeCommandID }
    }

    private var isShown: Bool {
        !store.isAwaitingProtectedData && !store.isChatResumeTipDone
            && !keyboardInset.isKeyboardShown(focused: isInputFocused)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if isShown, let highlight {
                card(highlight)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: isShown)
    }

    private func card(_ highlight: WhatsNewHighlight) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            WhatsNewMediaView(media: highlight.media, isActive: true, cornerRadius: 16)
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Switch Conversations with /resume", comment: "Chat tip title for the /resume command")
                        .font(.headline)
                    Text(
                        "Type /resume to list this Agent's other conversations. Read one, then switch.",
                        comment: "Chat tip for the /resume command")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    store.chatResumeTipDidFinish()
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color(.tertiarySystemFill), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Close Tip", comment: "Closes the Chat tip for the /resume command"))
            }
            .padding(.top, 12)
            .padding(.horizontal, 4)
            .padding(.bottom, 2)
        }
        .padding(12)
        .background(
            Color(.secondarySystemBackground),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
        .frame(maxWidth: Self.maximumWidth)
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .accessibilityElement(children: .contain)
    }
}
