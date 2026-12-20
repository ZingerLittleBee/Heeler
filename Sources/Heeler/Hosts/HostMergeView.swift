import SwiftUI
import HeelerCore
import HeelerDomain

extension EnvironmentValues {
    @Entry var hostMergeDependencies = HostMergeDependencies()
}

struct HostMergeCard: View {
    let proposal: HostMergeProposal
    let review: () -> Void
    let notNow: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: review) {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.triangle.merge")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.tint)
                        .frame(width: 30, height: 30)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(proposal.keep.name) and \(proposal.fold.name) look like one machine")
                            .font(.headline)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Text("They present the same SSH host key. Merge them into one Host.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            HostUpdatePill(title: String(localized: "Review"), isProminent: true, action: review)
        }
        .frame(minHeight: 44)
        .swipeActions(edge: .trailing) {
            Button("Not Now", action: notNow).tint(.gray)
        }
        .accessibilityIdentifier("hosts.merge.card")
    }
}

struct HostMergeSheet: View {
    let proposal: HostMergeProposal
    let isMerging: Bool
    let merge: () -> Void
    let notNow: () -> Void
    let cancel: () -> Void

    private var plan: HostMergePlan { HostMergePlan(keep: proposal.keep, fold: proposal.fold) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(proposal.keep.name, systemImage: "checkmark.circle.fill")
                        .symbolRenderingMode(.multicolor)
                } header: {
                    Text("Keep")
                } footer: {
                    Text("Keeps its name, password, Notification Key and settings.")
                }
                Section {
                    Label(proposal.fold.name, systemImage: "arrow.triangle.merge")
                } header: {
                    Text("Fold In")
                } footer: {
                    Text("Its addresses become Routes. Its Chats, pins, files and other settings on this device move to the Host you keep, then it is removed.")
                }
                Section {
                    ForEach(plan.routes) { route in
                        HostRouteLabel(kind: HostRouteKind(route)) {
                            Text(route.endpointDescription.wrappingAtAddressSeparators)
                                .font(.body.monospaced())
                                .accessibilityLabel(route.endpointDescription)
                        } subtitle: {
                            EmptyView()
                        }
                    }
                } header: {
                    Text("Routes After Merge")
                } footer: {
                    Text("Heeler tries every Route and keeps the first that reaches the machine. Both Hosts trust the same host key (\(proposal.sharedKey.displayString)), and use the same account and sign-in.")
                }
                Section {
                    Button(action: merge) {
                        HStack {
                            Spacer()
                            if isMerging { ProgressView() } else { Text("Merge into One Host").fontWeight(.semibold) }
                            Spacer()
                        }
                    }
                    .disabled(isMerging)
                    .accessibilityIdentifier("hosts.merge.confirm")
                    Button("Not Now", action: notNow)
                        .disabled(isMerging)
                        .accessibilityIdentifier("hosts.merge.notNow")
                }
            }
            .navigationTitle("Merge Hosts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel).disabled(isMerging)
                }
            }
        }
        .interactiveDismissDisabled(isMerging)
    }
}
