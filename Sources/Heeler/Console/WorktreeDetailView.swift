import SwiftUI
import UIKit
import HeelerCore

struct WorktreeDetailView: View {
    @State private var store: WorktreeDetailStore
    /// Where a failure goes once the sheet is off screen.
    let reportAfterLeaving: ((String) -> Void)?
    let onRemoved: (WorktreeRemovalReceipt) -> Void
    @Environment(\.dismiss) private var dismiss

    init(
        store: WorktreeDetailStore,
        reportAfterLeaving: ((String) -> Void)? = nil,
        onRemoved: @escaping (WorktreeRemovalReceipt) -> Void
    ) {
        _store = State(initialValue: store)
        self.reportAfterLeaving = reportAfterLeaving
        self.onRemoved = onRemoved
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Linked Worktree") {
                    LabeledContent("Repository", value: store.checkout.repoName)
                    branchRow
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Checkout Path")
                            .foregroundStyle(.secondary)
                        Text(store.checkout.checkoutPath)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if store.canShowChanges {
                    Section {
                        Button("Show Changes", systemImage: "plus.forwardslash.minus") {
                            store.showChanges()
                        }
                    }
                }

                Section {
                    Button("Remove Worktree", role: .destructive) {
                        store.prepareConfirmation()
                    }
                    .disabled(!store.canRemove)
                    if store.removalPhase == .removing {
                        ProgressView("Removing worktree")
                    }
                } footer: {
                    if store.removalPhase == .unconfirmed {
                        Text(WorktreeRemovalError.outcomeUnconfirmed.message)
                    } else if case .stale(let message) = store.removalPhase {
                        Text(message)
                    } else {
                        Text(
                            "Deletes this checkout and closes its workspace. No branch is deleted."
                        )
                    }
                }
            }
            .navigationTitle("Worktree")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                store.confirmation?.title ?? String(localized: "Remove worktree?"),
                isPresented: confirmationPresented,
                titleVisibility: .visible
            ) {
                Button("Remove Worktree", role: .destructive) {
                    guard let request = store.beginRemoval() else { return }
                    Task { await store.finishRemoval(request) }
                }
                Button("Cancel", role: .cancel) { store.cancelConfirmation() }
            } message: {
                Text(store.confirmation?.message ?? "")
            }
            .alert(
                feedbackTitle,
                isPresented: feedbackPresented
            ) {
                feedbackActions
            } message: {
                Text(store.feedbackMessage)
            }
            .onChange(of: store.removalPhase) { _, phase in
                guard case .removed(let receipt) = phase else { return }
                onRemoved(receipt)
                dismiss()
            }
            .onAppear { store.didReturnToScreen() }
            .onDisappear { store.didLeaveScreen(reportingTo: reportAfterLeaving) }
            .task { await store.loadBranchIfNeeded() }
            .task { await store.loadRemovalRiskIfNeeded() }
        }
    }

    private var confirmationPresented: Binding<Bool> {
        Binding(
            get: { store.confirmation != nil },
            set: { if !$0 { store.cancelConfirmation() } })
    }

    private var feedbackPresented: Binding<Bool> {
        Binding(
            get: { store.showsFeedback },
            set: { presented in
                if !presented { store.dismissFeedback() }
            })
    }

    @ViewBuilder
    private var feedbackActions: some View {
        if store.refusalOffersChanges {
            Button("Show Changes") { store.showChanges() }
        }
        if let command = store.refusalCommand {
            // Captured when the alert is built, so the copy does not depend
            // on whether this action or the alert's dismissal runs first.
            Button("Copy Command") {
                UIPasteboard.general.string = command
                store.dismissFeedback()
            }
        }
        Button("OK", role: .cancel) { store.dismissFeedback() }
    }

    private var feedbackTitle: String {
        switch store.removalPhase {
        case .unconfirmed: String(localized: "Removal Unconfirmed")
        default: String(localized: "Couldn't Remove Worktree")
        }
    }

    @ViewBuilder
    private var branchRow: some View {
        HStack {
            Text("Branch")
            Spacer()
            switch store.branch {
            case .loading:
                Text("Loading…").foregroundStyle(.secondary)
            case .named(let name):
                Text(name).font(.body.monospaced())
            case .detached:
                Text("Detached HEAD")
            case .unavailable:
                Text("Unavailable").foregroundStyle(.secondary)
                Button("Retry") { Task { await store.retryBranch() } }
                    .buttonStyle(.borderless)
            }
        }
    }
}
