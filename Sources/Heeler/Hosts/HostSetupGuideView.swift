import SwiftUI
import HeelerCore

enum HostSetupGuideAction: Equatable {
    case scanToPair
    case addManually
}

enum HostSetupBackend: String, CaseIterable, Identifiable {
    case herdrTUI
    case herdrCore
    case tmux
    case rex

    var id: Self { self }

    init?(serverKind: ServerKind) {
        switch serverKind {
        case .herdrTUI: self = .herdrTUI
        case .herdrCore: self = .herdrCore
        case .tmux: self = .tmux
        case .rex: self = .rex
        case .unconfirmed: return nil
        }
    }

    var title: String {
        switch self {
        case .herdrTUI: String(localized: "Herdr TUI")
        case .herdrCore: "Herdr Core"
        case .tmux: "Tmux"
        case .rex: "Rex"
        }
    }
}

enum HostSetupPlatform: String, CaseIterable, Identifiable {
    case macOS
    case linux
    case windows

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .macOS: "macOS"
        case .linux: "Linux"
        case .windows: "Windows"
        }
    }
}

struct HostSetupGuideView: View {
    var onAction: (@MainActor (HostSetupGuideAction) -> Void)? = nil
    var onClose: (@MainActor () -> Void)? = nil
    let alreadyConnected: Bool
    @State private var backend: HostSetupBackend
    @State private var platform: HostSetupPlatform

    private static let herdrTUIURL = URL(string: "https://herdr.dev/tui/")
    private static let herdrDownloadURL = URL(string: "https://herdr.dev/download/")
    private static let rexURL = URL(string: "https://superlogical.com/rex")
    private static let herdrCoreInstallCommand = "curl -fsSL https://releases.herdr.dev/core/install.sh | sh"
    private static let herdrCoreStartCommand = "herdr-core server start"
    private static let tmuxBrewCommand = "brew install tmux"
    private static let tmuxStartCommand = "tmux new -s main"
    private static let rexInstallCommand = "rex server install"
    private static let rexStartCommand = "rex server start"
    private static let linuxSSHCommand = "sudo systemctl enable --now ssh"

    init(
        initialBackend: HostSetupBackend = .herdrTUI,
        initialPlatform: HostSetupPlatform = .macOS,
        alreadyConnected: Bool = false,
        onAction: (@MainActor (HostSetupGuideAction) -> Void)? = nil,
        onClose: (@MainActor () -> Void)? = nil
    ) {
        self.alreadyConnected = alreadyConnected
        self.onAction = onAction
        self.onClose = onClose
        _backend = State(initialValue: initialBackend)
        _platform = State(initialValue: initialPlatform)
    }

    private var isUnsupportedCombo: Bool {
        backend == .tmux && platform == .windows
    }

    var body: some View {
        Form {
            pickerSection

            if isUnsupportedCombo {
                unsupportedComboSection
            } else if alreadyConnected {
                connectedInstallSection
            } else {
                fullStepsSection
            }

            if let url = HostSetupGuide.url {
                Section {
                    ExternalLinkRow("Full Guide on GitHub", systemImage: "book", destination: url)
                }
            }
        }
        .contentMargins(.top, 12, for: .scrollContent)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !alreadyConnected, !isUnsupportedCombo, let onAction {
                actionFooter(onAction)
            }
        }
        .readableColumnPage()
        .navigationTitle(alreadyConnected ? String(localized: "Set Up \(backend.title)") : String(localized: "Setup Guide"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let onClose {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done", action: onClose)
                }
            }
        }
    }

    private var pickerSection: some View {
        Section {
            VStack(spacing: 10) {
                Picker("Backend", selection: $backend) {
                    ForEach(HostSetupBackend.allCases) { @Sendable kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("setupGuide.backendPicker")

                Picker("Platform", selection: $platform) {
                    ForEach(HostSetupPlatform.allCases) { @Sendable item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("setupGuide.platformPicker")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        } footer: {
            Text("Heeler connects over SSH to a machine running Herdr TUI, Herdr Core, Tmux, or Rex.")
        }
    }

    private var unsupportedComboSection: some View {
        Section {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tmux is not supported on native Windows")
                        .font(.headline)
                    Text("Use Tmux on macOS, Linux, or inside WSL over SSH. On native Windows, pick Herdr TUI, Herdr Core, or Rex instead.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: "info.circle")
                    .foregroundStyle(.tint)
            }
            .padding(.vertical, 4)
        }
    }

    private var connectedInstallSection: some View {
        Section {
            Label {
                Text("SSH is already connected.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } icon: {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
            installBackendStep(number: 1)
            SetupStep(
                number: 2,
                title: "Scan Again",
                detail: "Return to Heeler and tap Scan Again to detect this server."
            )
        }
    }

    private var fullStepsSection: some View {
        Section {
            installBackendStep(number: 1)
            sshStep(number: 2)
            connectStep(number: 3)
        }
    }

    @ViewBuilder
    private func installBackendStep(number: Int) -> some View {
        switch (backend, platform) {
        case (.herdrTUI, .macOS), (.herdrTUI, .linux):
            SetupStep(
                number: number,
                title: "Install and Start Herdr TUI",
                detail: "Needs Herdr 0.7.5 or newer with Node 20 or newer. Open Herdr on the machine before pairing."
            ) {
                if let url = Self.herdrTUIURL {
                    Link("Herdr TUI Install Guide", destination: url)
                        .font(.subheadline)
                }
                CommandBlock(command: "herdr")
            }
        case (.herdrTUI, .windows):
            SetupStep(
                number: number,
                title: "Set Up Herdr on Windows",
                detail: "Native Windows needs Herdr 0.9.3 or newer and OpenSSH Server."
            ) {
                if let url = HostSetupGuide.windowsGuideURL {
                    Link("Windows Setup Guide", destination: url)
                        .font(.subheadline)
                }
            }
        case (.herdrCore, .macOS), (.herdrCore, .linux):
            SetupStep(
                number: number,
                title: "Install and Start Herdr Core",
                detail: "Install Herdr Desktop, or install headless Herdr Core with curl and start the server."
            ) {
                if let url = Self.herdrDownloadURL {
                    Link("Download Herdr Desktop", destination: url)
                        .font(.subheadline)
                }
                CommandBlock(command: Self.herdrCoreInstallCommand)
                CommandBlock(command: Self.herdrCoreStartCommand)
            }
        case (.herdrCore, .windows):
            SetupStep(
                number: number,
                title: "Install and Start Herdr Desktop",
                detail: "Download Herdr Desktop and open it in your Windows desktop session."
            ) {
                if let url = Self.herdrDownloadURL {
                    Link("Download Herdr Desktop", destination: url)
                        .font(.subheadline)
                }
                if let url = HostSetupGuide.windowsGuideURL {
                    Link("Windows Setup Guide", destination: url)
                        .font(.subheadline)
                }
            }
        case (.tmux, .macOS):
            SetupStep(
                number: number,
                title: "Install and Start Tmux",
                detail: "Heeler needs Tmux 3.3 or newer. Start a Tmux session in a terminal on your Mac."
            ) {
                CommandBlock(command: Self.tmuxBrewCommand)
                CommandBlock(command: Self.tmuxStartCommand)
            }
        case (.tmux, .linux):
            SetupStep(
                number: number,
                title: "Install and Start Tmux",
                detail: "Heeler needs Tmux 3.3 or newer on your login shell PATH. Start a session or let Heeler start one on Linux."
            ) {
                CommandBlock(command: Self.tmuxStartCommand)
            }
        case (.tmux, .windows):
            EmptyView()
        case (.rex, .macOS), (.rex, .linux):
            SetupStep(
                number: number,
                title: "Install and Start Rex",
                detail: "Install Rex on the machine and start its server so Heeler can detect it."
            ) {
                if let url = Self.rexURL {
                    Link("Get Rex", destination: url)
                        .font(.subheadline)
                }
                CommandBlock(command: Self.rexInstallCommand)
                CommandBlock(command: Self.rexStartCommand)
            }
        case (.rex, .windows):
            SetupStep(
                number: number,
                title: "Install and Start Rex",
                detail: "Install Rex on Windows and start its server in your desktop session."
            ) {
                if let url = Self.rexURL {
                    Link("Get Rex", destination: url)
                        .font(.subheadline)
                }
                CommandBlock(command: Self.rexStartCommand)
            }
        }
    }

    @ViewBuilder
    private func sshStep(number: Int) -> some View {
        switch platform {
        case .macOS:
            SetupStep(
                number: number,
                title: "Turn on SSH",
                detail: "Turn on Remote Login in System Settings › General › Sharing."
            )
        case .linux:
            SetupStep(
                number: number,
                title: "Turn on SSH",
                detail: "Make sure OpenSSH Server is installed and running."
            ) {
                CommandBlock(command: Self.linuxSSHCommand)
            }
        case .windows:
            SetupStep(
                number: number,
                title: "Turn on OpenSSH Server",
                detail: "Enable OpenSSH Server on Windows. For an Administrator account, put your Device Key in C:\\ProgramData\\ssh\\administrators_authorized_keys instead of ~/.ssh/authorized_keys."
            ) {
                if let url = HostSetupGuide.windowsGuideURL {
                    Link("Windows Setup Guide", destination: url)
                        .font(.subheadline)
                }
            }
        }
    }

    @ViewBuilder
    private func connectStep(number: Int) -> some View {
        if platform == .windows {
            SetupStep(
                number: number,
                title: "Add the Host",
                detail: onAction == nil
                    ? "Windows Hosts are added manually: in Hosts, tap Add Host and enter the address and login."
                    : "Windows Hosts are added manually with their address and login."
            )
        } else {
            SetupStep(
                number: number,
                title: "Pair or Add Manually",
                detail: backend == .herdrTUI
                    ? "Install the Heeler plugin and show a QR code while Herdr is open, or add the Host manually over SSH."
                    : "Show a QR code with Node 20 or newer, or add the Host manually with its SSH address and login."
            ) {
                if backend == .herdrTUI {
                    CommandBlock(command: HostSetupGuide.pluginInstallCommand)
                    CommandBlock(command: HostSetupGuide.pairCommand)
                } else {
                    CommandBlock(command: HostSetupGuide.machinePairCommand)
                }
            }
        }
    }

    private func actionFooter(_ onAction: @escaping @MainActor (HostSetupGuideAction) -> Void) -> some View {
        VStack(spacing: 0) {
            Divider()
            Group {
                if platform == .windows {
                    Button {
                        onAction(.addManually)
                    } label: {
                        Label("Add Manually", systemImage: "plus")
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                    }
                    .modifier(GlassButtonStyleModifier(prominence: .primary))
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) {
                            addManuallyButton(onAction)
                            scanToPairButton(onAction)
                        }
                        VStack(spacing: 8) {
                            scanToPairButton(onAction, fullWidth: true)
                            addManuallyButton(onAction, fullWidth: true)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(.regularMaterial)
    }

    private func scanToPairButton(
        _ onAction: @escaping @MainActor (HostSetupGuideAction) -> Void,
        fullWidth: Bool = false
    ) -> some View {
        Button {
            onAction(.scanToPair)
        } label: {
            Label("Scan to Pair", systemImage: "qrcode.viewfinder")
                .lineLimit(1)
                .fixedSize(horizontal: !fullWidth, vertical: false)
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .modifier(GlassButtonStyleModifier(prominence: .primary))
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }

    private func addManuallyButton(
        _ onAction: @escaping @MainActor (HostSetupGuideAction) -> Void,
        fullWidth: Bool = false
    ) -> some View {
        Button {
            onAction(.addManually)
        } label: {
            Label("Add Manually", systemImage: "plus")
                .lineLimit(1)
                .fixedSize(horizontal: !fullWidth, vertical: false)
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        .modifier(GlassButtonStyleModifier(prominence: .secondary))
        .buttonBorderShape(.capsule)
        .controlSize(.large)
    }
}

private struct SetupStep<Content: View>: View {
    let number: Int
    let title: LocalizedStringKey
    let detail: LocalizedStringKey
    @ViewBuilder var content: Content
    @ScaledMetric(relativeTo: .subheadline) private var badgeSize: CGFloat = 26

    init(
        number: Int, title: LocalizedStringKey, detail: LocalizedStringKey,
        @ViewBuilder content: () -> Content = { EmptyView() }
    ) {
        self.number = number
        self.title = title
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(number, format: .number)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.tint)
                .frame(width: badgeSize, height: badgeSize)
                .background(.tint.opacity(0.15), in: .circle)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                content
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }
}

#Preview("Actions") {
    NavigationStack {
        HostSetupGuideView(onAction: { _ in }, onClose: {})
    }
}

#Preview("Reference") {
    NavigationStack {
        HostSetupGuideView()
    }
}
