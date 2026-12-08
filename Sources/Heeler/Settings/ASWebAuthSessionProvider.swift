import AuthenticationServices
import UIKit
import HeelerDomain

/// Production `ASWebAuthenticationSession` wrapper with strong retention, task cancellation
/// support, single-resume guard, and friendly error mapping.
@MainActor
final class ASWebAuthSessionProvider: NSObject, StepCAWebAuthSessionProvider, ASWebAuthenticationPresentationContextProviding {
    private var activeSession: ASWebAuthenticationSession?

    func authenticate(
        url: URL,
        callbackScheme: String,
        prefersEphemeralSession: Bool
    ) async throws -> URL {
        try Task.checkCancellation()

        final class ResumeBox: @unchecked Sendable {
            var resumed = false
            var session: ASWebAuthenticationSession?
            var continuation: CheckedContinuation<URL, Error>?
        }
        let box = ResumeBox()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                box.continuation = continuation
                let session = ASWebAuthenticationSession(
                    url: url,
                    callback: .customScheme(callbackScheme)
                ) { [weak self] callbackURL, error in
                    Task { @MainActor in
                        guard !box.resumed else { return }
                        box.resumed = true
                        if let current = self?.activeSession, current === box.session {
                            self?.activeSession = nil
                        }
                        box.session = nil
                        let cont = box.continuation
                        box.continuation = nil

                        if let authErr = error as? ASWebAuthenticationSessionError {
                            switch authErr.code {
                            case .canceledLogin:
                                cont?.resume(throwing: DeviceKeyCertificateRenewalError.cancelled)
                            case .presentationContextNotProvided, .presentationContextInvalid:
                                cont?.resume(throwing: DeviceKeyCertificateRenewalError.webAuthLaunchFailed)
                            @unknown default:
                                cont?.resume(throwing: DeviceKeyCertificateRenewalError.oidcFailed(authErr.localizedDescription))
                            }
                            return
                        }
                        if let error {
                            cont?.resume(throwing: DeviceKeyCertificateRenewalError.oidcFailed(error.localizedDescription))
                            return
                        }
                        guard let callbackURL else {
                            cont?.resume(throwing: DeviceKeyCertificateRenewalError.oidcFailed(String(localized: "No sign-in callback received.")))
                            return
                        }
                        cont?.resume(returning: callbackURL)
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = prefersEphemeralSession
                self.activeSession = session
                box.session = session

                if !session.start() {
                    guard !box.resumed else { return }
                    box.resumed = true
                    if let current = self.activeSession, current === session {
                        self.activeSession = nil
                    }
                    box.session = nil
                    let cont = box.continuation
                    box.continuation = nil
                    cont?.resume(throwing: DeviceKeyCertificateRenewalError.webAuthLaunchFailed)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                let session = box.session
                session?.cancel()
                if let current = self?.activeSession, current === session {
                    self?.activeSession = nil
                }
                box.session = nil
                guard !box.resumed else { return }
                box.resumed = true
                let cont = box.continuation
                box.continuation = nil
                cont?.resume(throwing: CancellationError())
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let active = scenes.first(where: { $0.activationState == .foregroundActive }),
           let keyWindow = active.windows.first(where: \.isKeyWindow)
        {
            return keyWindow
        }
        if let window = scenes.flatMap(\.windows).first {
            return window
        }
        return ASPresentationAnchor()
    }
}
