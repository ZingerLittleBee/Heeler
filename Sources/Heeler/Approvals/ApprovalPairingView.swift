import HeelerCore
import HeelerDomain
import SwiftUI

struct ApprovalPairingView: View {
    let store: ApprovalStore
    @State private var failure: String?

    var body: some View {
        List {
            if let offer = store.offer {
                Section {
                    if let number = offer.number {
                        Text(verbatim: number)
                            .font(.title2.monospacedDigit().weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .accessibilityIdentifier("approvals.number")
                        Button("The Numbers Match") {
                            do { try store.keepOffer() } catch { failure = error.localizedDescription }
                        }
                        Button("They Are Different", role: .destructive) { store.dropOffer() }
                    } else if offer.isSent {
                        Label("Waiting for the Host", systemImage: "hourglass").foregroundStyle(.secondary)
                    } else {
                        Button("Pair with \(offer.offer.name)") { Task { await store.sendOffer() } }
                            .disabled(store.isAnswering)
                    }
                } header: {
                    Text("Pair")
                } footer: {
                    if offer.number == nil {
                        Text("Next you compare a number on both screens.")
                    } else {
                        Text("The Host shows the same number. If it's different, stop on both sides.")
                    }
                }
            } else {
                Section {
                    Label("Looking for a tool to pair", systemImage: "magnifyingglass")
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("Start pairing on the Host, for example with agent-keys phone heeler, and keep this page open.")
                }
            }
            if let notice = store.pairingNotice {
                Section { Text(notice.message).foregroundStyle(.red) }
            }
            if !store.pairings.isEmpty {
                Section {
                    ForEach(store.pairings) { pairing in
                        LabeledContent(pairing.name) {
                            Text(pairing.pairedAt, style: .date)
                        }
                    }
                    .onDelete { offsets in
                        let removed = offsets.map { store.pairings[$0] }
                        do { for pairing in removed { try store.remove(pairing) } } catch {
                            failure = error.localizedDescription
                        }
                    }
                } header: {
                    Text("Paired Tools")
                } footer: {
                    Text("These tools can ask you to approve with Face ID or Touch ID on this device.")
                }
            }
        }
        .navigationTitle("Approvals")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            store.reload()
            while !Task.isCancelled {
                await store.findOffer()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .onDisappear { if store.offer?.isSent != true { store.dropOffer() } }
        .alert("Pairing Failed", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }
}
