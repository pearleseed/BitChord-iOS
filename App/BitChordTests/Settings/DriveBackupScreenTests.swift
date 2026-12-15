import BitChordCore
import Replay
import SwiftUI
import XCTest

@testable import BitChord

private actor AppTestDriveAPI: DriveAPIClient {
    var userProfile = DriveUserProfile(email: "user@example.com", name: "User")
    var files: [String: (file: DriveFile, data: Data)] = [:]
    var unauthorizedTokens: Set<String> = []
    var nextId = 1

    func setUnauthorizedTokens(_ tokens: Set<String>) {
        unauthorizedTokens = tokens
    }

    private func verifyToken(_ accessToken: String) throws {
        if unauthorizedTokens.contains(accessToken) {
            throw DriveAPIError.unauthorized
        }
    }

    func seed(name: String, data: Data, properties: [String: String] = [:]) {
        let id = "f-\(nextId)"
        nextId += 1
        files[name] = (
            DriveFile(
                id: id, name: name, md5: "m-\(id)", modifiedAt: "2026-08-01T00:00:00Z", sizeBytes: Int64(data.count),
                properties: properties),
            data
        )
    }

    func profile(accessToken: String) async throws -> DriveUserProfile {
        try verifyToken(accessToken)
        return userProfile
    }

    func listAll(accessToken: String) async throws -> [DriveFile] {
        try verifyToken(accessToken)
        return files.values.map(\.file)
    }

    func put(
        accessToken: String,
        name: String,
        data: Data,
        properties: [String: String],
        existingId: String?
    ) async throws -> DriveFile {
        try verifyToken(accessToken)
        let id =
            existingId
            ?? {
                let v = "f-\(nextId)"
                nextId += 1
                return v
            }()
        let f = DriveFile(
            id: id, name: name, md5: "m-\(id)", modifiedAt: "2026-08-01T00:00:00Z",
            sizeBytes: Int64(data.count), properties: properties
        )
        files[name] = (f, data)
        return f
    }

    func download(
        accessToken: String,
        id: String,
        expectedBytes: Int64,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> Data {
        try verifyToken(accessToken)
        guard let item = files.values.first(where: { $0.file.id == id }) else {
            throw DriveAPIError.httpError(code: 404, message: "Not found")
        }
        return item.data
    }

    func delete(accessToken: String, id: String) async throws {
        try verifyToken(accessToken)
        if let key = files.first(where: { $0.value.file.id == id })?.key {
            files.removeValue(forKey: key)
        }
    }
}

@MainActor
private final class StubDriveOAuthAuthorizer: GoogleDriveOAuthAuthorizing {
    var result: Result<GoogleDriveCredential, Error> = .success(
        GoogleDriveCredential(
            accessToken: "oauth-access-token",
            refreshToken: "oauth-refresh-token",
            expiresAt: Date().addingTimeInterval(3_600)
        )
    )
    private(set) var authorizeCount = 0

    func authorize(
        configuration: GoogleDriveOAuthConfiguration,
        loginHint: String?
    ) async throws -> GoogleDriveCredential {
        authorizeCount += 1
        return try result.get()
    }

    func cancelAuthorization() {}
}

@MainActor
final class DriveBackupScreenTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "bitchord.drive.ui.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    private func makeStats() -> ReplayListeningStats {
        let dir = FileManager.default.temporaryDirectory.appending(
            path: "drive-ui-stats-\(UUID().uuidString)", directoryHint: .isDirectory
        )
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return ReplayListeningStats(store: JSONFileStore(directory: dir))
    }

    private func makeStubURLSession() -> URLSession {
        SettingsStubURLProtocol.reset()
        addTeardownBlock { SettingsStubURLProtocol.reset() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SettingsStubURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func makeSession(
        settings: AppSettings,
        api: AppTestDriveAPI = AppTestDriveAPI(),
        configuration: GoogleDriveOAuthConfiguration = GoogleDriveOAuthConfiguration(
            clientId: "12345-test.apps.googleusercontent.com",
            redirectURI: "bitchord://google-drive-callback"
        ),
        authorizer: StubDriveOAuthAuthorizer? = nil,
        urlSession: URLSession = BitChordHTTP.session
    ) -> (
        session: DriveBackupSession, stats: ReplayListeningStats, api: AppTestDriveAPI,
        authorizer: StubDriveOAuthAuthorizer
    ) {
        let resolvedAuthorizer = authorizer ?? StubDriveOAuthAuthorizer()
        let stats = makeStats()
        let auth = KeychainGoogleDriveAuthProvider(
            configuration: configuration,
            settings: settings,
            session: urlSession
        )
        let coordinator = DriveBackupCoordinator(
            api: api,
            auth: auth,
            defaults: makeDefaults(),
            stats: stats,
            appSettings: settings,
            deviceNameProvider: { "Test iPhone" },
            versionName: "1.6"
        )
        let session = DriveBackupSession(
            coordinator: coordinator,
            appSettings: settings,
            configuration: configuration,
            oauthAuthorizer: resolvedAuthorizer
        )
        return (session, stats, api, resolvedAuthorizer)
    }

    func testSettingsRowSummaryReflectsConnectionStates() {
        var state = DriveBackupSettings()
        XCTAssertEqual(DriveBackupSettingsRow.summaryValue(for: state), L10n.off)

        state.account = "u@example.com"
        state.needsSignIn = true
        XCTAssertEqual(DriveBackupSettingsRow.summaryValue(for: state), L10n.driveSignInAgain)

        state.needsSignIn = false
        state.identity = DeviceIdentity(installId: "i", deviceId: nil, deviceName: "iPhone")
        XCTAssertEqual(DriveBackupSettingsRow.summaryValue(for: state), L10n.driveDeviceNotSet)

        state.identity = DeviceIdentity(installId: "i", deviceId: "d1", deviceName: "iPhone")
        state.frequency = .weekly
        XCTAssertEqual(DriveBackupSettingsRow.summaryValue(for: state), L10n.driveFrequencyWeekly)
    }

    func testUnconfiguredOAuthSurfacesUnavailableStateAndNeverStartsAuthorization() async {
        let settings = makeSettingsTestSettings()
        let unconfigured = GoogleDriveOAuthConfiguration(
            clientId: "$(GOOGLE_DRIVE_CLIENT_ID)",
            redirectURI: "$(GOOGLE_DRIVE_REDIRECT_URI)"
        )
        let (session, _, _, authorizer) = makeSession(settings: settings, configuration: unconfigured)
        XCTAssertFalse(session.isAvailable)

        await session.signIn()
        XCTAssertEqual(authorizer.authorizeCount, 0)
        XCTAssertEqual(session.connectError, L10n.driveBackupUnavailable)
        XCTAssertNil(session.settings.account)
    }

    func testSignInStoresTokenInKeychainAndConnectsCoordinator() async {
        let settings = makeSettingsTestSettings()
        let (session, _, _, authorizer) = makeSession(settings: settings)
        XCTAssertTrue(session.isAvailable)

        await session.signIn()
        XCTAssertEqual(authorizer.authorizeCount, 1)
        XCTAssertNil(session.connectError)
        XCTAssertEqual(session.settings.account, "user@example.com")
        XCTAssertEqual(session.settings.accountName, "User")
        XCTAssertFalse(settings.googleDriveToken.isEmpty)
        XCTAssertNil(settings.exportPrefs()["google_drive_token"])
    }

    func testDriveBackupAndDevicesScreensRenderAcrossStates() async throws {
        // 1. Unconfigured OAuth state renders cleanly.
        let unconfiguredSettings = makeSettingsTestSettings()
        let (unconfiguredSession, _, _, _) = makeSession(
            settings: unconfiguredSettings,
            configuration: GoogleDriveOAuthConfiguration(clientId: "", redirectURI: "")
        )
        let unconfiguredApp = makeApp(settings: unconfiguredSettings, driveBackup: unconfiguredSession)
        settingsHostAndLayOut(NavigationStack { DriveBackupScreen() }.settingsTestEnvironment(unconfiguredApp))

        // 2. Disconnected -> Connected -> Devices screen render cleanly.
        let settings = makeSettingsTestSettings()
        let api = AppTestDriveAPI()
        let remoteManifest = DeviceManifest(
            deviceId: "other-ipad",
            name: "iPad Pro",
            ownerInstall: "inst-ipad",
            updatedAt: 1_750_000_000_000,
            versionName: "1.6",
            months: ["2026-08": "h1"],
            settings: [:]
        )
        await api.seed(
            name: DriveBackupWire.manifestFileName(deviceId: "other-ipad"),
            data: try DriveBackupWire.encodeManifest(remoteManifest),
            properties: [
                DriveBackupWire.propertyKind: DriveBackupWire.kindDevice,
                DriveBackupWire.propertyDeviceId: "other-ipad"
            ]
        )
        let (session, _, _, _) = makeSession(settings: settings, api: api)
        let app = makeApp(settings: settings, driveBackup: session)

        // Disconnected screen
        settingsHostAndLayOut(NavigationStack { DriveBackupScreen() }.settingsTestEnvironment(app))

        // Connected + needsDevice screen + DriveDevicesScreen
        await session.signIn()
        XCTAssertTrue(session.settings.needsDevice)
        settingsHostAndLayOut(NavigationStack { DriveBackupScreen() }.settingsTestEnvironment(app))
        settingsHostAndLayOut(NavigationStack { DriveDevicesScreen() }.settingsTestEnvironment(app))
    }

    func testKeychainAuthProviderPreservesRefreshTokenOn503And429AndClearsOnInvalidGrant() async throws {
        let settings = makeSettingsTestSettings()
        let urlSession = makeStubURLSession()
        let config = GoogleDriveOAuthConfiguration(
            clientId: "12345-test.apps.googleusercontent.com",
            redirectURI: "bitchord://google-drive-callback"
        )
        let expiredCredential = GoogleDriveCredential(
            accessToken: "expired-acc",
            refreshToken: "keep-ref",
            expiresAt: .distantPast
        )
        settings.googleDriveToken = expiredCredential.encodedStorageValue()
        let provider = KeychainGoogleDriveAuthProvider(
            configuration: config,
            settings: settings,
            session: urlSession
        )

        // 1. Transient 503 throws networkError and keeps the refresh token in Keychain.
        SettingsStubURLProtocol.reply("oauth2.googleapis.com/token", status: 503, json: "Service Unavailable")
        do {
            _ = try await provider.authorize(accountHint: nil)
            XCTFail("Expected networkError on HTTP 503")
        } catch let error as GoogleDriveOAuthError {
            XCTAssertEqual(error, .networkError("HTTP 503"))
        }
        XCTAssertEqual(GoogleDriveCredential(rawStorageValue: settings.googleDriveToken)?.refreshToken, "keep-ref")

        // 2. Rate-limit 429 throws networkError and keeps the refresh token in Keychain.
        SettingsStubURLProtocol.reply("oauth2.googleapis.com/token", status: 429, json: "Too Many Requests")
        do {
            _ = try await provider.authorize(accountHint: nil)
            XCTFail("Expected networkError on HTTP 429")
        } catch let error as GoogleDriveOAuthError {
            XCTAssertEqual(error, .networkError("HTTP 429"))
        }
        XCTAssertEqual(GoogleDriveCredential(rawStorageValue: settings.googleDriveToken)?.refreshToken, "keep-ref")

        // 3. OAuth 400 invalid_grant clears Keychain and asks for interactive consent.
        SettingsStubURLProtocol.reply(
            "oauth2.googleapis.com/token",
            status: 400,
            json: #"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#
        )
        let outcome = try await provider.authorize(accountHint: nil)
        XCTAssertEqual(outcome, .needsConsent)
        XCTAssertEqual(settings.googleDriveToken, "")
    }

    func testSignInRecoversFromNonExpiredRevokedTokenViaRefreshAndInteractiveFallback() async {
        // Case A: cached non-expired token is revoked on server, refresh also returns invalid_grant -> interactive OAuth.
        do {
            let settings = makeSettingsTestSettings()
            let urlSession = makeStubURLSession()
            let api = AppTestDriveAPI()
            await api.setUnauthorizedTokens(["revoked-acc"])
            settings.googleDriveToken = GoogleDriveCredential(
                accessToken: "revoked-acc",
                refreshToken: "revoked-ref",
                expiresAt: Date().addingTimeInterval(3_600)
            ).encodedStorageValue()
            SettingsStubURLProtocol.reply(
                "oauth2.googleapis.com/token",
                status: 400,
                json: #"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#
            )
            let (session, _, _, authorizer) = makeSession(settings: settings, api: api, urlSession: urlSession)

            await session.signIn()
            XCTAssertEqual(authorizer.authorizeCount, 1)
            XCTAssertNil(session.connectError)
            XCTAssertEqual(session.settings.account, "user@example.com")
            XCTAssertEqual(
                GoogleDriveCredential(rawStorageValue: settings.googleDriveToken)?.accessToken,
                "oauth-access-token"
            )
        }

        // Case B: cached non-expired token has no refresh token and is revoked -> falls through directly to interactive OAuth.
        do {
            let settings = makeSettingsTestSettings()
            let urlSession = makeStubURLSession()
            let api = AppTestDriveAPI()
            await api.setUnauthorizedTokens(["revoked-only"])
            settings.googleDriveToken = GoogleDriveCredential(
                accessToken: "revoked-only",
                refreshToken: nil,
                expiresAt: Date().addingTimeInterval(3_600)
            ).encodedStorageValue()
            let (session, _, _, authorizer) = makeSession(settings: settings, api: api, urlSession: urlSession)

            await session.signIn()
            XCTAssertEqual(authorizer.authorizeCount, 1)
            XCTAssertNil(session.connectError)
            XCTAssertEqual(session.settings.account, "user@example.com")
        }

        // Case C: cached non-expired access token is revoked, but refresh token is still valid -> silent refresh succeeds.
        do {
            let settings = makeSettingsTestSettings()
            let urlSession = makeStubURLSession()
            let api = AppTestDriveAPI()
            await api.setUnauthorizedTokens(["revoked-acc"])
            settings.googleDriveToken = GoogleDriveCredential(
                accessToken: "revoked-acc",
                refreshToken: "valid-ref",
                expiresAt: Date().addingTimeInterval(3_600)
            ).encodedStorageValue()
            SettingsStubURLProtocol.reply(
                "oauth2.googleapis.com/token",
                status: 200,
                json: #"{"access_token":"refreshed-acc","expires_in":3600}"#
            )
            let (session, _, _, authorizer) = makeSession(settings: settings, api: api, urlSession: urlSession)

            await session.signIn()
            XCTAssertEqual(authorizer.authorizeCount, 0)
            XCTAssertNil(session.connectError)
            XCTAssertEqual(session.settings.account, "user@example.com")
            XCTAssertEqual(
                GoogleDriveCredential(rawStorageValue: settings.googleDriveToken)?.accessToken,
                "refreshed-acc"
            )
        }
    }

    func testHasStoredAccountGuardAndUnconnectedSceneTransitionsDoNotMaterializeDriveBackup() {
        let defaults = makeDefaults()
        XCTAssertFalse(DriveBackupSession.hasStoredAccount(defaults: defaults))

        defaults.set("", forKey: "account")
        XCTAssertFalse(DriveBackupSession.hasStoredAccount(defaults: defaults))

        defaults.set("   ", forKey: "account")
        XCTAssertFalse(DriveBackupSession.hasStoredAccount(defaults: defaults))

        defaults.set("user@example.com", forKey: "account")
        XCTAssertTrue(DriveBackupSession.hasStoredAccount(defaults: defaults))

        // Unconnected AppModel must not materialize `driveBackup` on foreground/background transitions.
        let settings = makeSettingsTestSettings()
        let uiTestApp = makeApp(settings: settings, driveBackup: nil)
        XCTAssertNil(uiTestApp.activeDriveBackup)
        uiTestApp.scenePhaseChanged(.active)
        uiTestApp.scenePhaseChanged(.background)
        XCTAssertNil(uiTestApp.activeDriveBackup)

        // Even with system-integrated launch flags, when no Drive account is stored the cheap guard
        // skips instantiating `driveBackup`.
        if !DriveBackupSession.hasStoredAccount() {
            var liveLaunch = AppLaunchOptions()
            liveLaunch.restoresQueue = false
            liveLaunch.integratesWithSystem = true
            liveLaunch.isUITest = false
            let liveApp = AppModel(
                settings: settings,
                likeState: LikeState(),
                searchHistory: SearchHistory(defaults: makeDefaults()),
                network: NetworkMonitor(),
                innerTube: .init(),
                audioCache: nil,
                launch: liveLaunch,
                driveBackup: nil
            )
            XCTAssertNil(liveApp.activeDriveBackup)
            liveApp.scenePhaseChanged(.active)
            liveApp.scenePhaseChanged(.background)
            XCTAssertNil(liveApp.activeDriveBackup)
        }
    }

    private func makeApp(settings: AppSettings, driveBackup: DriveBackupSession?) -> AppModel {
        var launch = AppLaunchOptions()
        launch.restoresQueue = false
        launch.integratesWithSystem = false
        launch.isUITest = true
        return AppModel(
            settings: settings,
            likeState: LikeState(),
            searchHistory: SearchHistory(defaults: makeDefaults()),
            network: NetworkMonitor(),
            innerTube: .init(),
            audioCache: nil,
            launch: launch,
            driveBackup: driveBackup
        )
    }
}
