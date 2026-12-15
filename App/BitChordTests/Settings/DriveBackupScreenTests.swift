import BitChordCore
import Replay
import SwiftUI
import XCTest

@testable import BitChord

private actor AppTestDriveAPI: DriveAPIClient {
    var userProfile = DriveUserProfile(email: "user@example.com", name: "User")
    var files: [String: (file: DriveFile, data: Data)] = [:]
    var nextId = 1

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

    func profile(accessToken: String) async throws -> DriveUserProfile { userProfile }
    func listAll(accessToken: String) async throws -> [DriveFile] { files.values.map(\.file) }

    func put(
        accessToken: String,
        name: String,
        data: Data,
        properties: [String: String],
        existingId: String?
    ) async throws -> DriveFile {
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
        guard let item = files.values.first(where: { $0.file.id == id }) else {
            throw DriveAPIError.httpError(code: 404, message: "Not found")
        }
        return item.data
    }

    func delete(accessToken: String, id: String) async throws {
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

    private func makeSession(
        settings: AppSettings,
        api: AppTestDriveAPI = AppTestDriveAPI(),
        configuration: GoogleDriveOAuthConfiguration = GoogleDriveOAuthConfiguration(
            clientId: "12345-test.apps.googleusercontent.com",
            redirectURI: "bitchord://google-drive-callback"
        ),
        authorizer: StubDriveOAuthAuthorizer? = nil
    ) -> (
        session: DriveBackupSession, stats: ReplayListeningStats, api: AppTestDriveAPI,
        authorizer: StubDriveOAuthAuthorizer
    ) {
        let resolvedAuthorizer = authorizer ?? StubDriveOAuthAuthorizer()
        let stats = makeStats()
        let auth = KeychainGoogleDriveAuthProvider(configuration: configuration, settings: settings)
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

    private func makeApp(settings: AppSettings, driveBackup: DriveBackupSession) -> AppModel {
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
