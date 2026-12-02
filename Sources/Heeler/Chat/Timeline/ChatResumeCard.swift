import SwiftUI

struct ChatResumeCard: View {
    let offer: EndedResumeOffer
    let resume: () -> Void
    let openTerminal: () -> Void
    let showAgent: (ConsoleAgent.ID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(offer.program.displayName) exited")
                    .font(.headline)
                explanation
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("chat.resume-card")
    }

    @ViewBuilder
    private var explanation: some View {
        switch offer.phase {
        case .failed(let message):
            Text(verbatim: message)
        case .continuesIn:
            Text("The conversation continues in another Agent.")
        case .resuming, nil:
            if offer.hostName.isEmpty {
                Text("The conversation is saved on the Host. Resume it to keep going where it stopped.")
            } else {
                Text("The conversation is saved on \(offer.hostName). Resume it to keep going where it stopped.")
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch offer.phase {
        case .resuming(let command):
            HStack(spacing: 10) {
                ProgressView()
                VStack(alignment: .leading, spacing: 2) {
                    Text("Resuming…")
                        .font(.subheadline.weight(.medium))
                    Text(verbatim: command)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .accessibilityElement(children: .combine)
        case .continuesIn(let next):
            Button {
                showAgent(next)
            } label: {
                Text("Show Agent")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        case .failed, nil:
            VStack(spacing: 4) {
                Button(action: resume) {
                    Label(offer.phase == nil ? String(localized: "Resume") : String(localized: "Try Again"), systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("chat.resume")
                Button("Open Terminal", action: openTerminal)
                    .buttonStyle(.borderless)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }
}
