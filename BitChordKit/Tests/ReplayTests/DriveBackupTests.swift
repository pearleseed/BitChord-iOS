import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import Replay

// MARK: - Offline Mocks

private actor MockDriveAPIClient: DriveAPIClient {
    struct StoredFile {
        var file: DriveFile
        var data: Data
    }

    var userProfile = DriveUserProfile(email: "listener@example.com", name: "Listener")
    var filesByName: [String: StoredFile] = [:]
    var failUnauthorizedCount = 0
    var failNextListError: Error?
    var failNextPutError: Error?
    var failNextDownloadError: Error?
    var deletedIds: [String] = []
    var profileTokens: [String] = []
    var putCallCount = 0
    var downloadCallCount = 0
    var nextId = 1
    var putGate: AsyncStream<Void>.Continuation?
    var holdFirstPut = false
    private var putHoldActive = false
    private var putStartedContinuation: CheckedContinuation<Void, Never>?
    var holdNextList = false
    private var listHoldActive = false
    private var listStartedContinuation: CheckedContinuation<Void, Never>?
    private var listReleaseContinuation: CheckedContinuation<Void, Error>?

    private func consumeUnauthorizedIfNeeded() throws {
        if failUnauthorizedCount > 0 {
            failUnauthorizedCount -= 1
            throw DriveAPIError.unauthorized
        }
    }

    func seedFile(
        name: String,
        data: Data,
        properties: [String: String] = [:],
        modifiedAt: String = "2026-08-01T00:00:00Z"
    ) {
        let id = "file-\(nextId)"
        nextId += 1
        let file = DriveFile(
            id: id,
            name: name,
            md5: "md5-\(data.count)-\(data.hashValue)",
            modifiedAt: modifiedAt,
            sizeBytes: Int64(data.count),
            properties: properties
        )
        filesByName[name] = StoredFile(file: file, data: data)
    }

    func seedManifest(_ manifest: DeviceManifest) throws {
        let data = try DriveBackupWire.encodeManifest(manifest)
        seedFile(
            name: DriveBackupWire.manifestFileName(deviceId: manifest.deviceId),
            data: data,
            properties: [
                DriveBackupWire.propertyKind: DriveBackupWire.kindDevice,
                DriveBackupWire.propertyDeviceId: manifest.deviceId
            ]
        )
    }

    func seedMonth(deviceId: String, month: String, data: Data) {
        seedFile(
            name: DriveBackupWire.monthFileName(deviceId: deviceId, month: month),
            data: data,
            properties: [
                DriveBackupWire.propertyKind: DriveBackupWire.kindReplay,
                DriveBackupWire.propertyDeviceId: deviceId,
                DriveBackupWire.propertyMonth: month
            ]
        )
    }

    func allFiles() -> [DriveFile] {
        filesByName.values.map(\.file)
    }

    func storedData(named name: String) -> Data? {
        filesByName[name]?.data
    }

    func setFailUnauthorizedCount(_ count: Int) {
        failUnauthorizedCount = count
    }

    func setFailNextListError(_ error: Error?) {
        failNextListError = error
    }

    func setFailNextPutError(_ error: Error?) {
        failNextPutError = error
    }

    func setFailNextDownloadError(_ error: Error?) {
        failNextDownloadError = error
    }

    func setHoldFirstPut(_ hold: Bool) {
        holdFirstPut = hold
        putHoldActive = false
    }

    func waitForHeldPut() async {
        if putHoldActive { return }
        await withCheckedContinuation { cont in
            if putHoldActive {
                cont.resume()
            } else {
                putStartedContinuation = cont
            }
        }
    }

    func releaseHeldPut() {
        putHoldActive = false
        putGate?.yield()
        putGate?.finish()
        putGate = nil
    }

    func setHoldNextList(_ hold: Bool) {
        holdNextList = hold
        listHoldActive = false
    }

    func waitForHeldList() async {
        if listHoldActive { return }
        await withCheckedContinuation { cont in
            if listHoldActive {
                cont.resume()
            } else {
                listStartedContinuation = cont
            }
        }
    }

    func cancelHeldList() {
        listHoldActive = false
        listReleaseContinuation?.resume(throwing: CancellationError())
        listReleaseContinuation = nil
    }

    func releaseHeldList() {
        listHoldActive = false
        listReleaseContinuation?.resume()
        listReleaseContinuation = nil
    }

    func profile(accessToken: String) async throws -> DriveUserProfile {
        profileTokens.append(accessToken)
        try consumeUnauthorizedIfNeeded()
        return userProfile
    }

    func listAll(accessToken: String) async throws -> [DriveFile] {
        try consumeUnauthorizedIfNeeded()
        if let err = failNextListError {
            failNextListError = nil
            throw err
        }
        if holdNextList {
            holdNextList = false
            listHoldActive = true
            listStartedContinuation?.resume()
            listStartedContinuation = nil
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        self.listHoldActive = false
                        cont.resume(throwing: CancellationError())
                        return
                    }
                    self.listReleaseContinuation = cont
                }
            } onCancel: {
                Task { await self.cancelHeldList() }
            }
        }
        return filesByName.values.map(\.file)
    }

    func put(
        accessToken: String,
        name: String,
        data: Data,
        properties: [String: String],
        existingId: String?
    ) async throws -> DriveFile {
        try consumeUnauthorizedIfNeeded()
        if let err = failNextPutError {
            failNextPutError = nil
            throw err
        }
        if holdFirstPut {
            holdFirstPut = false
            putHoldActive = true
            putStartedContinuation?.resume()
            putStartedContinuation = nil
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                let stream = AsyncStream<Void> { continuation in
                    self.putGate = continuation
                }
                Task {
                    for await _ in stream { break }
                    cont.resume()
                }
            }
            putHoldActive = false
        }
        putCallCount += 1
        let id =
            existingId
            ?? {
                let v = "file-\(nextId)"
                nextId += 1
                return v
            }()
        let file = DriveFile(
            id: id,
            name: name,
            md5: "md5-\(data.count)-\(data.hashValue)",
            modifiedAt: "2026-08-01T00:00:00Z",
            sizeBytes: Int64(data.count),
            properties: properties
        )
        filesByName[name] = StoredFile(file: file, data: data)
        return file
    }

    func download(
        accessToken: String,
        id: String,
        expectedBytes: Int64,
        onProgress: (@Sendable (Int64, Int64) -> Void)?
    ) async throws -> Data {
        try consumeUnauthorizedIfNeeded()
        if let err = failNextDownloadError {
            failNextDownloadError = nil
            throw err
        }
        downloadCallCount += 1
        guard let match = filesByName.values.first(where: { $0.file.id == id }) else {
            throw DriveAPIError.httpError(code: 404, message: "Not found")
        }
        onProgress?(Int64(match.data.count), Int64(match.data.count))
        return match.data
    }

    func delete(accessToken: String, id: String) async throws {
        try consumeUnauthorizedIfNeeded()
        deletedIds.append(id)
        if let key = filesByName.first(where: { $0.value.file.id == id })?.key {
            filesByName.removeValue(forKey: key)
        }
    }
}

private final class MockDriveAuthProvider: DriveAuthProviding, @unchecked Sendable {
    private let lock = NSLock()
    var isAvailable: Bool
    private var outcomes: [DriveAuthOutcome]
    private var nextAuthorizeError: Error?
    private(set) var clearedTokens: [String] = []
    private(set) var revokedAccounts: [String] = []
    private(set) var authorizeHints: [String?] = []

    init(isAvailable: Bool = true, outcomes: [DriveAuthOutcome] = [.granted(accessToken: "tok-1")]) {
        self.isAvailable = isAvailable
        self.outcomes = outcomes
    }

    func setOutcomes(_ newOutcomes: [DriveAuthOutcome]) {
        lock.withLock { outcomes = newOutcomes }
    }

    func setNextAuthorizeError(_ error: Error?) {
        lock.withLock { nextAuthorizeError = error }
    }

    func authorize(accountHint: String?) async throws -> DriveAuthOutcome {
        try lock.withLock {
            authorizeHints.append(accountHint)
            if let err = nextAuthorizeError {
                nextAuthorizeError = nil
                throw err
            }
            guard !outcomes.isEmpty else { return .needsConsent }
            if outcomes.count == 1 { return outcomes[0] }
            return outcomes.removeFirst()
        }
    }

    func clearToken(_ token: String) async {
        lock.withLock { clearedTokens.append(token) }
    }

    func revoke(account: String) async {
        lock.withLock { revokedAccounts.append(account) }
    }
}

private final class DriveStubURLProtocol: URLProtocol {
    struct Response {
        var status: Int
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body: Data
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: ((URLRequest) throws -> Response)?
    nonisolated(unsafe) private static var capturedRequests: [URLRequest] = []

    static func install(_ handler: @escaping (URLRequest) throws -> Response) {
        lock.withLock {
            self.handler = handler
            self.capturedRequests = []
        }
    }

    static func requests() -> [URLRequest] {
        lock.withLock { capturedRequests }
    }

    static func reset() {
        lock.withLock {
            handler = nil
            capturedRequests = []
        }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let currentHandler = Self.lock.withLock { () -> ((URLRequest) throws -> Response)? in
            Self.capturedRequests.append(request)
            return Self.handler
        }
        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.unknown))
            return
        }
        do {
            let reply = try currentHandler(request)
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: reply.status,
                httpVersion: "HTTP/1.1",
                headerFields: reply.headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: reply.body)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - Tests

final class DriveBackupTests: XCTestCase {
    override func tearDown() {
        DriveStubURLProtocol.reset()
        super.tearDown()
    }

    private func makeStubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DriveStubURLProtocol.self]
        return URLSession(configuration: config)
    }

    @MainActor
    private func makeHarness(
        api: MockDriveAPIClient = MockDriveAPIClient(),
        auth: MockDriveAuthProvider = MockDriveAuthProvider(),
        now: Date = Date(timeIntervalSince1970: 1_750_000_000)
    ) throws -> (
        coordinator: DriveBackupCoordinator,
        stats: ReplayListeningStats,
        appSettings: AppSettings,
        driveDefaults: UserDefaults,
        api: MockDriveAPIClient,
        auth: MockDriveAuthProvider,
        clockBox: MutableDateBox
    ) {
        let dir = try makeTemporaryDirectory()
        let stats = ReplayListeningStats(store: JSONFileStore(directory: dir), calendar: replayUTCCalendar())
        let appDefaults = makeEphemeralDefaults()
        let driveDefaults = makeEphemeralDefaults()
        let appSettings = AppSettings(defaults: appDefaults, credentials: InMemoryCredentialStore())
        let clockBox = MutableDateBox(now)
        let coordinator = DriveBackupCoordinator(
            api: api,
            auth: auth,
            defaults: driveDefaults,
            stats: stats,
            appSettings: appSettings,
            clock: { clockBox.date },
            deviceNameProvider: { "iPhone 16 Pro" },
            versionName: "1.6"
        )
        return (coordinator, stats, appSettings, driveDefaults, api, auth, clockBox)
    }

    // MARK: - Gzip

    @MainActor func testBrokenMonthAbortsBeforeAnyDriveMutation() async throws {
        let h = try makeHarness()
        try h.stats.importAll([ReplayStoredBucket(month: "2026-07"), ReplayStoredBucket(month: "2026-08")])
        try await h.coordinator.completeSignIn(accessToken: "tok")
        let db = try XCTUnwrap(h.stats.openDatabase())
        let puts = await h.api.putCallCount
        let before = await h.api.filesByName.mapValues(\.data)
        try db.execute("UPDATE replay_months SET payload = X'00' WHERE month_key = '2026-07'")
        if case .failed = await h.coordinator.syncNow() {} else { XCTFail("Expected incomplete snapshot") }
        let after = await h.api.filesByName.mapValues(\.data)
        let total = await h.api.putCallCount
        XCTAssertEqual(total, puts)
        XCTAssertTrue(before == after)
    }

    func testGzipRoundTripAndCorruptRejection() throws {
        let original = Data(String(repeating: "BitChord replay listening data 2026-08\n", count: 50).utf8)
        let compressed = try DriveGzip.compress(original)
        XCTAssertLessThan(compressed.count, original.count)
        XCTAssertEqual(compressed.prefix(2), Data([0x1f, 0x8b]))
        XCTAssertEqual(try DriveGzip.decompress(compressed), original)

        // Empty payload round-trips cleanly.
        let emptyCompressed = try DriveGzip.compress(Data())
        XCTAssertEqual(try DriveGzip.decompress(emptyCompressed), Data())

        // Corrupt / truncated payloads must throw corruptArchive.
        XCTAssertThrowsError(try DriveGzip.decompress(Data())) { err in
            XCTAssertEqual(err as? DriveAPIError, .corruptArchive)
        }
        XCTAssertThrowsError(try DriveGzip.decompress(Data("not-gzip".utf8))) { err in
            XCTAssertEqual(err as? DriveAPIError, .corruptArchive)
        }
        let truncated = compressed.prefix(max(1, compressed.count / 2))
        XCTAssertThrowsError(try DriveGzip.decompress(Data(truncated))) { err in
            XCTAssertEqual(err as? DriveAPIError, .corruptArchive)
        }
    }

    // MARK: - GoogleDriveOAuthConfiguration

    func testOAuthConfigurationRejectsUnexpandedPlaceholdersAndBuildsPKCE() throws {
        let unconfigured = GoogleDriveOAuthConfiguration(
            clientId: "$(GOOGLE_DRIVE_CLIENT_ID)",
            redirectURI: "$(GOOGLE_DRIVE_REDIRECT_URI)"
        )
        XCTAssertFalse(unconfigured.isConfigured)
        XCTAssertNil(unconfigured.authorizeURL(codeChallenge: "c", state: "s"))

        let configured = GoogleDriveOAuthConfiguration(
            clientId: "12345-abc.apps.googleusercontent.com",
            redirectURI: ""
        )
        XCTAssertTrue(configured.isConfigured)
        XCTAssertEqual(configured.redirectURI, GoogleDriveOAuthConfiguration.defaultRedirectURI)
        XCTAssertEqual(configured.redirectCallbackScheme, "bitchord")

        let pkce = GoogleDriveOAuthConfiguration.generatePKCE()
        XCTAssertGreaterThanOrEqual(pkce.verifier.count, 43)
        XCTAssertFalse(pkce.challenge.contains("+"))
        XCTAssertFalse(pkce.challenge.contains("/"))
        XCTAssertFalse(pkce.challenge.contains("="))

        let url = try XCTUnwrap(
            configured.authorizeURL(codeChallenge: pkce.challenge, state: "state-123", loginHint: "u@example.com")
        )
        let items = Dictionary(
            uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .compactMap { item in item.value.map { (item.name, $0) } }
        )
        XCTAssertEqual(items["scope"], GoogleDriveOAuthConfiguration.appDataScope)
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["state"], "state-123")
        XCTAssertEqual(items["login_hint"], "u@example.com")

        // Callback parsing: valid, state mismatch, access_denied.
        let validCallback = URL(string: "bitchord://google-drive-callback?code=abc&state=state-123")!
        XCTAssertEqual(
            try GoogleDriveOAuthConfiguration.parseCallbackURL(validCallback, expectedState: "state-123"),
            "abc"
        )
        let badState = URL(string: "bitchord://google-drive-callback?code=abc&state=wrong")!
        XCTAssertThrowsError(try GoogleDriveOAuthConfiguration.parseCallbackURL(badState, expectedState: "state-123"))
        let denied = URL(string: "bitchord://google-drive-callback?error=access_denied")!
        XCTAssertThrowsError(try GoogleDriveOAuthConfiguration.parseCallbackURL(denied, expectedState: "state-123")) {
            XCTAssertEqual($0 as? GoogleDriveOAuthError, .oauthCancelled)
        }
    }

    func testOAuthExchangeRefreshAndRevokeOverURLSession() async throws {
        let config = GoogleDriveOAuthConfiguration(
            clientId: "12345-abc.apps.googleusercontent.com",
            redirectURI: "bitchord://google-drive-callback"
        )
        let session = makeStubSession()
        let fixedNow = Date(timeIntervalSince1970: 1_750_000_000)

        DriveStubURLProtocol.install { request in
            if request.url?.path.contains("revoke") == true {
                return .init(status: 200, body: Data())
            }
            return .init(
                status: 200,
                body: Data(#"{"access_token":"acc-1","refresh_token":"ref-1","expires_in":3600}"#.utf8)
            )
        }

        let cred = try await config.exchangeCode("auth-code", codeVerifier: "verifier", session: session, now: fixedNow)
        XCTAssertEqual(cred.accessToken, "acc-1")
        XCTAssertEqual(cred.refreshToken, "ref-1")
        XCTAssertFalse(cred.isExpired(at: fixedNow.addingTimeInterval(100)))
        XCTAssertTrue(cred.isExpired(at: fixedNow.addingTimeInterval(3550)))

        // Round-trip Keychain storage encoding.
        let encoded = cred.encodedStorageValue()
        let decoded = try XCTUnwrap(GoogleDriveCredential(rawStorageValue: encoded))
        XCTAssertEqual(decoded.accessToken, "acc-1")
        XCTAssertEqual(decoded.refreshToken, "ref-1")

        // Refresh preserves existing refresh token if Google omits it.
        DriveStubURLProtocol.install { _ in
            .init(status: 200, body: Data(#"{"access_token":"acc-2","expires_in":3600}"#.utf8))
        }
        let refreshed = try await config.refreshCredential("ref-1", session: session, now: fixedNow)
        XCTAssertEqual(refreshed.accessToken, "acc-2")
        XCTAssertEqual(refreshed.refreshToken, "ref-1")

        await config.revokeToken("ref-1", session: session)
        XCTAssertTrue(
            DriveStubURLProtocol.requests().contains {
                $0.url?.absoluteString.contains("oauth2.googleapis.com/revoke") == true
            })
    }

    // MARK: - GoogleDriveAPIClient

    func testGoogleDriveAPIClientPaginatesUploadsDownloadsDeletesAndMapsErrors() async throws {
        let session = makeStubSession()
        let client = GoogleDriveAPIClient(session: session)

        // 1. Profile
        DriveStubURLProtocol.install { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer tok-live")
            return .init(
                status: 200,
                body: Data(#"{"user":{"emailAddress":"me@example.com","displayName":"Me"}}"#.utf8)
            )
        }
        let profile = try await client.profile(accessToken: "tok-live")
        XCTAssertEqual(profile, DriveUserProfile(email: "me@example.com", name: "Me"))

        // 2. Paginated listAll
        var listCalls = 0
        DriveStubURLProtocol.install { _ in
            listCalls += 1
            if listCalls == 1 {
                return .init(
                    status: 200,
                    body: Data(
                        #"{"files":[{"id":"f1","name":"device-a.json.gz","md5Checksum":"m1","modifiedTime":"2026-08-01T00:00:00Z","size":"120"}],"nextPageToken":"p2"}"#
                            .utf8
                    )
                )
            }
            return .init(
                status: 200,
                body: Data(
                    #"{"files":[{"id":"f2","name":"replay-a-2026-08.json.gz","md5Checksum":"m2","modifiedTime":"2026-08-01T00:00:01.250Z","size":"250"}]}"#
                        .utf8
                )
            )
        }
        let listed = try await client.listAll(accessToken: "tok-live")
        XCTAssertEqual(listed.map(\.id), ["f1", "f2"])
        XCTAssertEqual(listed[0].sizeBytes, 120)
        XCTAssertGreaterThan(listed[1].modifiedAt, listed[0].modifiedAt)

        // 3. Multipart put (POST for new, PATCH for existing)
        DriveStubURLProtocol.install { request in
            XCTAssertTrue(request.value(forHTTPHeaderField: "Content-Type")?.contains("multipart/related") == true)
            return .init(
                status: 200,
                body: Data(#"{"id":"f-new","name":"device-x.json.gz","md5Checksum":"m3","size":"42"}"#.utf8)
            )
        }
        let created = try await client.put(
            accessToken: "tok-live",
            name: "device-x.json.gz",
            data: Data([1, 2, 3]),
            properties: ["kind": "manifest"],
            existingId: nil
        )
        XCTAssertEqual(created.id, "f-new")
        XCTAssertEqual(DriveStubURLProtocol.requests().last?.httpMethod, "POST")

        _ = try await client.put(
            accessToken: "tok-live",
            name: "device-x.json.gz",
            data: Data([4, 5, 6]),
            properties: [:],
            existingId: "f-new"
        )
        XCTAssertEqual(DriveStubURLProtocol.requests().last?.httpMethod, "PATCH")

        // 4. Download & Delete (including 404 idempotent delete)
        DriveStubURLProtocol.install { _ in .init(status: 200, body: Data([9, 8, 7])) }
        let downloaded = try await client.download(accessToken: "tok-live", id: "f-new")
        XCTAssertEqual(downloaded, Data([9, 8, 7]))

        DriveStubURLProtocol.install { _ in .init(status: 404, body: Data()) }
        try await client.delete(accessToken: "tok-live", id: "already-gone")

        // 5. Error mapping: 401 -> unauthorized, 503 -> retryable networkError, 403 -> non-retryable httpError
        DriveStubURLProtocol.install { _ in .init(status: 401, body: Data("expired".utf8)) }
        do {
            _ = try await client.profile(accessToken: "bad")
            XCTFail("Expected unauthorized")
        } catch let err as DriveAPIError {
            XCTAssertEqual(err, .unauthorized)
            XCTAssertFalse(err.isRetryable)
        }

        DriveStubURLProtocol.install { _ in .init(status: 503, body: Data("busy".utf8)) }
        do {
            _ = try await client.listAll(accessToken: "tok")
            XCTFail("Expected networkError")
        } catch let err as DriveAPIError {
            XCTAssertTrue(err.isRetryable)
        }

        DriveStubURLProtocol.install { _ in .init(status: 403, body: Data("quota".utf8)) }
        do {
            _ = try await client.listAll(accessToken: "tok")
            XCTFail("Expected httpError")
        } catch let err as DriveAPIError {
            XCTAssertFalse(err.isRetryable)
        }
    }

    // MARK: - Coordinator: Connect, Auth Retry, Revoked Grant, Unconfigured

    @MainActor
    func testUnconfiguredAuthRefusesSignInCleanly() async throws {
        let auth = MockDriveAuthProvider(isAvailable: false)
        let h = try makeHarness(auth: auth)
        XCTAssertFalse(h.coordinator.isAvailable)
        do {
            _ = try await h.coordinator.beginSignIn()
            XCTFail("Expected oauthNotConfigured")
        } catch let error as GoogleDriveOAuthError {
            XCTAssertEqual(error, .oauthNotConfigured)
        }
        XCTAssertNil(h.coordinator.settings.account)
        // Local manual backup still works completely independently.
        let manual = try ReplayBackup.encode(
            versionName: "1.0",
            exportedAt: "2026-08-14T10:00:00Z",
            settings: h.appSettings.exportPrefs(),
            listening: h.stats.exportAll()
        )
        XCTAssertFalse(manual.isEmpty)
    }

    @MainActor
    func testConnectNoExistingDevicesCreatesIdentityAndRunsInitialSyncExcludingSecrets() async throws {
        let h = try makeHarness()
        h.appSettings.crossfadeSeconds = 7
        h.appSettings.googleDriveToken = "super-secret-drive-token"
        h.appSettings.lastfmSessionKey = "super-secret-lastfm"
        try h.stats.importAll([
            ReplayStoredBucket(
                month: "2026-08",
                tracks: [ReplayTrackEntry(id: "v1", title: "Song", artist: "Artist", ms: 180_000, plays: 2)],
                days: [10: 180_000]
            )
        ])

        let outcome = try await h.coordinator.beginSignIn()
        XCTAssertEqual(outcome, .granted(accessToken: "tok-1"))
        try await h.coordinator.completeSignIn(accessToken: "tok-1")

        XCTAssertEqual(h.coordinator.settings.account, "listener@example.com")
        XCTAssertEqual(h.coordinator.settings.accountName, "Listener")
        XCTAssertFalse(h.coordinator.settings.needsDevice)
        XCTAssertEqual(h.coordinator.settings.frequency, .daily)
        XCTAssertGreaterThan(h.coordinator.settings.lastSyncAt, 0)

        // Verify uploaded manifest & month file in appDataFolder.
        let deviceId = try XCTUnwrap(h.coordinator.settings.identity.deviceId)
        let manifestGz = await h.api.storedData(named: DriveBackupWire.manifestFileName(deviceId: deviceId))
        let monthGz = await h.api.storedData(
            named: DriveBackupWire.monthFileName(deviceId: deviceId, month: "2026-08")
        )
        XCTAssertNotNil(manifestGz)
        XCTAssertNotNil(monthGz)

        let manifestJSON = try DriveGzip.decompress(try XCTUnwrap(manifestGz))
        let manifestText = String(decoding: manifestJSON, as: UTF8.self)
        XCTAssertFalse(manifestText.contains("super-secret-drive-token"))
        XCTAssertFalse(manifestText.contains("google_drive_token"))
        XCTAssertFalse(manifestText.contains("super-secret-lastfm"))

        let manifest = try JSONDecoder().decode(DeviceManifest.self, from: manifestJSON)
        XCTAssertEqual(manifest.deviceId, deviceId)
        XCTAssertEqual(manifest.settings["crossfade_seconds"], .int(7))
        XCTAssertEqual(manifest.months.count, 1)
    }

    @MainActor
    func testConnectWithExistingRemoteDevicePromptsDeviceSelectionUntilChosen() async throws {
        let h = try makeHarness()
        try h.stats.importAll([ReplayStoredBucket(month: "2026-08", days: [1: 20_000])])
        let remoteManifest = DeviceManifest(
            deviceId: "pixel-9",
            name: "Pixel 9",
            ownerInstall: "inst-android",
            updatedAt: 1_749_000_000_000,
            versionName: "1.5",
            months: ["2026-07": "hash1"],
            settings: ["crossfade_seconds": .int(9)]
        )
        try await h.api.seedManifest(remoteManifest)

        try await h.coordinator.completeSignIn(accessToken: "tok-1")
        XCTAssertTrue(h.coordinator.settings.needsDevice)
        if case .loaded(let list) = h.coordinator.devices {
            XCTAssertEqual(list.map(\.deviceId), ["pixel-9"])
        } else {
            XCTFail("Expected loaded devices")
        }

        // Choosing "Set up as a new device" clears needsDevice and syncs.
        let syncOutcome = await h.coordinator.chooseNewDevice(syncImmediately: true)
        XCTAssertEqual(syncOutcome, .done(uploaded: 1, downloaded: 0))
        XCTAssertFalse(h.coordinator.settings.needsDevice)
        let newDeviceId = try XCTUnwrap(h.coordinator.settings.identity.deviceId)
        XCTAssertFalse(newDeviceId.isEmpty)
        XCTAssertNotEqual(newDeviceId, "pixel-9")
    }

    @MainActor
    func testUnauthorizedClearsTokenAndRetriesOnce() async throws {
        let auth = MockDriveAuthProvider(outcomes: [.granted(accessToken: "init-tok")])
        let h = try makeHarness(auth: auth)
        try await h.coordinator.completeSignIn(accessToken: "init-tok")
        try h.stats.importAll([ReplayStoredBucket(month: "2026-08", days: [1: 10_000])])

        auth.setOutcomes([
            .granted(accessToken: "stale-tok"),
            .granted(accessToken: "fresh-tok")
        ])
        await h.api.setFailUnauthorizedCount(1)
        let outcome = await h.coordinator.syncNow()
        XCTAssertEqual(outcome, .done(uploaded: 1, downloaded: 0))
        XCTAssertEqual(auth.clearedTokens, ["stale-tok"])
        XCTAssertFalse(h.coordinator.settings.needsSignIn)
    }

    @MainActor
    func testRevokedGrantSetsNeedsSignInWithoutMutatingLocalData() async throws {
        let auth = MockDriveAuthProvider(outcomes: [.granted(accessToken: "tok-initial")])
        let h = try makeHarness(auth: auth)
        try await h.coordinator.completeSignIn(accessToken: "tok-initial")

        h.appSettings.crossfadeSeconds = 8
        try h.stats.importAll([ReplayStoredBucket(month: "2026-08", days: [1: 10_000])])
        auth.setOutcomes([.needsConsent])

        let outcome = await h.coordinator.syncNow()
        XCTAssertEqual(outcome, .needsSignIn)
        XCTAssertTrue(h.coordinator.settings.needsSignIn)
        XCTAssertEqual(h.appSettings.crossfadeSeconds, 8)
        XCTAssertEqual(try h.stats.exportAll().map(\.month), ["2026-08"])
    }

    // MARK: - Restore, Cancel, Corrupt Archive, Rollback & Drive Defaults Isolation

    @MainActor
    func testRestoreRequiresConfirmationAndRefusesCorruptArchiveWithoutMutatingLocalState() async throws {
        let h = try makeHarness()
        try await h.coordinator.completeSignIn(accessToken: "tok-1")
        h.appSettings.crossfadeSeconds = 4
        try h.stats.importAll([
            ReplayStoredBucket(
                month: "2026-08",
                tracks: [ReplayTrackEntry(id: "local", title: "Local", artist: "Artist", ms: 50_000, plays: 1)],
                days: [1: 50_000]
            )
        ])

        let remoteManifest = DeviceManifest(
            deviceId: "other-phone",
            name: "Other Phone",
            ownerInstall: "inst-other",
            updatedAt: 1_750_000_000_000,
            versionName: "1.6",
            months: ["2026-07": "abc"],
            settings: ["crossfade_seconds": .int(10)]
        )
        let remoteDevice = RemoteDevice(
            deviceId: "other-phone",
            name: "Other Phone",
            updatedAt: 1_750_000_000_000,
            months: 1,
            sizeBytes: 100,
            manifest: remoteManifest
        )
        // Seed valid manifest + CORRUPT gzip month payload.
        try await h.api.seedManifest(remoteManifest)
        await h.api.seedMonth(deviceId: "other-phone", month: "2026-07", data: Data("corrupt-not-gzip".utf8))

        // 1. Unconfirmed restore is refused before downloading anything.
        let cancelled = await h.coordinator.restore(as: remoteDevice, confirmed: false)
        XCTAssertNil(cancelled)
        XCTAssertEqual(h.appSettings.crossfadeSeconds, 4)
        XCTAssertEqual(try h.stats.exportAll().map(\.month), ["2026-08"])

        // 2. Confirmed restore of corrupt month fails cleanly and leaves local state intact.
        let failed = await h.coordinator.restore(as: remoteDevice, confirmed: true)
        if case .failed(_, let restoring) = failed {
            XCTAssertTrue(restoring)
        } else {
            XCTFail("Expected restore failure for corrupt gzip archive, got \(String(describing: failed))")
        }
        XCTAssertEqual(h.appSettings.crossfadeSeconds, 4)
        XCTAssertEqual(try h.stats.exportAll().map(\.month), ["2026-08"])
        XCTAssertEqual(try h.stats.exportAll().first?.tracks.first?.id, "local")
    }

    @MainActor
    func testConfirmedRestoreAppliesStatsAndSettingsWhilePreservingDrivePreferencesAndKeychain() async throws {
        let h = try makeHarness()
        try await h.coordinator.completeSignIn(accessToken: "tok-1")
        h.coordinator.setFrequency(.weekly)
        h.coordinator.setOverCellular(true)
        h.appSettings.googleDriveToken = "keep-me-in-keychain"
        h.appSettings.crossfadeSeconds = 2

        let remoteBucket = ReplayStoredBucket(
            month: "2026-07",
            tracks: [ReplayTrackEntry(id: "r1", title: "Restored Track", artist: "Artist", ms: 200_000, plays: 4)],
            days: [3: 200_000]
        )
        let remoteManifest = DeviceManifest(
            deviceId: "old-iphone",
            name: "Old iPhone",
            ownerInstall: "inst-old",
            updatedAt: 1_749_500_000_000,
            versionName: "1.5",
            months: ["2026-07": try DriveBackupWire.encodeBucket(remoteBucket).hash],
            settings: ["crossfade_seconds": .int(9), "theme_mode": .string("LIGHT")]
        )
        try await h.api.seedManifest(remoteManifest)
        await h.api.seedMonth(
            deviceId: "old-iphone",
            month: "2026-07",
            data: try DriveBackupWire.encodeBucket(remoteBucket).compressed
        )
        let target = RemoteDevice(
            deviceId: "old-iphone",
            name: "Old iPhone",
            updatedAt: remoteManifest.updatedAt,
            months: 1,
            sizeBytes: 256,
            manifest: remoteManifest
        )

        let outcome = await h.coordinator.restore(as: target, confirmed: true)
        if case .restored(let summary, let deviceName) = outcome {
            XCTAssertEqual(summary.months, 1)
            XCTAssertEqual(deviceName, "Old iPhone")
        } else {
            XCTFail("Expected restored outcome, got \(String(describing: outcome))")
        }
        XCTAssertEqual(h.appSettings.crossfadeSeconds, 9)
        XCTAssertEqual(h.appSettings.themeMode, .light)
        XCTAssertEqual(try h.stats.exportAll().map(\.month), ["2026-07"])

        // Dedicated UserDefaults + Keychain isolation: Drive sign-in, schedule, cellular toggle,
        // and Keychain token survive wholesale AppSettings restore!
        XCTAssertEqual(h.coordinator.settings.account, "listener@example.com")
        XCTAssertEqual(h.coordinator.settings.frequency, .weekly)
        XCTAssertTrue(h.coordinator.settings.overCellular)
        XCTAssertEqual(h.coordinator.settings.identity.deviceId, "old-iphone")
        XCTAssertEqual(h.coordinator.settings.identity.deviceName, "Old iPhone")
        XCTAssertEqual(h.appSettings.googleDriveToken, "keep-me-in-keychain")
    }

    // MARK: - Scheduling, Cellular, Rename, Progress, Mutual Exclusion, Remove & Disconnect

    @MainActor
    func testFrequencyScheduleCellularRuleAndForegroundCatchUp() async throws {
        let h = try makeHarness(now: Date(timeIntervalSince1970: 1_750_000_000))
        try await h.coordinator.completeSignIn(accessToken: "tok-1")

        // Daily (24h) -> due at half-period (12h).
        h.coordinator.setFrequency(.daily)
        XCTAssertFalse(h.coordinator.scheduledRunDue())
        h.clockBox.date = h.clockBox.date.addingTimeInterval(11 * 3_600)
        XCTAssertFalse(h.coordinator.scheduledRunDue())
        h.clockBox.date = h.clockBox.date.addingTimeInterval(2 * 3_600) // +13h total
        XCTAssertTrue(h.coordinator.scheduledRunDue())

        // Cellular rule: blocked when metered and overCellular == false; allowed when overCellular == true.
        h.coordinator.setOverCellular(false)
        XCTAssertFalse(h.coordinator.shouldRunInBackground(isMetered: true))
        XCTAssertTrue(h.coordinator.shouldRunInBackground(isMetered: false))
        h.coordinator.setOverCellular(true)
        XCTAssertTrue(h.coordinator.shouldRunInBackground(isMetered: true))

        // Foreground catch-up is due at 12h since lastPullAt.
        XCTAssertTrue(h.coordinator.foregroundCatchUpDue())

        // Off disables background scheduling.
        h.coordinator.setFrequency(.off)
        XCTAssertFalse(h.coordinator.scheduledRunDue())
        XCTAssertFalse(h.coordinator.shouldRunInBackground(isMetered: false))
        XCTAssertNil(h.coordinator.nextScheduledDate())
    }

    @MainActor
    func testRenameTrimsAndCapsAtSixtyCharacters() async throws {
        let h = try makeHarness()
        try await h.coordinator.completeSignIn(accessToken: "tok-1")

        let longName = "   " + String(repeating: "A", count: 80) + "   "
        h.coordinator.rename(longName)
        XCTAssertEqual(h.coordinator.settings.identity.deviceName.count, 60)

        // Blank rename is ignored so the existing name stays intact.
        h.coordinator.rename("   \n\t  ")
        XCTAssertEqual(h.coordinator.settings.identity.deviceName, String(repeating: "A", count: 60))
    }

    @MainActor
    func testProgressCallbacksAndMutualExclusion() async throws {
        let h = try makeHarness()
        try await h.coordinator.completeSignIn(accessToken: "tok-1")
        try h.stats.importAll([ReplayStoredBucket(month: "2026-08", days: [1: 10_000])])

        await h.api.setHoldFirstPut(true)
        let firstTask = Task { await h.coordinator.syncNow() }

        // Wait until the first run enters .running.
        let enteredRunning = await eventuallyOnMain(timeout: .seconds(1)) { h.coordinator.progress != .idle }
        XCTAssertTrue(enteredRunning)
        XCTAssertNotEqual(h.coordinator.progress, .idle)

        // A concurrent sync must immediately return .busy without overlapping.
        let secondOutcome = await h.coordinator.syncNow()
        XCTAssertEqual(secondOutcome, .busy)

        await h.api.releaseHeldPut()
        let firstOutcome = await firstTask.value
        XCTAssertEqual(firstOutcome, .done(uploaded: 1, downloaded: 0))
        XCTAssertEqual(h.coordinator.progress, .idle)
    }

    @MainActor
    func testDisconnectPreservesDriveFilesAndRevokesToken() async throws {
        let h = try makeHarness()
        try h.stats.importAll([ReplayStoredBucket(month: "2026-08", days: [1: 10_000])])
        try await h.coordinator.completeSignIn(accessToken: "tok-1")

        let filesBefore = await h.api.allFiles()
        XCTAssertFalse(filesBefore.isEmpty)

        await h.coordinator.disconnect()
        XCTAssertNil(h.coordinator.settings.account)
        XCTAssertFalse(h.coordinator.settings.needsSignIn)
        XCTAssertEqual(h.coordinator.devices, .unknown)
        XCTAssertEqual(h.auth.revokedAccounts, ["listener@example.com"])

        // Drive files MUST remain untouched on disconnect.
        let filesAfter = await h.api.allFiles()
        XCTAssertEqual(filesAfter.count, filesBefore.count)
    }

    @MainActor
    func testRemoveOwnDeviceDisablesAutoSyncWhileKeepingLocalReplayAndRemoveOtherKeepsSchedule() async throws {
        let h = try makeHarness()
        try h.stats.importAll([ReplayStoredBucket(month: "2026-08", days: [1: 10_000])])
        try await h.coordinator.completeSignIn(accessToken: "tok-1")
        h.coordinator.setFrequency(.weekly)

        // Seed another device on Drive.
        let otherManifest = DeviceManifest(
            deviceId: "ipad-air",
            name: "iPad Air",
            ownerInstall: "inst-ipad",
            updatedAt: 1_750_000_000_000,
            versionName: "1.6",
            months: ["2026-07": "h1"],
            settings: [:]
        )
        try await h.api.seedManifest(otherManifest)
        await h.api.seedMonth(
            deviceId: "ipad-air",
            month: "2026-07",
            data: try DriveGzip.compress(Data("{}".utf8))
        )

        let otherDevice = RemoteDevice(
            deviceId: "ipad-air",
            name: "iPad Air",
            updatedAt: otherManifest.updatedAt,
            months: 1,
            sizeBytes: 10,
            manifest: otherManifest
        )
        await h.coordinator.remove(device: otherDevice)
        XCTAssertEqual(h.coordinator.settings.frequency, .weekly)
        let ipadManifestAfter = await h.api.storedData(named: DriveBackupWire.manifestFileName(deviceId: "ipad-air"))
        let ipadMonthAfter = await h.api.storedData(
            named: DriveBackupWire.monthFileName(deviceId: "ipad-air", month: "2026-07")
        )
        XCTAssertNil(ipadManifestAfter)
        XCTAssertNil(ipadMonthAfter)

        // Now remove THIS device -> turns frequency off, clears lastSyncAt, preserves local Replay!
        let ownId = try XCTUnwrap(h.coordinator.settings.identity.deviceId)
        let ownManifest = DeviceManifest(
            deviceId: ownId,
            name: h.coordinator.settings.identity.deviceName,
            ownerInstall: h.coordinator.settings.identity.installId,
            updatedAt: h.coordinator.settings.lastSyncAt,
            versionName: "1.6",
            months: ["2026-08": "h"],
            settings: [:]
        )
        let ownDevice = RemoteDevice(
            deviceId: ownId,
            name: ownManifest.name,
            updatedAt: ownManifest.updatedAt,
            months: 1,
            sizeBytes: 10,
            manifest: ownManifest
        )
        await h.coordinator.remove(device: ownDevice)
        XCTAssertEqual(h.coordinator.settings.frequency, .off)
        XCTAssertEqual(h.coordinator.settings.lastSyncAt, 0)
        XCTAssertEqual(try h.stats.exportAll().map(\.month), ["2026-08"])
        let ownManifestAfter = await h.api.storedData(named: DriveBackupWire.manifestFileName(deviceId: ownId))
        XCTAssertNil(ownManifestAfter)
    }

    // MARK: - Error Classification & Device Listing Safety

    func testOAuthRefreshMaps5xxAnd429ToNetworkErrorAnd4xxToOAuthFailed() async throws {
        let config = GoogleDriveOAuthConfiguration(
            clientId: "12345-abc.apps.googleusercontent.com",
            redirectURI: "bitchord://google-drive-callback"
        )
        let session = makeStubSession()

        for transientStatus in [429, 500, 502, 503, 504] {
            DriveStubURLProtocol.install { _ in
                .init(status: transientStatus, body: Data("temporarily unavailable".utf8))
            }
            do {
                _ = try await config.refreshCredential("ref-1", session: session)
                XCTFail("Expected networkError for HTTP \(transientStatus)")
            } catch let error as GoogleDriveOAuthError {
                XCTAssertEqual(error, .networkError("HTTP \(transientStatus)"))
            }
        }

        DriveStubURLProtocol.install { _ in
            .init(
                status: 400,
                body: Data(#"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#.utf8)
            )
        }
        do {
            _ = try await config.refreshCredential("ref-1", session: session)
            XCTFail("Expected oauthFailed for 400 invalid_grant")
        } catch let error as GoogleDriveOAuthError {
            XCTAssertEqual(error, .oauthFailed("Token has been expired or revoked."))
        }
    }

    @MainActor
    func testRunSyncTreatsOAuthNetworkErrorAsRetryable() async throws {
        let auth = MockDriveAuthProvider(outcomes: [.granted(accessToken: "tok-initial")])
        let h = try makeHarness(auth: auth)
        try await h.coordinator.completeSignIn(accessToken: "tok-initial")

        auth.setNextAuthorizeError(GoogleDriveOAuthError.networkError("HTTP 503"))
        let outcome = await h.coordinator.runSync(push: true)
        if case .failed(_, let retryable) = outcome {
            XCTAssertTrue(retryable)
        } else {
            XCTFail("Expected retryable failure for OAuth 503, got \(outcome)")
        }
        XCTAssertFalse(h.coordinator.settings.needsSignIn)
    }

    @MainActor
    func testCompleteSignInAndRefreshDevicesPropagateDownloadErrorsInsteadOfAutoCreatingDevice() async throws {
        let auth = MockDriveAuthProvider(outcomes: [.granted(accessToken: "tok-1")])
        let h = try makeHarness(auth: auth)
        let remoteManifest = DeviceManifest(
            deviceId: "pixel-9",
            name: "Pixel 9",
            ownerInstall: "inst-android",
            updatedAt: 1_749_000_000_000,
            versionName: "1.6",
            months: ["2026-07": "hash1"],
            settings: [:]
        )
        try await h.api.seedManifest(remoteManifest)

        // 1. Transient download failure during completeSignIn must surface .failed and NOT auto-create a device.
        await h.api.setFailNextDownloadError(DriveAPIError.networkError("offline"))
        try await h.coordinator.completeSignIn(accessToken: "tok-1")
        XCTAssertTrue(h.coordinator.settings.needsDevice)
        if case .failed = h.coordinator.devices {
            // Expected: network error propagated instead of pretending Drive is empty.
        } else {
            XCTFail("Expected .failed devices state, got \(h.coordinator.devices)")
        }
        let putCountAfterFailure = await h.api.putCallCount
        XCTAssertEqual(putCountAfterFailure, 0)

        // 2. A 401 during manifest download propagates to withToken, clears stale token, and retries once.
        auth.setOutcomes([
            .granted(accessToken: "stale-tok"),
            .granted(accessToken: "fresh-tok")
        ])
        await h.api.setFailNextDownloadError(DriveAPIError.unauthorized)
        await h.coordinator.refreshDevices()
        XCTAssertEqual(auth.clearedTokens, ["stale-tok"])
        if case .loaded(let list) = h.coordinator.devices {
            XCTAssertEqual(list.map(\.deviceId), ["pixel-9"])
        } else {
            XCTFail("Expected .loaded devices after 401 retry, got \(h.coordinator.devices)")
        }

        // 3. A single corrupt manifest is still skipped without blocking valid devices.
        await h.api.seedFile(
            name: DriveBackupWire.manifestFileName(deviceId: "corrupt-dev"),
            data: Data("not-valid-gzip".utf8),
            properties: [
                DriveBackupWire.propertyKind: DriveBackupWire.kindDevice,
                DriveBackupWire.propertyDeviceId: "corrupt-dev"
            ]
        )
        await h.coordinator.refreshDevices()
        if case .loaded(let list) = h.coordinator.devices {
            XCTAssertEqual(list.map(\.deviceId), ["pixel-9"])
        } else {
            XCTFail("Expected valid device to load while skipping corrupt manifest, got \(h.coordinator.devices)")
        }
    }

    @MainActor
    func testRefreshDevicesCancellationRestoresPriorStateAndDoesNotClobberNewerRefresh() async throws {
        let h = try makeHarness()
        let remoteManifest = DeviceManifest(
            deviceId: "pixel-9",
            name: "Pixel 9",
            ownerInstall: "inst-android",
            updatedAt: 1_749_000_000_000,
            versionName: "1.6",
            months: ["2026-07": "hash1"],
            settings: [:]
        )
        try await h.api.seedManifest(remoteManifest)

        // 1. Cancel refresh from `.unknown` -> restores `.unknown` instead of leaving `.checking`.
        await h.api.setFailNextListError(DriveAPIError.networkError("initial offline"))
        try await h.coordinator.completeSignIn(accessToken: "tok-1")
        // Reset to `.unknown` via a cancelled refresh from `.failed` first, or test `.failed` restoration:
        await h.api.setHoldNextList(true)
        let cancelFromFailed = Task { await h.coordinator.refreshDevices() }
        await h.api.waitForHeldList()
        XCTAssertEqual(h.coordinator.devices, .checking)
        cancelFromFailed.cancel()
        await cancelFromFailed.value
        if case .failed = h.coordinator.devices {
            // Restored prior `.failed` state cleanly.
        } else {
            XCTFail("Expected prior .failed state after cancellation, got \(h.coordinator.devices)")
        }

        // 2. Load valid devices, then cancel a subsequent refresh -> restores `.loaded(...)`.
        await h.coordinator.refreshDevices()
        guard case .loaded(let loaded) = h.coordinator.devices else {
            return XCTFail("Expected loaded devices, got \(h.coordinator.devices)")
        }
        XCTAssertEqual(loaded.map(\.deviceId), ["pixel-9"])

        await h.api.setHoldNextList(true)
        let cancelFromLoaded = Task { await h.coordinator.refreshDevices() }
        await h.api.waitForHeldList()
        XCTAssertEqual(h.coordinator.devices, .checking)
        cancelFromLoaded.cancel()
        await cancelFromLoaded.value
        XCTAssertEqual(h.coordinator.devices, .loaded(loaded))

        // 3. Stale cancelled refresh must not clobber a newer refresh result.
        await h.api.setHoldNextList(true)
        let staleTask = Task { await h.coordinator.refreshDevices() }
        await h.api.waitForHeldList()
        XCTAssertEqual(h.coordinator.devices, .checking)

        let secondManifest = DeviceManifest(
            deviceId: "ipad-air",
            name: "iPad Air",
            ownerInstall: "inst-ipad",
            updatedAt: 1_750_000_000_000,
            versionName: "1.6",
            months: [:],
            settings: [:]
        )
        try await h.api.seedManifest(secondManifest)
        await h.coordinator.refreshDevices()
        if case .loaded(let newer) = h.coordinator.devices {
            XCTAssertEqual(Set(newer.map(\.deviceId)), ["pixel-9", "ipad-air"])
        } else {
            return XCTFail("Expected newer refresh to succeed, got \(h.coordinator.devices)")
        }

        staleTask.cancel()
        await staleTask.value
        if case .loaded(let afterStaleCancel) = h.coordinator.devices {
            XCTAssertEqual(Set(afterStaleCancel.map(\.deviceId)), ["pixel-9", "ipad-air"])
        } else {
            XCTFail("Stale cancelled refresh clobbered newer state: \(h.coordinator.devices)")
        }

        // 4. Cancel refresh when starting from `.unknown` on a fresh signed-in coordinator.
        h.driveDefaults.set("listener@example.com", forKey: "account")
        let freshCoordinator = DriveBackupCoordinator(
            api: h.api,
            auth: h.auth,
            defaults: h.driveDefaults,
            stats: h.stats,
            appSettings: h.appSettings
        )
        XCTAssertEqual(freshCoordinator.devices, .unknown)
        await h.api.setHoldNextList(true)
        let cancelFromUnknown = Task { await freshCoordinator.refreshDevices() }
        await h.api.waitForHeldList()
        XCTAssertEqual(freshCoordinator.devices, .checking)
        cancelFromUnknown.cancel()
        await cancelFromUnknown.value
        XCTAssertEqual(freshCoordinator.devices, .unknown)
    }

    @MainActor
    func testDefaultRestoreRejectsMismatchedBucketMonthAndPreservesLocalStats() async throws {
        let h = try makeHarness()
        let localBucket = ReplayStoredBucket(
            month: "2026-08",
            tracks: [ReplayTrackEntry(id: "local-1", title: "Local", artist: "Artist", ms: 300_000, plays: 3)],
            days: [10: 300_000]
        )
        try h.stats.importAll([localBucket])
        try await h.coordinator.completeSignIn(accessToken: "tok-1")

        let mismatchedBucket = ReplayStoredBucket(
            month: "2026-07",
            tracks: [ReplayTrackEntry(id: "wrong-1", title: "Wrong", artist: "Artist", ms: 600_000, plays: 5)],
            days: [5: 600_000]
        )
        let encodedMismatch = try DriveBackupWire.encodeBucket(mismatchedBucket)
        let remoteManifest = DeviceManifest(
            deviceId: "bad-device",
            name: "Bad Device",
            ownerInstall: "inst-bad",
            updatedAt: 1_750_000_000_000,
            versionName: "1.6",
            months: ["2026-08": encodedMismatch.hash],
            settings: [:]
        )
        try await h.api.seedManifest(remoteManifest)
        await h.api.seedMonth(deviceId: "bad-device", month: "2026-08", data: encodedMismatch.compressed)

        let remoteDevice = RemoteDevice(
            deviceId: "bad-device",
            name: "Bad Device",
            updatedAt: remoteManifest.updatedAt,
            months: 1,
            sizeBytes: Int64(encodedMismatch.compressed.count),
            manifest: remoteManifest
        )
        let result = await h.coordinator.restore(as: remoteDevice, confirmed: true)
        if case .failed(_, let restoring) = result {
            XCTAssertTrue(restoring)
        } else {
            XCTFail("Expected restore failure for mismatched bucket month, got \(String(describing: result))")
        }
        XCTAssertEqual(try h.stats.exportAll().map(\.month), ["2026-08"])
        XCTAssertEqual(try h.stats.exportAll().first?.tracks.map(\.id), ["local-1"])

        // A replacement month uploaded before a manifest interruption has the
        // right key but does not belong to the last committed snapshot.
        let uncommitted = try DriveBackupWire.encodeBucket(ReplayStoredBucket(month: "2026-08"))
        await h.api.seedMonth(deviceId: "bad-device", month: "2026-08", data: uncommitted.compressed)
        if case .failed = await h.coordinator.restore(as: remoteDevice, confirmed: true) {
            XCTAssertEqual(try h.stats.exportAll(), [localBucket])
        } else {
            XCTFail("Expected manifest hash mismatch")
        }
    }

    @MainActor
    func testDisconnectRacingInFlightSyncDoesNotReviveStateAndClearsPeers() async throws {
        let h = try makeHarness()
        try h.stats.importAll([ReplayStoredBucket(month: "2026-08", days: [1: 10_000])])
        try await h.coordinator.completeSignIn(accessToken: "tok-1")

        var peerClears = 0
        h.coordinator.onDisconnectPeersClear = {
            peerClears += 1
        }

        await h.api.setHoldFirstPut(true)
        let syncTask = Task { await h.coordinator.runSync(push: true) }
        await h.api.waitForHeldPut()

        await h.coordinator.disconnect()
        XCTAssertNil(h.coordinator.settings.account)
        XCTAssertEqual(h.coordinator.devices, .unknown)
        XCTAssertEqual(peerClears, 1)

        await h.api.releaseHeldPut()
        let outcome = await syncTask.value
        XCTAssertEqual(outcome, .needsSignIn)
        XCTAssertNil(h.coordinator.settings.account)
        XCTAssertEqual(h.coordinator.settings.lastSyncAt, 0)
        XCTAssertEqual(h.coordinator.settings.lastPullAt, 0)
        XCTAssertEqual(h.coordinator.devices, .unknown)
        XCTAssertNil(h.coordinator.result)
        XCTAssertEqual(peerClears, 2)
    }
}

private final class MutableDateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _date: Date

    init(_ date: Date) {
        _date = date
    }

    var date: Date {
        get { lock.withLock { _date } }
        set { lock.withLock { _date = newValue } }
    }
}
