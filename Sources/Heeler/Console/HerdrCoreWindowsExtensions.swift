import Foundation
import SwiftUI
import HeelerCore
import HeelerDomain

/// Names each folder before anything is written.
struct HeelersExtensionSheet: View {
    @State private var flow: HeelersExtensionFlow
    @Environment(\.dismiss) private var dismiss

    init(flow: HeelersExtensionFlow) {
        _flow = State(initialValue: flow)
    }

    var body: some View {
        NavigationStack {
            List { content }
                .task { await flow.load() }
                .navigationTitle("Add Heeler's Extension")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(ConsoleStatusSheetPresentationModifier.formBackground)
    }

    @ViewBuilder
    private var content: some View {
        switch flow.phase {
        case .locating:
            ProgressView()
        case .ready(let folders):
            folderSection(
                folders,
                footer: flow.readyFooter
                    ?? String(localized: "Expect Pi and Oh My Pi to load what is in these folders for every session on this Host. The extension only tells Chat which conversation a session is in."))
            Section {
                Button(
                    folders.count == 1
                        ? String(localized: "Add to This Folder") : String(localized: "Add to \(folders.count) Folders")
                ) {
                    Task { await flow.confirm() }
                }
                .accessibilityIdentifier("chat.windowsExtension.confirm")
            }
        case .writing(let folders):
            folderSection(folders, footer: nil)
            ProgressView()
        case .written(let folders):
            folderSection(folders, footer: String(localized: "Added. Start the Agent again to load it, and Chat follows its conversation."))
        case .failed(let message):
            Text(message)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("chat.windowsExtension.failure")
        }
    }

    private func folderSection(_ folders: [String], footer: String?) -> some View {
        Section {
            ForEach(folders, id: \.self) { folder in
                Text(WindowsStagePath.windowsPath(fromSFTP: folder) ?? folder)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
            }
        } footer: {
            if let footer { Text(footer) }
        }
    }
}
