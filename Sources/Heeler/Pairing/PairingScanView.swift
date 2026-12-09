import AVFoundation
import SwiftUI
import UIKit
import VisionKit
import HeelerCore
import HeelerDomain

/// Scan to Pair (#62, #66, #204): the camera entry for Pairing Codes, with
/// a paste path for the same string, the permission prompt, and a usable
/// denied path. Once a code parses, the pairing ceremony runs immediately —
/// one scan or paste, no confirmation step, except for a code that names a
/// launcher without a Bootstrap Key (ADR 0023). On success the sheet looks
/// for the machine's Servers and becomes Add Host's last step, which saves
/// the Host with the ones the user checks (ADR 0057). A code with a Herdr
/// Endpoint names its one Server instead: its persisted Host is handed to
/// `onPaired`, entering the same preflight a manually added Host does.
struct PairingScanView: View {
    let onPaired: (Host) -> Void
    /// Called with a record of the Host that Add Host's last step saved.
    let onAdded: @MainActor (Host.ID) -> Void
    let onAddManually: () -> Void
    private let catalog: HostStore
    private let discoveries: HostServerDiscoveryStore
    private let dependencies: HostOnboardingDependencies
    @State private var store: PairingScanStore
    /// Add Host for the machine just paired, once its look has ended.
    @State private var wizard: NewHostWizard?
    @State private var cameraAccess: CameraAccess = .undetermined
    @State private var emptyPasteFeedback: String?
    @State private var emptyPasteDismissTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    init(
        catalog: HostStore,
        discoveries: HostServerDiscoveryStore = .shared,
        dependencies: HostOnboardingDependencies = HostOnboardingDependencies(),
        onPaired: @escaping (Host) -> Void = { _ in },
        onAdded: @escaping @MainActor (Host.ID) -> Void = { _ in },
        onAddManually: @escaping () -> Void = {}
    ) {
        self.catalog = catalog
        self.discoveries = discoveries
        self.dependencies = dependencies
        self.onPaired = onPaired
        self.onAdded = onAdded
        self.onAddManually = onAddManually
        _store = State(
            initialValue: PairingScanStore(
                catalog: catalog, knownHosts: dependencies.knownHosts, credentials: dependencies.credentials))
    }

    private enum CameraAccess {
        case undetermined
        case needsPermission
        case authorized
        case denied
        case unavailable
    }

    var body: some View {
        Group {
            if let wizard {
                NewHostWizardView(
                    wizard: wizard, catalog: catalog, discoveries: discoveries, dependencies: dependencies,
                    onAdded: onAdded)
            } else {
                scanAndPair
            }
        }
        .task(id: store.pairedMachine) { await findServers() }
    }

    private var scanAndPair: some View {
        NavigationStack {
            Group {
                if let code = store.pairingCode {
                    PairingCeremonyView(code: code, store: store)
                } else {
                    scanner
                }
            }
            .navigationTitle("Scan to Pair")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { await resolveCameraAccess() }
            .onDisappear { emptyPasteDismissTask?.cancel() }
            .onChange(of: store.pairedHost) { _, paired in
                guard let paired else { return }
                dismiss()
                onPaired(paired)
            }
        }
    }

    /// Looks for the paired machine's Servers, then shows Add Host where the
    /// look left it: on its last step, or on its first with why the Host did
    /// not answer.
    private func findServers() async {
        guard let machine = store.pairedMachine, wizard == nil else { return }
        let wizard = NewHostWizard(catalog: catalog, dependencies: dependencies, paired: machine)
        await wizard.connect()
        guard !Task.isCancelled else {
            // The sheet went away mid-look, and the pinned key with it.
            await wizard.close()
            return
        }
        self.wizard = wizard
    }

    @ViewBuilder
    private var scanner: some View {
        switch cameraAccess {
        case .undetermined:
            ProgressView()
        case .needsPermission:
            ContentUnavailableView {
                Label("Scan a Pairing Code", systemImage: "qrcode.viewfinder")
            } description: {
                Text(
                    emptyPasteFeedback
                        ?? store.scanFailureMessage
                        ?? String(localized: "Allow camera access to scan a QR code, paste a Pairing Code from your clipboard, or add the Host manually."))
            } actions: {
                Button("Enable Camera to Scan", systemImage: "camera") {
                    Task { await requestCameraAccess() }
                }
                .buttonStyle(.borderedProminent)
                pastePairingCodeButton
                Button("Add Manually") { addManually() }
            }
        case .denied:
            ContentUnavailableView {
                Label("Camera Access Needed", systemImage: "camera")
            } description: {
                Text(emptyPasteFeedback ?? store.scanFailureMessage ?? deniedCameraCopy)
            } actions: {
                pastePairingCodeButton
                Button("Open Settings") { openSettings() }
                Button("Add Manually") { addManually() }
            }
        case .unavailable:
            ContentUnavailableView {
                Label("Scanning Unavailable", systemImage: "camera")
            } description: {
                Text(
                    emptyPasteFeedback
                        ?? store.scanFailureMessage
                        ?? String(localized: "This device cannot scan QR codes. Paste a Pairing Code, or add the Host manually instead."))
            } actions: {
                pastePairingCodeButton
                Button("Add Manually") { addManually() }
            }
        case .authorized:
            if DataScannerViewController.isSupported {
                scannerViewport
            } else {
                ContentUnavailableView {
                    Label("Scanning Unavailable", systemImage: "camera")
                } description: {
                    Text(
                        emptyPasteFeedback
                            ?? store.scanFailureMessage
                            ?? String(localized: "This device cannot scan QR codes. Paste a Pairing Code, or add the Host manually instead."))
                } actions: {
                    pastePairingCodeButton
                    Button("Add Manually") { addManually() }
                }
            }
        }
    }

    private func addManually() {
        onAddManually()
        dismiss()
    }

    private var scannerViewport: some View {
        PairingCodeScanner {
            emptyPasteDismissTask?.cancel()
            emptyPasteFeedback = nil
            store.submit(scannedCode: $0)
        }
        .ignoresSafeArea(edges: .bottom)
        .overlay(alignment: .bottom) {
            VStack(spacing: 12) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        pastePairingCodeButton
                        addManuallyOverlayButton
                    }
                    VStack(spacing: 10) {
                        pastePairingCodeButton
                        addManuallyOverlayButton
                    }
                }
                Text(
                    emptyPasteFeedback
                        ?? store.scanFailureMessage
                        ?? String(localized: "Point the camera at the Pairing Code shown on the computer."))
                    .font(.callout)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .background(.regularMaterial, in: .rect(cornerRadius: 12))
            }
            .padding()
        }
    }

    private var pastePairingCodeButton: some View {
        PasteButton(payloadType: String.self) { strings in
            handlePastedStrings(strings)
        }
        .labelStyle(.titleAndIcon)
        .buttonBorderShape(.capsule)
    }

    private var addManuallyOverlayButton: some View {
        Button("Add Manually") { addManually() }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .background(.regularMaterial, in: Capsule())
    }

    private var deniedCameraCopy: String {
        String(localized: "Scanning a Pairing Code uses the camera. Allow camera access in Settings, paste a Pairing Code, or add the Host manually instead.")
    }

    private func handlePastedStrings(_ strings: [String]) {
        let pasted = strings.first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !pasted.isEmpty else {
            let message = String(localized: "No text on the clipboard to paste.")
            emptyPasteFeedback = message
            AccessibilityNotification.Announcement(message).post()
            emptyPasteDismissTask?.cancel()
            emptyPasteDismissTask = Task {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                emptyPasteFeedback = nil
            }
            return
        }
        emptyPasteDismissTask?.cancel()
        emptyPasteFeedback = nil
        store.submit(scannedCode: pasted)
    }

    private func resolveCameraAccess() async {
        guard DataScannerViewController.isSupported else {
            cameraAccess = .unavailable
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            cameraAccess = .authorized
        case .notDetermined:
            cameraAccess = .needsPermission
        default:
            cameraAccess = .denied
        }
    }

    private func requestCameraAccess() async {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        cameraAccess = granted ? .authorized : .denied
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

/// The ceremony in flight (#66): the scanned Host, per-step progress, and on
/// failure that step's copy with its recovery actions. The ceremony starts on
/// arrival, or on Pair for a code that needs confirmation; Try Again reruns it
/// with the same code while its TTL holds, so a network blip never forces a
/// rescan.
private struct PairingCeremonyView: View {
    let code: PairingCode
    let store: PairingScanStore
    @State private var attempt = 0
    @State private var confirmed: Bool

    init(code: PairingCode, store: PairingScanStore) {
        self.code = code
        self.store = store
        _confirmed = State(initialValue: !code.needsConfirmation)
    }

    private enum StepStatus {
        case pending
        case active
        case done
        case failed

        var accessibilityStatus: String {
            switch self {
            case .pending: String(localized: "Pending")
            case .active: String(localized: "In progress")
            case .done: String(localized: "Complete")
            case .failed: String(localized: "Failed")
            }
        }
    }

    var body: some View {
        List {
            Section("Host") {
                LabeledContent("User", value: code.username)
                LabeledContent(
                    "Address",
                    value: code.addresses.count == 1
                        ? code.addresses[0]
                        : String(localized: "\(code.addresses.count) candidates"))
                if code.port != 22 {
                    LabeledContent("Port", value: String(code.port))
                }
                // A version 2 code names a launcher the app will run on the
                // Host; show it, and the socket, while pairing.
                if let endpoint = code.endpoint {
                    LabeledContent("Herdr Socket", value: endpoint.socketPath)
                    LabeledContent("Herdr Launcher", value: endpoint.executablePath)
                }
            }

            if !confirmed {
                Section {
                    Button("Pair", systemImage: "link") {
                        confirmed = true
                        attempt += 1
                    }
                } footer: {
                    Text(
                        String(localized: "Pairing runs this launcher as \(code.username) on the Host. Pair only with a code your own Host showed you."))
                }
            }

            Section {
                ForEach(ceremonySteps, id: \.self) { @Sendable step in
                    MainActorContent { stepRow(step) }
                }
                // Add Host's last step follows a code that names no Server.
                if code.endpoint == nil {
                    progressRow(
                        String(localized: "Find servers"),
                        status: store.pairedMachine == nil ? .pending : .active)
                }
            } header: {
                Text("Pairing")
            } footer: {
                if store.failure == nil {
                    Text("Host key pinned from the Pairing Code — no fingerprint prompt.")
                }
            }

            if let failure = store.failure {
                Section {
                    Text(failure.message)
                    if failure.canRetry {
                        Button("Try Again", systemImage: "arrow.clockwise") {
                            attempt += 1
                        }
                    }
                    Button("Scan Again", systemImage: "qrcode.viewfinder") {
                        store.rescan()
                    }
                }
            }
        }
        .task(id: attempt) {
            guard confirmed else { return }
            await store.pair()
        }
    }

    /// The steps this code's ceremony performs. A config-only code carries no
    /// Bootstrap Key: the Device Key reconnect is the whole ceremony.
    private var ceremonySteps: [PairingStep] {
        code.bootstrap == nil
            ? [.reach, .verify]
            : [.reach, .authenticate, .enroll, .verify]
    }

    private func stepRow(_ step: PairingStep) -> some View {
        progressRow(title(for: step), status: status(for: step))
    }

    private func progressRow(_ title: String, status: StepStatus) -> some View {
        HStack {
            Text(title)
            Spacer()
            switch status {
            case .pending:
                Image(systemName: "circle")
                    .foregroundStyle(.tertiary)
            case .active:
                ProgressView()
            case .done:
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .failed:
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.red)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(status.accessibilityStatus)
    }

    private func title(for step: PairingStep) -> String {
        switch step {
        case .parse: String(localized: "Read the code")
        case .reach: String(localized: "Reach the Host")
        case .authenticate: String(localized: "Authenticate with the Pairing Code")
        case .enroll: String(localized: "Enroll this device")
        case .verify: String(localized: "Verify the new key")
        }
    }

    private func status(for step: PairingStep) -> StepStatus {
        if store.pairedHost != nil || store.pairedMachine != nil {
            return .done
        }
        if let failure = store.failure {
            // `.parse` failures precede the ceremony: every row stays pending.
            if step == failure.step { return .failed }
            return rank(step) < rank(failure.step) ? .done : .pending
        }
        guard let current = store.step else {
            return store.isPairing && step == ceremonySteps.first ? .active : .pending
        }
        // The connector reports a step as it begins; earlier ones finished.
        if step == current { return .active }
        return rank(step) < rank(current) ? .done : .pending
    }

    private func rank(_ step: PairingStep) -> Int {
        PairingStep.allCases.firstIndex(of: step) ?? 0
    }
}

/// The system scanner (VisionKit), narrowed to QR codes. Reports every newly
/// recognized payload string; filtering and parsing belong to the store.
private struct PairingCodeScanner: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .fast,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        guard !scanner.isScanning else { return }
        try? scanner.startScanning()
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        if scanner.isScanning {
            scanner.stopScanning()
        }
        scanner.delegate = nil
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onScan: (String) -> Void

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
        }

        func dataScanner(
            _ dataScanner: DataScannerViewController,
            didAdd addedItems: [RecognizedItem],
            allItems: [RecognizedItem]
        ) {
            for case .barcode(let barcode) in addedItems {
                if let payload = barcode.payloadStringValue {
                    onScan(payload)
                }
            }
        }
    }
}
