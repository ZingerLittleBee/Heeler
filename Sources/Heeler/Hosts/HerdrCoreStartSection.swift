import SwiftUI
import HeelerDomain




/// Below a core Host's checks: its Start or the instructions it has instead,
/// and what came of the last Start.
struct HerdrCoreStartSection: View {
    let store: HostOnboardingStore

    var body: some View {
        if store.coreStartOffer != nil || store.coreStart.note != nil {
            Section {
                switch store.coreStartOffer {
                case .start:
                    startButton
                case .instructions(let command), .windowsInstructions(let command):
                    instructions(command)
                case nil:
                    EmptyView()
                }
            } footer: {
                if let note = store.coreStart.note {
                    Text(note)
                        .accessibilityIdentifier("hosts.detail.coreStart.note")
                }
            }
        }
        if store.tmuxStartOffer != nil || store.tmuxStart.note != nil {
            Section {
                switch store.tmuxStartOffer {
                case .start:
                    tmuxStartButton
                case .instructions(let command):
                    tmuxInstructions(command)
                case nil:
                    EmptyView()
                }
            } footer: {
                if let note = store.tmuxStart.note {
                    Text(note)
                        .accessibilityIdentifier("hosts.detail.tmuxStart.note")
                }
            }
        }
    }

    private var startButton: some View {
        Button {
            store.requestCoreStart()
        } label: {
            HStack {
                Text(store.coreStart == .running ? String(localized: "Starting Herdr Core…") : String(localized: "Start Herdr Core"))
                if store.coreStart == .running {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .disabled(store.coreStart == .running)
        .accessibilityIdentifier("hosts.detail.coreStart")
        .alert(
            "Start Herdr Core?",
            isPresented: confirmationPresented,
            presenting: store.coreStartConfirmation
        ) { _ in
            Button("Start") { Task { await store.confirmCoreStart() } }
            Button("Cancel", role: .cancel) { store.cancelCoreStart() }
        } message: { confirmation in
            Text(confirmation.message)
        }
    }

    private var tmuxStartButton: some View {
        Button {
            store.requestTmuxStart()
        } label: {
            HStack {
                Text(store.tmuxStart == .running ? String(localized: "Starting Tmux…") : String(localized: "Start Tmux"))
                if store.tmuxStart == .running {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .disabled(store.tmuxStart == .running)
        .accessibilityIdentifier("hosts.detail.tmuxStart")
        .alert(
            "Start Tmux?",
            isPresented: tmuxConfirmationPresented,
            presenting: store.tmuxStartConfirmation
        ) { _ in
            Button("Start") { Task { await store.confirmTmuxStart() } }
            Button("Cancel", role: .cancel) { store.cancelTmuxStart() }
        } message: { confirmation in
            Text(confirmation.message)
        }
    }

    private func instructions(_ command: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let explanation = store.coreStartOffer?.explanation {
                Text(explanation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .accessibilityIdentifier("hosts.detail.coreStart.command")
        }
    }

    private func tmuxInstructions(_ command: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let explanation = store.tmuxStartOffer?.explanation {
                Text(explanation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(command)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .accessibilityIdentifier("hosts.detail.tmuxStart.command")
        }
    }

    private var confirmationPresented: Binding<Bool> {
        Binding(
            get: { store.coreStartConfirmation != nil },
            set: { _ in })
    }

    private var tmuxConfirmationPresented: Binding<Bool> {
        Binding(
            get: { store.tmuxStartConfirmation != nil },
            set: { _ in })
    }
}



