import SwiftUI
import HeelerCore
import HeelerDomain


/// Below a core Host's checks, while its core carries leaked variables.
struct HerdrCoreEnvironmentSection: View {
    let notice: HerdrCoreEnvironmentNotice
    var serverKind: ServerKind = .herdrCore

    var body: some View {
        Section {
            ForEach(notice.variables) { @Sendable variable in
                MainActorContent {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: variable.name)
                            .font(.callout.monospaced())
                        Text(variable.breaks)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("hosts.detail.coreEnvironment.\(variable.name)")
                }
            }
        } header: {
            Text(serverKind == .tmux ? String(localized: "Tmux Environment") : String(localized: "Core Environment"))
        } footer: {
            Text(HerdrCoreEnvironmentNotice.fix(for: serverKind))
                .accessibilityIdentifier("hosts.detail.coreEnvironment.fix")
        }
    }
}
