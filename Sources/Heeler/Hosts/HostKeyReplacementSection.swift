import SwiftUI
import HeelerDomain

/// A changed host key, right under the status it left failed: the new key, the
/// command that prints it on the machine, then the trust.
struct HostKeyReplacementSection: View {
    let replacement: HostKeyReplacement
    /// Asks for the confirmation that replaces the trusted key.
    let onTrust: () -> Void

    @State private var didCopyCommand = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("New key")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                // One line: a wrapped fingerprint gains hyphens that are
                // not in it.
                Text(replacement.presented.displayString)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(replacement.checkPrompt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(replacement.fingerprintCommand)
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .textSelection(.enabled)
            }
            Button {
                UIPasteboard.general.string = replacement.fingerprintCommand
                didCopyCommand = true
            } label: {
                Label {
                    Text(didCopyCommand ? "Copied" : "Copy Command")
                } icon: {
                    // The tall two-page glyph otherwise outgrows the text.
                    Image(systemName: didCopyCommand ? "checkmark" : "doc.on.doc")
                        .font(.footnote)
                }
            }
            Button(replacement.trustActionTitle, systemImage: "key.horizontal", role: .destructive) {
                onTrust()
            }
            // A List row tints the icon with the accent color; the role
            // only reddens the title.
            .listItemTint(.red)
        } footer: {
            Text(replacement.verificationNote)
        }
        .onChange(of: replacement) { didCopyCommand = false }
    }
}

extension View {
    /// The confirmation before a changed key replaces the trusted one. An
    /// alert, which a page may also open on its own: iOS 26 shows a
    /// confirmation dialog as a popover without Cancel.
    func hostKeyReplacementAlert(
        _ replacement: HostKeyReplacement?, isPresented: Binding<Bool>, trust: @escaping @MainActor () -> Void
    ) -> some View {
        alert(replacement?.confirmationTitle ?? "", isPresented: isPresented, presenting: replacement) { _ in
            Button("Trust New Key", role: .destructive) { trust() }
            Button("Cancel", role: .cancel) {}
        } message: { replacement in
            Text(replacement.confirmationMessage)
        }
    }
}
