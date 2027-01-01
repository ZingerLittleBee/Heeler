import SwiftUI

enum AddHostMethod: String, Identifiable {
    case ssh
    case rexByTailscale

    var id: Self { self }
}

struct AddHostMenuItems: View {
    let onChoose: @MainActor (AddHostMethod) -> Void

    var body: some View {
        Button {
            onChoose(.ssh)
        } label: {
            Text("SSH")
            Text("All backends")
            Image(systemName: "terminal")
        }
        .accessibilityIdentifier("hosts.add.ssh")
        Button {
            onChoose(.rexByTailscale)
        } label: {
            Text(verbatim: "Rex by Tailscale")
            Text("Rex only, without SSH")
            Image(systemName: "point.3.connected.trianglepath.dotted")
        }
        .accessibilityIdentifier("hosts.add.rexByTailscale")
    }
}
