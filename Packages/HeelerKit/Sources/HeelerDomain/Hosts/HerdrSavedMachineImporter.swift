import Foundation
import HeelerCore
import HeelerTransport

package enum HerdrSavedMachineImportBlock: Error, Equatable, Sendable {
    case sourceUsesJumpHost
    case targetUsesProxyJump(String)
    case targetUsesProxyCommand(String)

    package func message(sourceHostName: String) -> String {
        switch self {
        case .sourceUsesJumpHost:
            String(
                localized:
                    "\(sourceHostName) already connects through a Jump Host, so Heeler cannot add machines through it."
            )
        case .targetUsesProxyJump(let proxyJump):
            String(
                localized:
                    "SSH on \(sourceHostName) reaches this machine through ProxyJump (\(proxyJump)). Heeler supports a single Jump Host."
            )
        case .targetUsesProxyCommand:
            String(
                localized:
                    "SSH on \(sourceHostName) uses a custom ProxyCommand for this machine, which Heeler cannot forward through a Jump Host."
            )
        }
    }
}

package enum HerdrSavedMachineImportError: Error, Equatable, Sendable {
    case blocked(HerdrSavedMachineImportBlock)
    case resolutionFailed(String)

    package func message(sourceHostName: String) -> String {
        switch self {
        case .blocked(let block):
            block.message(sourceHostName: sourceHostName)
        case .resolutionFailed(let detail):
            detail
        }
    }
}

package struct HerdrSavedMachineDraft: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let draft: HostDraft
    package let preferredServer: HostServerKey
    package let sourceHostName: String
    package let savedMachine: HerdrSavedMachine

    package init(
        id: UUID = UUID(),
        draft: HostDraft,
        preferredServer: HostServerKey,
        sourceHostName: String,
        savedMachine: HerdrSavedMachine
    ) {
        self.id = id
        self.draft = draft
        self.preferredServer = preferredServer
        self.sourceHostName = sourceHostName
        self.savedMachine = savedMachine
    }
}

package enum HerdrSavedMachineImporter {
    private struct JumpEndpoint: Hashable {
        let address: String
        let port: Int
    }

    package static func sourceBlock(for source: HostMachine) -> HerdrSavedMachineImportBlock? {
        let directRoutes = source.representative.routes.filter { !$0.usesJumpHost }
        return directRoutes.isEmpty ? .sourceUsesJumpHost : nil
    }

    package static func makeDraft(
        for savedMachine: HerdrSavedMachine,
        on source: HostMachine,
        resolved: SSHConfigResolution
    ) -> Result<HerdrSavedMachineDraft, HerdrSavedMachineImportBlock> {
        let eligibleRoutes = source.representative.routes.filter { !$0.usesJumpHost }
        guard !eligibleRoutes.isEmpty else {
            return .failure(.sourceUsesJumpHost)
        }
        if let proxyJump = resolved.proxyJump {
            return .failure(.targetUsesProxyJump(proxyJump))
        }
        if let proxyCommand = resolved.proxyCommand {
            return .failure(.targetUsesProxyCommand(proxyCommand))
        }

        let representative = source.representative
        var draft = HostDraft()
        draft.name = savedMachine.displayName
        draft.username = resolved.user
        draft.authMethod = representative.authMethod
        draft.certificateProfileID = representative.authMethod == .deviceKey ? representative.certificateProfileID : nil
        draft.routes = eligibleRoutes.map { sourceRoute in
            var route = HostRouteDraft()
            route.address = resolved.hostname
            route.port = String(resolved.port)
            route.jumpAddress = sourceRoute.address
            route.jumpPort = String(sourceRoute.port)
            route.jumpUsername = representative.username
            route.overlayNetworkID = sourceRoute.overlayNetworkID
            return route
        }
        return .success(
            HerdrSavedMachineDraft(
                draft: draft,
                preferredServer: savedMachine.targetServerKey,
                sourceHostName: source.name,
                savedMachine: savedMachine))
    }

    package static func matchingMachine(
        for savedMachine: HerdrSavedMachine,
        on source: HostMachine,
        in catalog: [HostMachine]
    ) -> HostMachine? {
        let sourceEndpoints = Set(
            source.representative.routes
                .filter { !$0.usesJumpHost }
                .map {
                    JumpEndpoint(
                        address: $0.address.trimmingCharacters(in: .whitespaces).lowercased(),
                        port: $0.port)
                })
        guard !sourceEndpoints.isEmpty else { return nil }

        let targetEndpoint = savedMachine.parsedTargetEndpoint
        let expectedName = savedMachine.displayName

        for candidate in catalog where candidate.id != source.id {
            let routesThroughSource = candidate.representative.routes.filter { route in
                guard let jumpHost = route.jumpHost else { return false }
                let endpoint = JumpEndpoint(
                    address: jumpHost.address.trimmingCharacters(in: .whitespaces).lowercased(),
                    port: jumpHost.port)
                return sourceEndpoints.contains(endpoint)
            }
            guard !routesThroughSource.isEmpty else { continue }

            if let targetEndpoint {
                let matchesRoute = routesThroughSource.contains { route in
                    let routeHost = route.address.trimmingCharacters(in: .whitespaces).lowercased()
                    guard routeHost == targetEndpoint.host else { return false }
                    if let targetPort = targetEndpoint.port, route.port != targetPort {
                        return false
                    }
                    if let targetUser = targetEndpoint.user, candidate.representative.username != targetUser {
                        return false
                    }
                    return true
                }
                if matchesRoute { return candidate }
            }

            if !candidate.givenName.isEmpty,
                candidate.givenName.caseInsensitiveCompare(expectedName) == .orderedSame
            {
                return candidate
            }
        }
        return nil
    }

    @MainActor
    package static func resolve(
        _ savedMachine: HerdrSavedMachine,
        on source: HostMachine,
        dependencies: HostOnboardingDependencies = HostOnboardingDependencies(),
        overlays: any OverlayRouteResolver = OverlayRouteDefaults.current()
    ) async -> Result<HerdrSavedMachineDraft, HerdrSavedMachineImportError> {
        if let block = sourceBlock(for: source) {
            return .failure(.blocked(block))
        }
        let host = source.representative
        let resolvedCredentials: SSHCredentials
        do {
            resolvedCredentials = try dependencies.credentials.credentials(for: host)
        } catch HostCredentialsError.passwordNotSet {
            return .failure(
                .resolutionFailed(
                    String(localized: "No password is saved for \(source.name). Edit the Host and enter one.")))
        } catch {
            if let transportError = TransportError(credentialStoreError: error) {
                return .failure(.resolutionFailed(transportError.presentation.message))
            }
            return .failure(
                .resolutionFailed(
                    String(localized: "Could not load credentials for \(source.name).")))
        }

        let policy = HostKeyPolicy(knownHosts: dependencies.knownHosts) { _ in false }
            .answeringKeyboardInteractive(hostName: source.name)
        let settings = SSHTransportSettings(
            host: host, credentials: resolvedCredentials, hostKeyPolicy: policy, overlays: overlays)
        let connection: any ServerKindDetectionConnection
        do {
            connection = try await dependencies.connector.connectForDetection(settings: settings)
        } catch {
            let failure = HostServerScanner.Failure(error, host: host)
            return .failure(.resolutionFailed(failure.message))
        }

        let resolutionResult: Result<SSHConfigResolution, Error>
        do {
            resolutionResult = .success(
                try await SSHConfigResolver.resolve(target: savedMachine.target, over: connection))
        } catch {
            resolutionResult = .failure(error)
        }
        try? await connection.close()

        switch resolutionResult {
        case .success(let resolved):
            switch makeDraft(for: savedMachine, on: source, resolved: resolved) {
            case .success(let draft):
                return .success(draft)
            case .failure(let block):
                return .failure(.blocked(block))
            }
        case .failure(let error):
            return .failure(.resolutionFailed(resolutionErrorMessage(error, sourceHostName: source.name)))
        }
    }

    private static func resolutionErrorMessage(_ error: any Error, sourceHostName: String) -> String {
        if let resolutionError = error as? SSHConfigResolutionError {
            switch resolutionError {
            case .invalidTarget:
                return String(localized: "This saved machine has an unsupported SSH target.")
            case .sshNotAvailable:
                return String(localized: "OpenSSH (ssh) is not available on \(sourceHostName) to read its SSH config.")
            case .commandFailed:
                return String(localized: "Could not read SSH config for this machine on \(sourceHostName).")
            case .malformedOutput, .missingHostname:
                return String(localized: "Could not determine this machine's address from \(sourceHostName)'s SSH config.")
            }
        }
        if let transportError = error as? TransportError {
            return transportError.presentation.message
        }
        return String(localized: "Could not read SSH config on \(sourceHostName).")
    }
}
