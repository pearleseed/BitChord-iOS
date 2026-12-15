import AuthenticationServices
import BitChordCore
import Foundation
import Observation
import Replay
import UIKit

#if os(iOS)
    import BackgroundTasks
#endif

/// Injectable interactive OAuth presenter boundary for Google Drive PKCE sign-in.
@MainActor
protocol GoogleDriveOAuthAuthorizing {
    func authorize(
        configuration: GoogleDriveOAuthConfiguration,
        loginHint: String?
    ) async throws -> GoogleDriveCredential
    func cancelAuthorization()
}

/// Live `ASWebAuthenticationSession` OAuth PKCE flow for Google Drive `drive.appdata`.
@MainActor
final class SystemGoogleDriveOAuthAuthorizer: NSObject, GoogleDriveOAuthAuthorizing,
    ASWebAuthenticationPresentationContextProviding
{
    private let session: URLSession
    private var activeSession: (id: UUID, session: ASWebAuthenticationSession)?

    init(session: URLSession = BitChordHTTP.session) {
        self.session = session
    }

    func authorize(
        configuration: GoogleDriveOAuthConfiguration,
        loginHint: String?
    ) async throws -> GoogleDriveCredential {
        guard configuration.isConfigured,
            let callbackScheme = configuration.redirectCallbackScheme
        else {
            throw GoogleDriveOAuthError.oauthNotConfigured
        }

        let pkce = GoogleDriveOAuthConfiguration.generatePKCE()
        let state = GoogleDriveOAuthConfiguration.generateState()
        guard
            let authorizeURL = configuration.authorizeURL(
                codeChallenge: pkce.challenge,
                state: state,
                loginHint: loginHint
            )
        else {
            throw GoogleDriveOAuthError.oauthNotConfigured
        }

        try Task.checkCancellation()
        let attemptID = UUID()
        let gate = OAuthCallbackGate<URL>()

        let callbackURL: URL = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard gate.install(continuation) else { return }
                cancelActiveSession()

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
                            gate.resume(with: .failure(GoogleDriveOAuthError.oauthCancelled))
                        } else {
                            gate.resume(
                                with: .failure(GoogleDriveOAuthError.oauthFailed(error.localizedDescription)))
                        }
                        return
                    }
                    guard let url else {
                        gate.resume(with: .failure(GoogleDriveOAuthError.oauthCancelled))
                        return
                    }
                    gate.resume(with: .success(url))
                }

                webSession.presentationContextProvider = self
                webSession.prefersEphemeralWebBrowserSession = false
                activeSession = (id: attemptID, session: webSession)

                if !webSession.start() {
                    clearActiveSession(attemptID: attemptID)
                    gate.resume(with: .failure(GoogleDriveOAuthError.oauthFailed("Could not start sign-in session")))
                }
            }
        } onCancel: {
            gate.resume(with: .failure(CancellationError()))
            Task { @MainActor [weak self] in
                self?.cancelActiveSession(attemptID: attemptID)
            }
        }

        let code = try GoogleDriveOAuthConfiguration.parseCallbackURL(callbackURL, expectedState: state)
        return try await configuration.exchangeCode(code, codeVerifier: pkce.verifier, session: session)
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

/// Keychain-backed `DriveAuthProviding` adapter that keeps OAuth tokens exclusively in
/// `AppSettings.googleDriveToken` (`google_drive_token` Keychain item) and refreshes silently when
/// a refresh token is available.
final class KeychainGoogleDriveAuthProvider: DriveAuthProviding, @unchecked Sendable {
    private let configuration: GoogleDriveOAuthConfiguration
    private let settings: AppSettings
    private let session: URLSession
    private let clock: @Sendable () -> Date

    init(
        configuration: GoogleDriveOAuthConfiguration,
        settings: AppSettings,
        session: URLSession = BitChordHTTP.session,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.configuration = configuration
        self.settings = settings
        self.session = session
        self.clock = clock
    }

    var isAvailable: Bool {
        configuration.isConfigured
    }

    func authorize(accountHint: String?) async throws -> DriveAuthOutcome {
        guard configuration.isConfigured else { return .needsConsent }
        let raw = await MainActor.run { settings.googleDriveToken }
        guard let stored = GoogleDriveCredential(rawStorageValue: raw) else {
            return .needsConsent
        }
        if !stored.isExpired(at: clock()) {
            return .granted(accessToken: stored.accessToken)
        }
        guard let refreshToken = stored.refreshToken else {
            await MainActor.run { settings.googleDriveToken = "" }
            return .needsConsent
        }
        do {
            let refreshed = try await configuration.refreshCredential(
                refreshToken,
                session: session,
                now: clock()
            )
            await MainActor.run {
                settings.googleDriveToken = refreshed.encodedStorageValue()
            }
            return .granted(accessToken: refreshed.accessToken)
        } catch GoogleDriveOAuthError.oauthFailed {
            // Revoked grant or invalid_grant: drop the dead credential so UI prompts Sign in again.
            await MainActor.run { settings.googleDriveToken = "" }
            return .needsConsent
        }
    }

    func clearToken(_ token: String) async {
        await MainActor.run {
            guard let stored = GoogleDriveCredential(rawStorageValue: settings.googleDriveToken),
                stored.accessToken == token
            else { return }
            if let refreshToken = stored.refreshToken {
                let expired = GoogleDriveCredential(
                    accessToken: stored.accessToken,
                    refreshToken: refreshToken,
                    expiresAt: .distantPast
                )
                settings.googleDriveToken = expired.encodedStorageValue()
            } else {
                settings.googleDriveToken = ""
            }
        }
    }

    func revoke(account: String) async {
        let raw = await MainActor.run { () -> String in
            let existing = settings.googleDriveToken
            settings.googleDriveToken = ""
            return existing
        }
        guard let stored = GoogleDriveCredential(rawStorageValue: raw) else { return }
        await configuration.revokeToken(stored.refreshToken ?? stored.accessToken, session: session)
    }
}

/// App-level `@Observable` Google Drive backup session wired into `AppModel`.
///
/// Wraps `DriveBackupCoordinator` so UI screens observe live state, OAuth PKCE runs through
/// `ASWebAuthenticationSession` when configured, and screen-initiated sync/restore tasks survive
/// navigating away from the Drive Backup screen.
@MainActor
@Observable
final class DriveBackupSession {
    let coordinator: DriveBackupCoordinator
    private(set) var connectError: String?
    private(set) var isAuthorizing = false

    var settings: DriveBackupSettings { coordinator.settings }
    var progress: DriveBackupProgress { coordinator.progress }
    var devices: DriveDevicesState { coordinator.devices }
    var result: DriveBackupResult? { coordinator.result }
    var isAvailable: Bool { coordinator.isAvailable }

    @ObservationIgnored private let appSettings: AppSettings
    @ObservationIgnored private let configuration: GoogleDriveOAuthConfiguration
    @ObservationIgnored private let oauthAuthorizer: any GoogleDriveOAuthAuthorizing
    @ObservationIgnored private var activeTasks: [UUID: Task<Void, Never>] = [:]

    init(
        coordinator: DriveBackupCoordinator,
        appSettings: AppSettings,
        configuration: GoogleDriveOAuthConfiguration = .resolved(),
        oauthAuthorizer: (any GoogleDriveOAuthAuthorizing)? = nil
    ) {
        self.coordinator = coordinator
        self.appSettings = appSettings
        self.configuration = configuration
        self.oauthAuthorizer = oauthAuthorizer ?? SystemGoogleDriveOAuthAuthorizer()
    }

    /// Cheap check for whether a Google Drive account is persisted in Drive's UserDefaults suite,
    /// used to avoid eagerly instantiating `driveBackup`, `URLSession`, and Replay stores on
    /// foreground/background transitions for unconnected users.
    static func hasStoredAccount(
        defaults: UserDefaults? = UserDefaults(suiteName: DriveBackupCoordinator.standardSuiteName)
    ) -> Bool {
        DriveBackupCoordinator.hasStoredAccount(defaults: defaults)
    }

    static func live(
        settings: AppSettings,
        stats: ReplayListeningStats,
        peers: PeerListeningStore = .standard(),
        syncedDirectory: URL = ReplaySyncEngine.standardSyncedDirectory(),
        searchHistory: SearchHistory,
        clock: @escaping @Sendable () -> Date = { Date() },
        configuration: GoogleDriveOAuthConfiguration = .resolved(),
        defaults: UserDefaults = UserDefaults(suiteName: DriveBackupCoordinator.standardSuiteName) ?? .standard
    ) -> DriveBackupSession {
        let auth = KeychainGoogleDriveAuthProvider(
            configuration: configuration,
            settings: settings,
            session: BitChordHTTP.session,
            clock: clock
        )
        let coordinator = DriveBackupCoordinator(
            api: GoogleDriveAPIClient(),
            auth: auth,
            defaults: defaults,
            stats: stats,
            appSettings: settings,
            peers: peers,
            syncedDirectory: syncedDirectory,
            reloadSearchHistory: { searchHistory.reload() },
            clock: clock,
            deviceNameProvider: { UIDevice.current.name },
            versionName: SettingsBackup.appVersion
        )
        return DriveBackupSession(
            coordinator: coordinator,
            appSettings: settings,
            configuration: configuration
        )
    }

    // MARK: - Sign in & Account

    func signIn(then after: (() -> Void)? = nil) async {
        guard isAvailable else {
            connectError = L10n.driveBackupUnavailable
            return
        }
        guard !isAuthorizing else { return }
        isAuthorizing = true
        connectError = nil
        defer { isAuthorizing = false }

        do {
            let outcome = try await coordinator.beginSignIn()
            switch outcome {
            case .granted(let token):
                do {
                    try await coordinator.completeSignIn(accessToken: token)
                } catch DriveAPIError.unauthorized {
                    await coordinator.clearCachedToken(token)
                    switch try await coordinator.beginSignIn() {
                    case .granted(let refreshedToken):
                        do {
                            try await coordinator.completeSignIn(accessToken: refreshedToken)
                        } catch DriveAPIError.unauthorized {
                            await coordinator.clearCachedToken(refreshedToken)
                            appSettings.googleDriveToken = ""
                            try await authorizeInteractivelyAndComplete()
                        }
                    case .needsConsent:
                        try await authorizeInteractivelyAndComplete()
                    }
                }
                after?()
            case .needsConsent:
                try await authorizeInteractivelyAndComplete()
                after?()
            }
        } catch is CancellationError {
            return
        } catch GoogleDriveOAuthError.oauthCancelled {
            return
        } catch {
            connectError = error.localizedDescription.isEmpty ? L10n.unknownError : error.localizedDescription
        }
    }

    private func authorizeInteractivelyAndComplete() async throws {
        let credential = try await oauthAuthorizer.authorize(
            configuration: configuration,
            loginHint: settings.account
        )
        appSettings.googleDriveToken = credential.encodedStorageValue()
        try await coordinator.completeSignIn(accessToken: credential.accessToken)
    }

    func disconnect() {
        launchBackground { [coordinator] in
            await coordinator.disconnect()
        }
    }

    // MARK: - Settings & Device actions

    func setFrequency(_ frequency: BackupFrequency) {
        coordinator.setFrequency(frequency)
    }

    func setOverCellular(_ enabled: Bool) {
        coordinator.setOverCellular(enabled)
    }

    func rename(_ name: String) {
        coordinator.rename(name)
    }

    func clearResult() {
        coordinator.clearResult()
    }

    func dismissForkNotice() {
        coordinator.dismissForkNotice()
    }

    func defaultDeviceName() -> String {
        coordinator.defaultDeviceName()
    }

    func refreshDevices() async {
        await coordinator.refreshDevices()
    }

    func chooseNewDevice() {
        launchBackground { [coordinator] in
            _ = await coordinator.chooseNewDevice(syncImmediately: true)
        }
    }

    func syncNow() {
        launchBackground { [coordinator] in
            _ = await coordinator.syncNow()
        }
    }

    func restore(as device: RemoteDevice, confirmed: Bool) {
        guard confirmed else { return }
        launchBackground { [coordinator] in
            _ = await coordinator.restore(as: device, confirmed: true)
        }
    }

    func remove(device: RemoteDevice) {
        launchBackground { [coordinator] in
            await coordinator.remove(device: device)
        }
    }

    /// Runs a peer-pull catch-up when the app returns to the foreground and the last pull is stale.
    func foregroundCatchUpIfNeeded(isMetered: Bool) async {
        guard coordinator.foregroundCatchUpDue() else { return }
        if isMetered && !settings.overCellular { return }
        _ = await coordinator.runSync(push: false)
    }

    private func launchBackground(_ operation: @escaping @MainActor () async -> Void) {
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            defer { self?.activeTasks.removeValue(forKey: id) }
            await operation()
        }
        activeTasks[id] = task
    }
}

#if os(iOS)
    /// Registers and schedules `BGAppRefreshTask` automatic backups for Google Drive.
    enum DriveBackupRefreshScheduler {
        static let taskIdentifier = "com.music.bitchord.drive-backup"
        @MainActor private static var registered = false

        static var isPermittedInBundle: Bool {
            let ids = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String]
            return ids?.contains(taskIdentifier) == true
        }

        @MainActor
        static func registerIfNeeded(scheduler: BGTaskScheduler = .shared) {
            guard !RootView.isUnitTestHost, !registered, isPermittedInBundle else { return }
            registered = true
            scheduler.register(forTaskWithIdentifier: taskIdentifier, using: nil) { task in
                guard let refreshTask = task as? BGAppRefreshTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                let finished = AtomicFlag(false)
                let jobBox = LockedValue<Task<Void, Never>?>(nil)
                refreshTask.expirationHandler = {
                    jobBox.value?.cancel()
                    if !finished.exchange(true) {
                        refreshTask.setTaskCompleted(success: false)
                    }
                }
                let job = Task { @MainActor in
                    guard let model = SystemAppAccess.model() else {
                        if !finished.exchange(true) { refreshTask.setTaskCompleted(success: false) }
                        return
                    }
                    scheduleIfNeeded(for: model, scheduler: scheduler)
                    let isMetered = model.network.status.isMetered == true
                    let success: Bool
                    if model.activeDriveBackup != nil || DriveBackupSession.hasStoredAccount(),
                        model.driveBackup.coordinator.shouldRunInBackground(isMetered: isMetered)
                    {
                        let outcome = await model.driveBackup.coordinator.runSync(push: true)
                        switch outcome {
                        case .failed(_, let retryable): success = !retryable
                        default: success = true
                        }
                    } else {
                        success = true
                    }
                    if !finished.exchange(true) {
                        refreshTask.setTaskCompleted(success: success)
                    }
                }
                jobBox.value = job
            }
        }

        @MainActor
        static func scheduleIfNeeded(for model: AppModel, scheduler: BGTaskScheduler = .shared) {
            guard !RootView.isUnitTestHost,
                model.launch.integratesWithSystem,
                !model.launch.isUITest,
                isPermittedInBundle
            else { return }
            guard model.activeDriveBackup != nil || DriveBackupSession.hasStoredAccount() else {
                scheduler.cancel(taskRequestWithIdentifier: taskIdentifier)
                return
            }
            guard let nextDate = model.driveBackup.coordinator.nextScheduledDate() else {
                scheduler.cancel(taskRequestWithIdentifier: taskIdentifier)
                return
            }
            guard UIApplication.shared.backgroundRefreshStatus == .available else { return }
            let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
            request.earliestBeginDate = nextDate
            do {
                try scheduler.submit(request)
            } catch {
                DebugLog.d("Replay", "could not schedule Drive backup refresh: \(error)")
            }
        }
    }
#endif
