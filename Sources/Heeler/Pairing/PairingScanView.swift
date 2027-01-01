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
    let onAddManually: @MainActor (AddHostMethod) -> Void
    private let catalog: HostStore
    private let discoveries: HostServerDiscoveryStore
    private let dependencies: HostOnboardingDependencies
    @State private var store: PairingScanStore
    /// Add Host for the machine just paired, once its look has ended.
    @State private var wizard: NewHostWizard?
    @State private var cameraAccess: PairingCameraAccess = .undetermined
    @State private var scannerBackend: PairingScannerBackend = .unavailable
    @State private var emptyPasteFeedback: String?
    @State private var emptyPasteDismissTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    @Environment(OverlayNetworkStore.self) private var overlayNetworks: OverlayNetworkStore?

    init(
        catalog: HostStore,
        discoveries: HostServerDiscoveryStore = .shared,
        dependencies: HostOnboardingDependencies = HostOnboardingDependencies(),
        onPaired: @escaping (Host) -> Void = { _ in },
        onAdded: @escaping @MainActor (Host.ID) -> Void = { _ in },
        onAddManually: @escaping @MainActor (AddHostMethod) -> Void = { _ in }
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
                } else if let endpoint = store.rexEndpoint {
                    RexCodeView(
                        endpoint: endpoint, catalog: catalog, dependencies: dependencies,
                        onAdded: { added in
                            dismiss()
                            onAdded(added)
                        }, onScanAgain: store.rescan)
                } else {
                    scannerWithPasteShortcut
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

    private var scannerWithPasteShortcut: some View {
        scanner
            .background {
                Button("Paste Pairing Code") { pasteFromPasteboard() }
                    .keyboardShortcut("v", modifiers: .command)
                    .frame(width: 0, height: 0)
                    .clipped()
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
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
                        ?? String(localized: "Allow camera access to scan a code from Heeler or Rex, paste one from your clipboard, or add the Host manually."))
            } actions: {
                Button("Enable Camera to Scan", systemImage: "camera") {
                    Task { await requestCameraAccess() }
                }
                .buttonStyle(.borderedProminent)
                pastePairingCodeButton(style: .secondary)
                addManuallyMenu
            }
        case .denied:
            ContentUnavailableView {
                Label("Camera Access Needed", systemImage: "camera")
            } description: {
                Text(emptyPasteFeedback ?? store.scanFailureMessage ?? deniedCameraCopy)
            } actions: {
                pastePairingCodeButton(style: .prominent)
                Button("Open Settings") { openSettings() }
                addManuallyMenu
            }
        case .unavailable:
            unavailableView
        case .authorized:
            switch scannerBackend {
            case .visionKit:
                scannerViewport { PairingCodeScanner(onScan: submitScannedCode) }
            case .avCapture:
                scannerViewport {
                    AVCaptureQRCodeScanner(
                        onScan: submitScannedCode,
                        onUnavailable: handleScannerUnavailable)
                }
            case .unavailable:
                unavailableView
            }
        }
    }

    private var unavailableView: some View {
        ContentUnavailableView {
            Label("Scanning Unavailable", systemImage: "camera")
        } description: {
            Text(
                emptyPasteFeedback
                    ?? store.scanFailureMessage
                    ?? String(localized: "This device cannot scan QR codes. Paste the code, or add the Host manually instead."))
        } actions: {
            pastePairingCodeButton(style: .prominent)
            addManuallyMenu
        }
    }

    private var addManuallyMenu: some View {
        Menu("Add Manually") {
            AddHostMenuItems { method in
                onAddManually(method)
                dismiss()
            }
        }
        .accessibilityIdentifier("hosts.scan.addManually")
    }

    private func scannerViewport<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .ignoresSafeArea(edges: .bottom)
            .overlay(alignment: .bottom) {
                VStack(spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            pastePairingCodeButton(style: .overlay)
                            addManuallyOverlayButton
                        }
                        VStack(spacing: 10) {
                            pastePairingCodeButton(style: .overlay)
                            addManuallyOverlayButton
                        }
                    }
                    Text(
                        emptyPasteFeedback
                            ?? store.scanFailureMessage
                            ?? String(localized: "Point the camera at the code from Heeler or Rex on the computer."))
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .padding(12)
                        .background(.regularMaterial, in: .rect(cornerRadius: 12))
                }
                .padding()
            }
    }

    private enum PasteControlStyle {
        case prominent
        case secondary
        case overlay
    }

    @ViewBuilder
    private func pastePairingCodeButton(style: PasteControlStyle) -> some View {
        if PairingScannerPolicy.currentPasteControlMode == .standardButton {
            switch style {
            case .prominent:
                Button("Paste Pairing Code", systemImage: "doc.on.clipboard") {
                    pasteFromPasteboard()
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
            case .secondary:
                Button("Paste Pairing Code", systemImage: "doc.on.clipboard") {
                    pasteFromPasteboard()
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
            case .overlay:
                Button("Paste Pairing Code", systemImage: "doc.on.clipboard") {
                    pasteFromPasteboard()
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .background(.regularMaterial, in: Capsule())
            }
        } else {
            PasteButton(payloadType: String.self) { strings in
                handlePastedStrings(strings)
            }
            .labelStyle(.titleAndIcon)
            .buttonBorderShape(.capsule)
            .fixedSize(horizontal: false, vertical: true)
            .frame(
                minWidth: InputChromeLayout.pasteControlSide,
                minHeight: InputChromeLayout.pasteControlSide)
        }
    }

    private var addManuallyOverlayButton: some View {
        addManuallyMenu
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .background(.regularMaterial, in: Capsule())
    }

    private var deniedCameraCopy: String {
        String(localized: "Scanning a code uses the camera. Allow camera access in Settings, paste the code, or add the Host manually instead.")
    }

    private func submitScannedCode(_ code: String) {
        emptyPasteDismissTask?.cancel()
        emptyPasteFeedback = nil
        submit(code)
    }

    private func submit(_ code: String) {
        store.submit(
            scannedCode: code,
            tailnetDomains: overlayNetworks.map { networks in
                networks.tailnets.compactMap { networks.tailnetDomain(of: $0.id) }
            } ?? [])
    }

    private func pasteFromPasteboard() {
        let strings = UIPasteboard.general.string.map { [$0] } ?? []
        handlePastedStrings(strings)
    }

    private func handleScannerUnavailable() {
        cameraAccess = .unavailable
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
        submit(pasted)
    }

    private func resolveCameraAccess() async {
        let backend = PairingScannerPolicy.backend(
            isDataScannerSupported: DataScannerViewController.isSupported,
            hasVideoCamera: AVCaptureDevice.default(for: .video) != nil)
        scannerBackend = backend
        cameraAccess = PairingScannerPolicy.resolveCameraAccess(
            backend: backend,
            authorization: Self.cameraAuthorization(from: AVCaptureDevice.authorizationStatus(for: .video)))
    }

    private func requestCameraAccess() async {
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        cameraAccess = PairingScannerPolicy.resolveCameraAccess(
            backend: scannerBackend,
            authorization: granted ? .authorized : .denied)
    }

    private static func cameraAuthorization(
        from status: AVAuthorizationStatus
    ) -> PairingCameraAuthorization {
        switch status {
        case .notDetermined: .notDetermined
        case .authorized: .authorized
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .denied
        }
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
    @State private var tailscale = InAppTailscale()
    @Environment(OverlayNetworkStore.self) private var overlayNetworks: OverlayNetworkStore?

    init(code: PairingCode, store: PairingScanStore) {
        self.code = code
        self.store = store
        _confirmed = State(initialValue: !code.needsConfirmation)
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
                    PairingProgressRow(
                        title: String(localized: "Find servers"),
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
                    Text(message(for: failure))
                    if offersTailscale(for: failure) {
                        Button("Sign In to Tailscale and Try Again", systemImage: "person.badge.key") {
                            signIn()
                        }
                        .disabled(tailscale.isStarting)
                        .accessibilityIdentifier("hosts.pairing.signInToTailscale")
                        if let note = overlayNetworks.flatMap({ tailscale.note(in: $0) }) { note }
                    }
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
        .task(id: tailscale.networkID) { await retryOnceOnline() }
        .onDisappear {
            if let overlayNetworks { tailscale.leave(overlayNetworks) }
        }
    }

    private func offersTailscale(for failure: PairingFailure) -> Bool {
        guard failure.step == .reach, failure.canRetry, code.tailnetAddress != nil, let overlayNetworks else {
            return false
        }
        return overlayNetworks.tailnets.allSatisfy(overlayNetworks.needsSignIn)
    }

    private func message(for failure: PairingFailure) -> String {
        if offersTailscale(for: failure), let address = code.tailnetAddress {
            return String(localized: "The Host did not answer at any of its addresses. \(address) is a Tailscale address: sign in, and this device can reach it from anywhere.")
        }
        if failure.step == .parse, let overlayNetworks, let id = tailscale.networkID, overlayNetworks.isOnline(id) {
            return String(localized: "Tailscale is signed in, but this Pairing Code has expired. Generate a new one on the computer and scan it.")
        }
        return failure.message
    }

    private func signIn() {
        guard let overlayNetworks else { return }
        tailscale.signIn(
            to: overlayNetworks.tailnets.first(where: overlayNetworks.needsSignIn)?.id, in: overlayNetworks)
    }

    private func retryOnceOnline() async {
        guard let overlayNetworks, let id = tailscale.networkID else { return }
        while !Task.isCancelled {
            if overlayNetworks.isOnline(id) {
                attempt += 1
                return
            }
            try? await Task.sleep(for: .seconds(1))
            await overlayNetworks.refreshStatus(id)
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
        PairingProgressRow(title: title(for: step), status: status(for: step))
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

    private func status(for step: PairingStep) -> PairingProgressRow.Status {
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

private struct AVCaptureQRCodeScanner: UIViewControllerRepresentable {
    let onScan: (String) -> Void
    let onUnavailable: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan, onUnavailable: onUnavailable)
    }

    func makeUIViewController(context: Context) -> PreviewViewController {
        let controller = PreviewViewController()
        controller.onScan = context.coordinator.handleScanned
        controller.onUnavailable = context.coordinator.handleUnavailable
        controller.start()
        return controller
    }

    func updateUIViewController(_ controller: PreviewViewController, context: Context) {
        controller.onScan = context.coordinator.handleScanned
        controller.onUnavailable = context.coordinator.handleUnavailable
    }

    static func dismantleUIViewController(_ controller: PreviewViewController, coordinator: Coordinator) {
        controller.stop()
        coordinator.invalidate()
    }

    @MainActor
    final class Coordinator {
        private let onScan: (String) -> Void
        private let onUnavailable: () -> Void
        private var deduplicator = PairingScanDeduplicator()
        private var isActive = true

        init(onScan: @escaping (String) -> Void, onUnavailable: @escaping () -> Void) {
            self.onScan = onScan
            self.onUnavailable = onUnavailable
        }

        func handleScanned(_ payloads: [String]) {
            guard isActive else { return }
            let now = ProcessInfo.processInfo.systemUptime
            for payload in payloads where deduplicator.shouldAccept(payload, at: now) {
                onScan(payload)
            }
        }

        func handleUnavailable() {
            guard isActive else { return }
            onUnavailable()
        }

        func invalidate() {
            isActive = false
        }
    }

    @MainActor
    final class PreviewViewController: UIViewController {
        var onScan: (([String]) -> Void)?
        var onUnavailable: (() -> Void)?

        private let capture = PairingCaptureSession()
        private var rotation: AVCaptureDevice.RotationCoordinator?
        private var rotationObservation: NSKeyValueObservation?
        private var runtimeErrorObserver: (any NSObjectProtocol)?
        private var isStopped = false

        override func loadView() {
            let preview = PreviewView()
            preview.backgroundColor = .black
            preview.previewLayer?.session = capture.session
            preview.previewLayer?.videoGravity = .resizeAspectFill
            view = preview
        }

        func start() {
            guard !isStopped else { return }
            if runtimeErrorObserver == nil {
                runtimeErrorObserver = NotificationCenter.default.addObserver(
                    forName: AVCaptureSession.runtimeErrorNotification,
                    object: capture.session,
                    queue: .main
                ) { [weak self] notification in
                    let code = (notification.userInfo?[AVCaptureSessionErrorKey] as? AVError)?.code
                    MainActor.assumeIsolated {
                        self?.handleRuntimeError(code)
                    }
                }
            }
            capture.start(
                onMetadata: { [weak self] payloads in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isStopped else { return }
                        self.onScan?(payloads)
                    }
                },
                onConfigured: { [weak self] deviceBox in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isStopped else { return }
                        self.attachRotation(to: deviceBox.device)
                    }
                },
                onFailure: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, !self.isStopped else { return }
                        self.onUnavailable?()
                    }
                })
        }

        func stop() {
            guard !isStopped else { return }
            isStopped = true
            if let runtimeErrorObserver {
                NotificationCenter.default.removeObserver(runtimeErrorObserver)
                self.runtimeErrorObserver = nil
            }
            rotationObservation?.invalidate()
            rotationObservation = nil
            rotation = nil
            onScan = nil
            onUnavailable = nil
            capture.stop()
        }

        private func handleRuntimeError(_ code: AVError.Code?) {
            guard !isStopped else { return }
            if code == .mediaServicesWereReset {
                capture.restartRunning()
            } else {
                onUnavailable?()
            }
        }

        private func attachRotation(to device: AVCaptureDevice) {
            rotationObservation?.invalidate()
            rotationObservation = nil
            rotation = nil
            guard let previewLayer = (view as? PreviewView)?.previewLayer else { return }
            let coordinator = AVCaptureDevice.RotationCoordinator(
                device: device, previewLayer: previewLayer)
            rotation = coordinator
            Self.rotate(previewLayer, to: coordinator.videoRotationAngleForHorizonLevelPreview)
            rotationObservation = coordinator.observe(
                \.videoRotationAngleForHorizonLevelPreview, options: .new
            ) { [weak self] coordinator, _ in
                let angle = coordinator.videoRotationAngleForHorizonLevelPreview
                Task { @MainActor [weak self] in
                    guard let self, !self.isStopped,
                        let layer = (self.view as? PreviewView)?.previewLayer
                    else { return }
                    Self.rotate(layer, to: angle)
                }
            }
        }

        private static func rotate(_ layer: AVCaptureVideoPreviewLayer, to angle: CGFloat) {
            guard let connection = layer.connection,
                connection.isVideoRotationAngleSupported(angle)
            else { return }
            connection.videoRotationAngle = angle
        }
    }

    private final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

        var previewLayer: AVCaptureVideoPreviewLayer? {
            layer as? AVCaptureVideoPreviewLayer
        }
    }
}

private struct CaptureDeviceBox: @unchecked Sendable {
    let device: AVCaptureDevice
}

private final class PairingCaptureSession: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "dev.bybee.heeler.pairing-qr-scanner")
    private let metadataOutput = AVCaptureMetadataOutput()
    private var metadataDelegate: MetadataDelegate?
    private var onFailure: (@Sendable () -> Void)?
    private var isStopped = false
    private var isConfigured = false

    func start(
        onMetadata: @escaping @Sendable ([String]) -> Void,
        onConfigured: @escaping @Sendable (CaptureDeviceBox) -> Void,
        onFailure: @escaping @Sendable () -> Void
    ) {
        queue.async {
            guard !self.isStopped else { return }
            self.onFailure = onFailure
            if !self.isConfigured {
                guard let device = self.configureOnQueue(onMetadata: onMetadata) else {
                    guard !self.isStopped else { return }
                    self.onFailure?()
                    return
                }
                self.isConfigured = true
                guard !self.isStopped else { return }
                onConfigured(CaptureDeviceBox(device: device))
            }
            guard !self.isStopped, !self.session.isRunning else { return }
            self.session.startRunning()
            if !self.isStopped, !self.session.isRunning {
                self.onFailure?()
            }
        }
    }

    func restartRunning() {
        queue.async {
            guard self.isConfigured, !self.isStopped, !self.session.isRunning else { return }
            self.session.startRunning()
            if !self.isStopped, !self.session.isRunning {
                self.onFailure?()
            }
        }
    }

    func stop() {
        queue.async {
            self.isStopped = true
            self.onFailure = nil
            self.metadataOutput.setMetadataObjectsDelegate(nil, queue: nil)
            self.metadataDelegate = nil
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    private func configureOnQueue(
        onMetadata: @escaping @Sendable ([String]) -> Void
    ) -> AVCaptureDevice? {
        guard !isStopped,
            let device = AVCaptureDevice.default(for: .video),
            let input = try? AVCaptureDeviceInput(device: device)
        else { return nil }

        session.beginConfiguration()
        if session.isMultitaskingCameraAccessSupported,
            !session.isMultitaskingCameraAccessEnabled
        {
            session.isMultitaskingCameraAccessEnabled = true
        }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return nil
        }
        session.addInput(input)
        guard session.canAddOutput(metadataOutput) else {
            session.removeInput(input)
            session.commitConfiguration()
            return nil
        }
        session.addOutput(metadataOutput)
        guard metadataOutput.availableMetadataObjectTypes.contains(.qr) else {
            session.removeOutput(metadataOutput)
            session.removeInput(input)
            session.commitConfiguration()
            return nil
        }
        let delegate = MetadataDelegate(onStrings: onMetadata)
        metadataDelegate = delegate
        metadataOutput.setMetadataObjectsDelegate(delegate, queue: queue)
        metadataOutput.metadataObjectTypes = [.qr]
        session.commitConfiguration()
        return device
    }

    private final class MetadataDelegate: NSObject, AVCaptureMetadataOutputObjectsDelegate, Sendable {
        private let onStrings: @Sendable ([String]) -> Void

        init(onStrings: @escaping @Sendable ([String]) -> Void) {
            self.onStrings = onStrings
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            let payloads = metadataObjects.compactMap {
                ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue
            }
            guard !payloads.isEmpty else { return }
            onStrings(payloads)
        }
    }
}
