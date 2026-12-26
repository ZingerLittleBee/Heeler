import HeelerCore
import HeelerDomain
import HeelerExtensionCore
import SwiftUI

struct SendToPickerPresentation: Equatable {
    static let searchThreshold = 5
    static let rowHeight: CGFloat = 54

    let isPopover: Bool
    let height: CGFloat

    init(isPopover: Bool, rowCount: Int, rowHeight: CGFloat, windowHeight: CGFloat, covering keyboard: CGFloat) {
        self.isPopover = isPopover
        let offersSearch = rowCount > Self.searchThreshold
        let chrome: CGFloat = isPopover ? offersSearch ? 110 : 60 : offersSearch ? 134 : 86
        let fitted = rowCount == 0 ? 150 : CGFloat(rowCount) * rowHeight + chrome
        height = max(min(fitted, windowHeight * 0.6), isPopover ? 0 : keyboard)
    }
}

struct SendToPicker: View {
    let presentation: SendToPickerPresentation
    let hostName: String
    let rows: @MainActor () -> [SendToRow]
    let selectedID: SendToTarget.ID?
    let pick: (SendToTarget) -> Void
    let cancel: () -> Void

    @State private var query = ""
    @FocusState private var isSearching: Bool
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        let rows = rows()
        let offersSearch = rows.count > SendToPickerPresentation.searchThreshold
        if presentation.isPopover {
            VStack(spacing: 0) {
                Text("Send Next Message To")
                    .font(.headline)
                    .padding(.top, 16)
                    .padding(.bottom, offersSearch ? 0 : 8)
                    .accessibilityAddTraits(.isHeader)
                list(rows, offersSearch: offersSearch, cancelsBesideSearch: false)
            }
            .frame(
                minWidth: 380, idealWidth: 380, maxWidth: 380,
                minHeight: 0, idealHeight: presentation.height, maxHeight: presentation.height,
                alignment: .top)
        } else {
            let isShort = verticalSizeClass == .compact && offersSearch
            NavigationStack {
                list(rows, offersSearch: offersSearch, cancelsBesideSearch: isShort)
                    .toolbar(isShort ? .hidden : .visible, for: .navigationBar)
                    .navigationTitle("Send Next Message To")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel", action: cancel)
                        }
                    }
            }
            .presentationDetents([.height(presentation.height), .large])
            .presentationDragIndicator(.visible)
        }
    }

    @ViewBuilder
    private func list(_ rows: [SendToRow], offersSearch: Bool, cancelsBesideSearch: Bool) -> some View {
        let matches = offersSearch ? rows.filter { $0.target.matches(query) } : rows
        VStack(spacing: 0) {
            if offersSearch {
                HStack(spacing: 10) {
                    searchField(count: rows.count)
                    if cancelsBesideSearch { Button("Cancel", action: cancel) }
                }
                .padding(.horizontal, 16)
                .padding(.top, cancelsBesideSearch ? 14 : presentation.isPopover ? 10 : 4)
                .padding(.bottom, 8)
            }
            if rows.isEmpty {
                placeholder(Text("No other Agents on \(hostName)"))
            } else if matches.isEmpty {
                placeholder(Text("No Agent matches “\(query)”"))
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(matches) { @Sendable row in
                            MainActorContent { button(for: row) }
                        }
                    }
                    .padding(.bottom, 8)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.sendTo.picker")
    }

    private func searchField(count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search \(count) Agents on \(hostName)", text: $query)
                .focused($isSearching)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
                .accessibilityIdentifier("composer.sendTo.search")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                        .frame(width: 28, height: 40)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.trailing, -6)
                .accessibilityLabel("Clear Search")
            }
        }
        .frame(minHeight: 40)
        .padding(.horizontal, 12)
        .background(Color(uiColor: .tertiarySystemFill), in: .capsule)
        .contentShape(.capsule)
        .onTapGesture { isSearching = true }
    }

    private func placeholder(_ text: Text) -> some View {
        text
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.top, 26)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func button(for row: SendToRow) -> some View {
        let isSelected = row.id == selectedID
        return Button {
            pick(row.target)
        } label: {
            HStack(spacing: 0) {
                SendToRowLabel(row: row, isInline: false)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                        .padding(.trailing, 20)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(SendToRowButtonStyle())
        .disabled(row.refusal != nil)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct SendToRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.primary.opacity(configuration.isPressed ? 0.08 : 0))
            .contentShape(.rect)
    }
}

struct SendToRowLabel: View {
    let row: SendToRow
    let isInline: Bool

    private var isRefused: Bool { !isInline && row.refusal != nil }

    private var detail: String {
        isRefused ? row.refusal?.errorDescription ?? row.target.detail : row.target.detail
    }

    var body: some View {
        HStack(spacing: isInline ? 10 : 12) {
            AgentStatusAvatar(
                mark: AgentKindMark(kind: row.kind), status: row.status, diameter: isInline ? 28 : 34)
                .opacity(isRefused ? 0.5 : 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: row.target.name)
                    .font(isInline ? .subheadline.weight(.medium) : .body)
                    .foregroundStyle(isRefused ? .secondary : .primary)
                if !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(isInline ? .caption : .footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, isInline ? 16 : 20)
        .padding(.vertical, 4)
        .frame(minHeight: isInline ? 48 : SendToPickerPresentation.rowHeight)
        .accessibilityElement(children: .combine)
        .accessibilityValue(row.status.displayTitle ?? "")
    }
}

struct ComposerSendToLine: View {
    enum Phase: Equatable {
        case chosen
        case sending
        case sent
        case held
        case failed
    }

    let phase: Phase
    let target: SendToTarget
    let rows: @MainActor () -> [SendToRow]
    let change: () -> Void
    let open: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            glyph
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            Button(action: change) {
                words
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .contentShape(.rect.inset(by: -7))
            }
            .buttonStyle(.plain)
            .disabled(phase == .sending)
            .accessibilityHint(phase == .sending ? Text(verbatim: "") : Text("Chooses another Agent"))
            .accessibilityIdentifier("composer.sendTo.recipient")
            Spacer(minLength: 0)
            if phase == .sent || phase == .held || phase == .failed {
                Button(action: open) {
                    Text("Open")
                        .fontWeight(.medium)
                        .foregroundStyle(.tint)
                        .contentShape(.rect.inset(by: -7))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Agent")
                .accessibilityIdentifier("composer.sendTo.open")
            }
            if phase != .sending {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 24, alignment: .trailing)
                        .contentShape(.rect.inset(by: -9))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(dismissLabel)
                .accessibilityIdentifier("composer.sendTo.notice.dismiss")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .frame(minHeight: 24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("composer.sendTo.notice")
    }

    private var name: Text {
        Text(verbatim: target.name).fontWeight(.semibold).foregroundStyle(Color.primary)
    }

    private var words: Text {
        switch phase {
        case .chosen:
            Text("To \(name)", comment: "Recipient of the message above the message field: swarm member name")
        case .sending:
            Text("Sending to \(name)", comment: "Above the message field while a message goes to another Agent")
        case .sent:
            Text("Sent to \(name)")
        case .held:
            Text(
                "Approve on \(name) within 5 min",
                comment: "Above the message field: Claude Code holds the message until it is approved on that Agent")
        case .failed:
            Text("Not sent to \(name)", comment: "Above the message field: a message to another Agent did not go")
                .foregroundStyle(.errorInk)
        }
    }

    private var dismissLabel: Text {
        switch phase {
        case .chosen, .failed: Text("Stop sending to \(target.name)")
        case .sending, .sent, .held: Text("Dismiss")
        }
    }

    @ViewBuilder
    private var glyph: some View {
        switch phase {
        case .chosen, .held, .failed:
            if let row = rows().first(where: { $0.id == target.id }) {
                AgentStatusAvatar(mark: AgentKindMark(kind: row.kind), status: row.status, diameter: 20)
            } else {
                Image(systemName: "arrowshape.turn.up.right")
            }
        case .sending:
            ProgressView().controlSize(.mini)
        case .sent:
            Image(systemName: "checkmark")
                .fontWeight(.semibold)
                .foregroundStyle(Color(uiColor: AgentStatus.done.inkUIColor))
        }
    }
}
