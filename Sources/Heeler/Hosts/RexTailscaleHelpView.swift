import SwiftUI

struct RexTailscaleHelpView: View {
    private enum Way: CaseIterable {
        case macApp
        case commandLine
    }

    let onScan: @MainActor () -> Void
    @State private var way = Way.macApp

    var body: some View {
        List {
            Section {
                Picker("Where", selection: $way) {
                    Text("Mac App").tag(Way.macApp)
                    Text("Command Line").tag(Way.commandLine)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
                .accessibilityIdentifier("hosts.rex.help.way")
            }
            Section {
                switch way {
                case .macApp:
                    step(1, "Open Rex's settings", detail: Text(verbatim: "Settings › Server › Tailscale"))
                    step(2, "Turn on Serve over Tailscale")
                    step(3, "Sign in to Tailscale", detail: Text("With the same account as on this device"))
                    step(4, "Show the code", detail: Text(verbatim: "Settings › Server › Pair from Another Device"))
                case .commandLine:
                    step(1, "Turn on Tailscale", detail: command("rex server tailscale on"))
                    step(2, "Open the sign-in link it shows", detail: command("rex server status"))
                    step(3, "Show the code", detail: command("rex server tailscale pair"))
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Rex joins your tailnet as a device of its own, named rex. The tailnet needs MagicDNS and HTTPS certificates turned on.")
                    if way == .commandLine {
                        Text("On Linux, install openssh-server too: Heeler reads chats and files through it. Its service can stay off. On Windows, only terminals work this way.")
                    }
                }
            }
            Section {
                Button(action: onScan) {
                    Label("Scan", systemImage: "qrcode.viewfinder")
                }
                .accessibilityIdentifier("hosts.rex.help.scan")
            } footer: {
                Text("Scanning finds the right computer without the list.")
            }
        }
        .listSectionSpacing(.compact)
        .contentMargins(.top, 8, for: .scrollContent)
        .readableColumnPage()
        .navigationTitle("Turn On Rex")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func command(_ text: String) -> Text {
        Text(verbatim: text).monospaced()
    }

    private func step(_ number: Int, _ title: LocalizedStringKey, detail: Text? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(number, format: .number)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    detail
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 24 }
        .accessibilityElement(children: .combine)
    }
}
