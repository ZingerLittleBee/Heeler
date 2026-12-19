import SwiftUI
import UniformTypeIdentifiers
import HeelerCore
import HeelerDomain

/// Settings > Export & Import Settings: exports and merges non-secret `.heelerconfig`
/// snapshots. Import is strictly merge-only so existing Hosts keep their Keychain
/// passwords, Notification Keys, Known Hosts fingerprints, and cached Chats.
struct ConfigurationTransferSettingsView: View {
    let terminal: TerminalSettings
    let appearance: AppAppearanceSettings
    let relaySettings: NotificationRelaySettings
    let console: ConsoleStore

    @Environment(HostStore.self) private var hostStore: HostStore?
    @Environment(OverlayNetworkStore.self) private var overlayNetworks: OverlayNetworkStore?
    @Environment(VoiceInputSession.self) private var voiceInput: VoiceInputSession?
    @Environment(AgentInputModeSettings.self) private var inputMode: AgentInputModeSettings?
    @Environment(AgentDetailSurfaceSettings.self) private var detailSurface: AgentDetailSurfaceSettings?

    @State private var exportDocument: ConfigurationDocument?
    @State private var isExporting = false
    @State private var isImporting = false
    @State private var presentedSheet: PresentedTransferSheet?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var deferredErrorMessage: String?

    private var isCatalogUnavailable: Bool {
        hostStore?.isCatalogUnavailable ?? true
    }

    private var unreadableHostKinds: [String] {
        guard let hostStore, !hostStore.isCatalogUnavailable else { return [] }
        var kinds: [String] = []
        if hostStore.coreCatalogLoadError != nil {
            kinds.append(ServerKind.herdrCore.displayName)
        }
        if hostStore.tmuxCatalogLoadError != nil {
            kinds.append(ServerKind.tmux.displayName)
        }
        if hostStore.rexCatalogLoadError != nil {
            kinds.append(ServerKind.rex.displayName)
        }
        return kinds
    }

    private var isOverlayCatalogUnreadable: Bool {
        overlayNetworks?.catalogLoadError != nil
    }

    private var isSnippetCatalogUnreadable: Bool {
        terminal.snippets.catalogLoadError != nil
    }

    private var isAgentLayoutCatalogUnreadable: Bool {
        console.rowLayouts.catalogLoadError != nil
    }

    var body: some View {
        Form {
            if isCatalogUnavailable {
                Section {
                    Label {
                        Text(
                            "The Host catalog cannot be read right now. Export and import are disabled to protect your saved Hosts."
                        )
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                    .accessibilityIdentifier("settings.transfer.catalogWarning")
                }
            } else if !unreadableHostKinds.isEmpty || isOverlayCatalogUnreadable || isSnippetCatalogUnreadable || isAgentLayoutCatalogUnreadable {
                Section {
                    if !unreadableHostKinds.isEmpty {
                        Label {
                            Text(
                                "Some Host catalogs (\(unreadableHostKinds.joined(separator: ", "))) could not be read. Those Hosts are left out of exports, and imports touching them will fail until fixed."
                            )
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                    if isOverlayCatalogUnreadable {
                        Label {
                            Text(
                                "Overlay Networks could not be read on this device, so imports will skip Overlay Networks until they are fixed."
                            )
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                    if isSnippetCatalogUnreadable {
                        Label {
                            Text(
                                "Snippets could not be read on this device, so imports will skip Snippets until they are fixed."
                            )
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                    if isAgentLayoutCatalogUnreadable {
                        Label {
                            Text(
                                "Agent List Fields could not be read on this device, so imports will skip them until they are fixed."
                            )
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }

            Section {
                Button {
                    prepareExport()
                } label: {
                    Label("Export Settings…", systemImage: "square.and.arrow.up")
                }
                .disabled(isCatalogUnavailable)
                .accessibilityIdentifier("settings.transfer.export")
            } header: {
                Text("Export")
            } footer: {
                Text(
                    "Saves Hosts, routes, Overlay Networks, Snippets, and non-secret preferences to a .heelerconfig file. No passwords, private keys, certificates, API keys, or tokens are included."
                )
            }

            Section {
                Button {
                    isImporting = true
                } label: {
                    Label("Import Settings…", systemImage: "square.and.arrow.down")
                }
                .disabled(isCatalogUnavailable)
                .accessibilityIdentifier("settings.transfer.import")
            } header: {
                Text("Import")
            } footer: {
                Text(
                    "Import always merges with what is already on this device. Existing Hosts are never deleted, so their passwords, keys, and cached Chats stay intact."
                )
            }

            if let statusMessage {
                Section {
                    Label {
                        Text(statusMessage)
                    } icon: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
            }

            Section {
                Text(
                    "Always kept on this device: SSH passwords, Device Key, RSA key, Certificate Profiles, Known Hosts fingerprints, Overlay secrets, hostnames, static EasyTier IPs, config-server machine IDs, terminal zoom, Chat text size, edge dock position, Voice Input keys and consents, notification registrations, Seen marks, caches, and window state."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } header: {
                Text("Not Included")
            }
        }
        .readableColumnPage()
        .navigationTitle("Export & Import Settings")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(
            isPresented: $isExporting,
            document: exportDocument,
            contentType: .heelerConfiguration,
            defaultFilename: ConfigurationDocument.suggestedFilename()
        ) { result in
            exportDocument = nil
            switch result {
            case .success:
                statusMessage = String(localized: "Settings exported without secrets.")
            case .failure(let error):
                if !isCancellation(error) {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.heelerConfiguration, .json]
        ) { result in
            switch result {
            case .success(let url):
                loadImportPreview(from: url)
            case .failure(let error):
                if !isCancellation(error) {
                    errorMessage = error.localizedDescription
                }
            }
        }
        .sheet(item: $presentedSheet, onDismiss: presentDeferredErrorIfNeeded) { sheet in
            switch presentedSheet?.content ?? sheet.content {
            case .preview(let plan):
                ConfigurationMergePreviewSheet(
                    plan: plan,
                    skipsOverlays: isOverlayCatalogUnreadable,
                    skipsSnippets: isSnippetCatalogUnreadable,
                    skipsAgentLayouts: isAgentLayoutCatalogUnreadable,
                    unreadableHostKinds: unreadableHostKinds,
                    currentRelayURL: relaySettings.relayURL?.absoluteString,
                    onCancel: { presentedSheet = nil },
                    onMerge: { applyRelayURL in
                        applyImport(plan, applyNotificationRelayURL: applyRelayURL)
                    })
            case .outcome(let outcome):
                ConfigurationImportSummarySheet(outcome: outcome) {
                    presentedSheet = nil
                }
            }
        }
        .alert("Transfer Failed", isPresented: errorBinding) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func presentDeferredErrorIfNeeded() {
        if let pending = deferredErrorMessage {
            deferredErrorMessage = nil
            errorMessage = pending
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    private func prepareExport() {
        guard let hostStore else {
            errorMessage = ConfigurationTransferError.unreadableCatalog.message
            return
        }
        do {
            let snapshot = try ConfigurationTransferService.exportSnapshot(
                hostStore: hostStore,
                overlayNetworks: overlayNetworks,
                terminal: terminal,
                appearance: appearance,
                relaySettings: relaySettings,
                console: console,
                voiceInput: voiceInput,
                inputMode: inputMode,
                detailSurface: detailSurface)
            let data = try snapshot.encodeJSON(prettyPrinted: true)
            exportDocument = ConfigurationDocument(data: data)
            statusMessage = nil
            isExporting = true
        } catch {
            errorMessage = Self.readableErrorMessage(for: error)
        }
    }

    private func loadImportPreview(from url: URL) {
        guard let hostStore else {
            errorMessage = ConfigurationTransferError.unreadableCatalog.message
            return
        }
        do {
            let snapshot = try ConfigurationTransferService.readSnapshot(from: url)
            let plan = try ConfigurationTransferService.buildMergePlan(
                snapshot: snapshot,
                hostStore: hostStore,
                overlayNetworks: overlayNetworks,
                terminal: terminal,
                console: console,
                voiceInput: voiceInput)
            statusMessage = nil
            presentedSheet = PresentedTransferSheet(content: .preview(plan))
        } catch {
            errorMessage = Self.readableErrorMessage(for: error)
        }
    }

    private func applyImport(_ plan: ConfigurationMergePlan, applyNotificationRelayURL: Bool) {
        guard let hostStore else {
            deferredErrorMessage = ConfigurationTransferError.unreadableCatalog.message
            presentedSheet = nil
            return
        }
        do {
            let outcome = try ConfigurationTransferService.applyMergePlan(
                plan,
                hostStore: hostStore,
                overlayNetworks: overlayNetworks,
                terminal: terminal,
                appearance: appearance,
                relaySettings: relaySettings,
                console: console,
                voiceInput: voiceInput,
                inputMode: inputMode,
                detailSurface: detailSurface,
                applyNotificationRelayURL: applyNotificationRelayURL)
            presentedSheet?.content = .outcome(outcome)
            statusMessage = String(localized: "Settings merged.")
        } catch {
            deferredErrorMessage = Self.readableErrorMessage(for: error)
            presentedSheet = nil
        }
    }

    private static func readableErrorMessage(for error: any Error) -> String {
        switch error {
        case let transferError as ConfigurationTransferError:
            transferError.message
        case HostStoreError.catalogUnreadable:
            String(localized: "The saved Host catalog could not be read, so changes were not applied.")
        case HostStoreError.unknownHost:
            String(localized: "A Host in the catalog is no longer available.")
        case HostStoreError.serverKindChanged, HostStoreError.serverKindAlreadyConfirmed:
            String(localized: "A Host's Server Kind cannot be changed during import.")
        case HostStoreError.sessionNameRefused(let reason):
            reason
        case let overlayError as OverlayNetworkStoreError:
            overlayError.message
        case SnippetStoreError.catalogUnreadable:
            String(localized: "The saved Snippets could not be read, so nothing was changed.")
        case SnippetStoreError.unknownSnippet:
            String(localized: "A Snippet could not be found.")
        case AgentRowLayoutStoreError.catalogUnreadable:
            String(localized: "Agent List Fields could not be read, so nothing was changed.")
        default:
            error.localizedDescription
        }
    }

    private func isCancellation(_ error: any Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
    }
}

private enum TransferSheet {
    case preview(ConfigurationMergePlan)
    case outcome(ConfigurationImportOutcome)
}

private struct PresentedTransferSheet: Identifiable {
    let id = UUID()
    var content: TransferSheet
}

private struct ConfigurationMergePreviewSheet: View {
    let plan: ConfigurationMergePlan
    let skipsOverlays: Bool
    let skipsSnippets: Bool
    let skipsAgentLayouts: Bool
    let unreadableHostKinds: [String]
    let currentRelayURL: String?
    let onCancel: () -> Void
    let onMerge: (Bool) -> Void

    @State private var appliesPushRelay = false

    private var importedRelay: (raw: String, url: URL)? {
        guard let raw = plan.appliedPreferences.notificationRelayURL,
            let url = ConfigurationPreferencesSnapshot.validatedNotificationRelayURL(raw)
        else { return nil }
        return (raw, url)
    }

    private var relayNeedsConfirmation: Bool {
        guard let importedRelay else { return false }
        return importedRelay.url.absoluteString != currentRelayURL
    }

    private var displayedSettingsSections: [String] {
        if relayNeedsConfirmation && !appliesPushRelay {
            return plan.settingsSections.filter { $0 != ConfigurationMerger.pushRelaySectionTitle }
        }
        return plan.settingsSections
    }

    var body: some View {
        NavigationStack {
            Form {
                if !unreadableHostKinds.isEmpty {
                    Section {
                        Label {
                            Text(
                                "Some Host catalogs (\(unreadableHostKinds.joined(separator: ", "))) could not be read. Importing Hosts of those kinds will fail until fixed."
                            )
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section {
                    LabeledContent("Hosts") {
                        Text("\(plan.addedHostCount) new, \(plan.matchedHostCount) matched")
                            .monospacedDigit()
                    }
                    LabeledContent("Overlay Networks") {
                        if skipsOverlays {
                            Text("Skipped")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("\(plan.addedOverlayCount) new, \(plan.matchedOverlayCount) matched")
                                .monospacedDigit()
                        }
                    }
                    LabeledContent("Snippets") {
                        if skipsSnippets {
                            Text("Skipped")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("\(plan.addedSnippetCount) new, \(plan.matchedSnippetCount) matched")
                                .monospacedDigit()
                        }
                    }
                    if plan.addedLaunchPresetCount > 0 || plan.matchedLaunchPresetCount > 0 {
                        LabeledContent("Launch Presets") {
                            Text("\(plan.addedLaunchPresetCount) new, \(plan.matchedLaunchPresetCount) matched")
                                .monospacedDigit()
                        }
                    }
                    if plan.addedUnknownHostCount > 0 {
                        LabeledContent("Newer-build Hosts") {
                            Text("\(plan.addedUnknownHostCount) preserved")
                                .monospacedDigit()
                        }
                    }
                    if !displayedSettingsSections.isEmpty {
                        LabeledContent("Preferences") {
                            Text(displayedSettingsSections.joined(separator: ", "))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if skipsAgentLayouts && !(plan.appliedPreferences.agentRowLayouts ?? [:]).isEmpty {
                        Text("Agent List Fields will be skipped because their local catalog could not be read.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Merge Summary")
                } footer: {
                    Text(
                        "Matched Hosts keep their existing passwords, keys, certificate profiles, and cached Chats. Nothing on this device is deleted."
                    )
                }

                if relayNeedsConfirmation, let importedRelay {
                    Section {
                        LabeledContent("Imported") {
                            Text(importedRelay.raw)
                                .font(.footnote.monospaced())
                                .multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Current") {
                            if let currentRelayURL {
                                Text(currentRelayURL)
                                    .font(.footnote.monospaced())
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.trailing)
                            } else {
                                Text("Default")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if importedRelay.url.scheme?.lowercased() == "http" {
                            Label {
                                Text(
                                    "Uses unencrypted HTTP. Device tokens and notification metadata will be sent without encryption."
                                )
                                .font(.footnote)
                            } icon: {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                            }
                        }
                        Toggle("Replace Push Relay URL", isOn: $appliesPushRelay)
                    } header: {
                        Text("Push Relay")
                    } footer: {
                        Text(
                            "Future Notification Registrations on Hosts will send device tokens and notification metadata to this relay."
                        )
                    }
                }

                FollowUpItemsSection(items: plan.followUpItems)
            }
            .navigationTitle("Import Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Merge Settings") {
                        onMerge(relayNeedsConfirmation ? appliesPushRelay : true)
                    }
                    .accessibilityIdentifier("settings.transfer.merge")
                }
            }
        }
    }
}

private struct ConfigurationImportSummarySheet: View {
    let outcome: ConfigurationImportOutcome
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Hosts") {
                        Text("\(outcome.addedHostCount) new, \(outcome.matchedHostCount) matched")
                            .monospacedDigit()
                    }
                    LabeledContent("Overlay Networks") {
                        if outcome.skippedOverlaysBecauseCatalogUnreadable {
                            Text("Skipped")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("\(outcome.addedOverlayCount) new, \(outcome.matchedOverlayCount) matched")
                                .monospacedDigit()
                        }
                    }
                    LabeledContent("Snippets") {
                        if outcome.skippedSnippetsBecauseCatalogUnreadable {
                            Text("Skipped")
                                .foregroundStyle(.secondary)
                        } else {
                            Text("\(outcome.addedSnippetCount) new, \(outcome.matchedSnippetCount) matched")
                                .monospacedDigit()
                        }
                    }
                    if outcome.addedLaunchPresetCount > 0 || outcome.matchedLaunchPresetCount > 0 {
                        LabeledContent("Launch Presets") {
                            Text("\(outcome.addedLaunchPresetCount) new, \(outcome.matchedLaunchPresetCount) matched")
                                .monospacedDigit()
                        }
                    }
                    if outcome.addedUnknownHostCount > 0 {
                        LabeledContent("Newer-build Hosts") {
                            Text("\(outcome.addedUnknownHostCount) preserved")
                                .monospacedDigit()
                        }
                    }
                    if !outcome.settingsSections.isEmpty {
                        LabeledContent("Preferences") {
                            Text(outcome.settingsSections.joined(separator: ", "))
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    if outcome.skippedAgentLayoutsBecauseCatalogUnreadable {
                        Text("Agent List Fields were skipped because their local catalog could not be read.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Settings Merged")
                }

                FollowUpItemsSection(items: outcome.followUpItems)
            }
            .navigationTitle("Import Complete")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                }
            }
        }
    }
}

private struct FollowUpItemsSection: View {
    let items: [ImportFollowUpItem]

    var body: some View {
        Section {
            if items.isEmpty {
                Label {
                    Text("All imported items are ready to use on this device.")
                } icon: {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(.green)
                }
            } else {
                ForEach(items) { item in
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.body)
                            Text(item.detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: symbol(for: item))
                            .foregroundStyle(.orange)
                    }
                }
            }
        } header: {
            Text("Still Needs Setup")
        }
        .accessibilityIdentifier("settings.transfer.followUps")
    }

    private func symbol(for item: ImportFollowUpItem) -> String {
        switch item {
        case .hostPassword: "lock"
        case .hostDeviceKey, .hostRSAKey: "key"
        case .overlaySetup: "point.3.connected.trianglepath.dotted"
        case .voiceInputSetup: "mic"
        }
    }
}
