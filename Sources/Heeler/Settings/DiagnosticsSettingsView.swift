import SwiftUI
import UniformTypeIdentifiers
import HeelerCore

struct DiagnosticsExportTransferable: Transferable, Sendable {
    let appMetadata: DiagnosticsExportBundle.AppMetadata
    let ringBuffer: DiagnosticsRingBuffer
    let metricStore: MetricKitPayloadStore
    let latencyStore: HostLatencySampleStore

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { item in
            let bundle = DiagnosticsExportBundle.capture(
                ringBuffer: item.ringBuffer,
                metricStore: item.metricStore,
                latencyStore: item.latencyStore,
                app: item.appMetadata)
            return try bundle.encodeJSON(prettyPrinted: true)
        }
        .suggestedFileName { _ in
            DiagnosticsExportBundle.suggestedFilename()
        }
    }
}

@MainActor
@Observable
final class DiagnosticsSettingsModel {
    private(set) var sshEventCount = 0
    private(set) var sshDroppedCount: UInt64 = 0
    private(set) var metricPayloadCount = 0
    private(set) var metricTotalBytes = 0
    private(set) var latencySampleCount = 0
    private(set) var recentEvents: [SSHDiagnosticEvent] = []
    private(set) var isRefreshing = false

    @ObservationIgnored private let ringBuffer: DiagnosticsRingBuffer
    @ObservationIgnored private let metricStore: MetricKitPayloadStore
    @ObservationIgnored private let latencyStore: HostLatencySampleStore

    private static let previewLimit = 25

    init(
        ringBuffer: DiagnosticsRingBuffer = .shared,
        metricStore: MetricKitPayloadStore = .shared,
        latencyStore: HostLatencySampleStore = .shared
    ) {
        self.ringBuffer = ringBuffer
        self.metricStore = metricStore
        self.latencyStore = latencyStore
    }

    var hasData: Bool {
        sshEventCount > 0 || metricPayloadCount > 0 || latencySampleCount > 0
    }

    func makeExportItem() -> DiagnosticsExportTransferable {
        DiagnosticsExportTransferable(
            appMetadata: DiagnosticsExportBundle.AppMetadata.current(),
            ringBuffer: ringBuffer,
            metricStore: metricStore,
            latencyStore: latencyStore)
    }

    func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        let events = ringBuffer.snapshot()
        let dropped = ringBuffer.droppedCount
        let metricStore = self.metricStore
        let stats = await Task.detached(priority: .utility) {
            metricStore.stats()
        }.value
        sshEventCount = events.count
        sshDroppedCount = dropped
        metricPayloadCount = stats.count
        metricTotalBytes = stats.totalBytes
        latencySampleCount = latencyStore.snapshot().count
        recentEvents = Array(events.suffix(Self.previewLimit).reversed())
    }

    func clear() async {
        ringBuffer.clear()
        latencyStore.clear()
        let metricStore = self.metricStore
        await Task.detached(priority: .utility) {
            metricStore.clear()
        }.value
        await refresh()
    }
}

struct DiagnosticsSettingsView: View {
    @State private var model: DiagnosticsSettingsModel
    @State private var confirmsClear = false

    init(
        ringBuffer: DiagnosticsRingBuffer = .shared,
        metricStore: MetricKitPayloadStore = .shared,
        latencyStore: HostLatencySampleStore = .shared
    ) {
        _model = State(
            initialValue: DiagnosticsSettingsModel(
                ringBuffer: ringBuffer,
                metricStore: metricStore,
                latencyStore: latencyStore))
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("SSH Events") {
                    Text("\(model.sshEventCount)")
                        .monospacedDigit()
                }
                .accessibilityIdentifier("settings.diagnostics.sshCount")
                LabeledContent("MetricKit Reports") {
                    Text("\(model.metricPayloadCount)")
                        .monospacedDigit()
                }
                .accessibilityIdentifier("settings.diagnostics.metricCount")
                LabeledContent("Latency Samples") {
                    Text("\(model.latencySampleCount)")
                        .monospacedDigit()
                }
                .accessibilityIdentifier("settings.diagnostics.latencyCount")
                LabeledContent("Local Storage") {
                    Text(Int64(model.metricTotalBytes).formatted(.byteCount(style: .file)))
                        .monospacedDigit()
                }
                .accessibilityIdentifier("settings.diagnostics.storageSize")
            } header: {
                Text("Captured Data")
            } footer: {
                Text(
                    "Diagnostics stay on this device and are never uploaded automatically. SSH events redact hostnames, IP addresses, usernames, paths, commands, and credentials before they are stored.")
            }

            Section {
                ShareLink(
                    item: model.makeExportItem(),
                    preview: SharePreview(
                        String(localized: "Heeler Diagnostics"),
                        icon: Image(systemName: "doc.text"))
                ) {
                    Label("Export Diagnostics", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("settings.diagnostics.export")

                Button("Clear Diagnostics", role: .destructive) {
                    confirmsClear = true
                }
                .disabled(!model.hasData)
                .accessibilityIdentifier("settings.diagnostics.clear")
                .confirmationDialog(
                    "Clear diagnostics?", isPresented: $confirmsClear, titleVisibility: .visible
                ) {
                    Button("Clear Diagnostics", role: .destructive) {
                        Task { await model.clear() }
                    }
                } message: {
                    Text("Removes captured SSH events, latency samples, and local MetricKit reports from this device.")
                }
            } footer: {
                Text("Exports a single redacted JSON report containing app version details, recent SSH failure diagnostics, Host latency samples, and saved MetricKit reports.")
            }

            Section {
                if model.recentEvents.isEmpty {
                    Text("No SSH events recorded in this session.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.recentEvents) { event in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(event.timestamp.formatted(date: .omitted, time: .standard))
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(event.message)
                                .font(.footnote.monospaced())
                                .textSelection(.enabled)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } header: {
                Text("Recent SSH Events")
            } footer: {
                if model.sshDroppedCount > 0 {
                    Text("Newest first. Showing up to 25 of the last 500 events (\(model.sshDroppedCount) earlier evicted).")
                } else {
                    Text("Newest first. Keeps up to the last 500 events in memory for this session.")
                }
            }
        }
        .readableColumnPage()
        .navigationTitle("Diagnostics")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await model.refresh() }
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(model.isRefreshing)
                .accessibilityIdentifier("settings.diagnostics.refresh")
            }
        }
        .task { await model.refresh() }
        .refreshable { await model.refresh() }
    }
}
