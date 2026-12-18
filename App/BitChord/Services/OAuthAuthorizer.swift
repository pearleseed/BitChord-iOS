import AuthenticationServices
import Foundation
import UIKit
import os

/// Thread-safe one-shot gate preventing `CheckedContinuation` double-resume across
/// `ASWebAuthenticationSession` callbacks, `start() == false`, and task cancellation.
final class OAuthCallbackGate<Value: Sendable>: Sendable {
    private enum Outcome: Sendable {
        case pending
        case resolved(Result<Value, Error>)
    }

    private struct State: Sendable {
        var continuation: CheckedContinuation<Value, Error>?
        var outcome: Outcome = .pending
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func install(_ continuation: CheckedContinuation<Value, Error>) -> Bool {
        let immediate: Result<Value, Error>? = state.withLock { state in
            if case .resolved(let result) = state.outcome {
                return result
            }
            state.continuation = continuation
            return nil
        }
        if let immediate {
            continuation.resume(with: immediate)
            return false
        }
        return true
    }

    @discardableResult
    func resume(with result: Result<Value, Error>) -> Bool {
        let target: CheckedContinuation<Value, Error>? = state.withLock { state in
            guard case .pending = state.outcome else { return nil }
            state.outcome = .resolved(result)
            guard let continuation = state.continuation else { return nil }
            state.continuation = nil
            return continuation
        }
        guard let target else { return false }
        target.resume(with: result)
        return true
    }
}

/// Shared `ASWebAuthenticationSession` coordinator used by Spotify PKCE and Google Drive OAuth.
@MainActor
final class SystemOAuthAuthorizer: NSObject, ASWebAuthenticationPresentationContextProviding {
    enum Failure: Error {
        case cancelled
        case failed(String)
    }

    private var activeSession: (id: UUID, session: ASWebAuthenticationSession)?

    func authorize(
        url authorizeURL: URL,
        callbackScheme: String,
        prefersEphemeralWebBrowserSession: Bool
    ) async throws -> URL {
        try Task.checkCancellation()
        let attemptID = UUID()
        let gate = OAuthCallbackGate<URL>()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard gate.install(continuation) else { return }
                cancelAuthorization()

                let webSession = ASWebAuthenticationSession(
                    url: authorizeURL,
                    callbackURLScheme: callbackScheme
                ) { [weak self] url, error in
                    Task { @MainActor [weak self] in
                        self?.clearActiveSession(attemptID: attemptID)
                    }
                    if let error {
                        let nsError = error as NSError
                        if nsError.domain == ASWebAuthenticationSessionErrorDomain,
                            nsError.code == ASWebAuthenticationSessionError.canceledLogin.rawValue
                        {
                            gate.resume(with: .failure(Failure.cancelled))
                        } else {
                            gate.resume(with: .failure(Failure.failed(error.localizedDescription)))
                        }
                        return
                    }
                    guard let url else {
                        gate.resume(with: .failure(Failure.cancelled))
                        return
                    }
                    gate.resume(with: .success(url))
                }

                webSession.presentationContextProvider = self
                webSession.prefersEphemeralWebBrowserSession = prefersEphemeralWebBrowserSession
                activeSession = (id: attemptID, session: webSession)

                if !webSession.start() {
                    clearActiveSession(attemptID: attemptID)
                    gate.resume(with: .failure(Failure.failed("Could not start sign-in session")))
                }
            }
        } onCancel: {
            gate.resume(with: .failure(CancellationError()))
            Task { @MainActor [weak self] in
                self?.cancelActiveSession(attemptID: attemptID)
            }
        }
    }

    func cancelAuthorization() {
        cancelActiveSession()
    }

    private func clearActiveSession(attemptID: UUID) {
        if activeSession?.id == attemptID {
            activeSession = nil
        }
    }

    private func cancelActiveSession(attemptID: UUID? = nil) {
        guard let current = activeSession else { return }
        if let attemptID, current.id != attemptID { return }
        activeSession = nil
        current.session.cancel()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        if let keyWindow = activeScene?.windows.first(where: \.isKeyWindow) ?? activeScene?.windows.first {
            return keyWindow
        }
        return ASPresentationAnchor()
    }
}
