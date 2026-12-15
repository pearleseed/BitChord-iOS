import BitChordCore
import CryptoKit
import Foundation
import Security

/// Outcome of a Drive authorization attempt.
public enum DriveAuthOutcome: Hashable, Sendable {
    case granted(accessToken: String)
    case needsConsent
}

/// Authorization provider boundary for Google Drive `drive.appdata` access.
public protocol DriveAuthProviding: Sendable {
    var isAvailable: Bool { get }
    func authorize(accountHint: String?) async throws -> DriveAuthOutcome
    func clearToken(_ token: String) async
    func revoke(account: String) async
}

/// Errors raised by Google Drive OAuth PKCE configuration or token exchange.
public enum GoogleDriveOAuthError: Error, Hashable, LocalizedError, Sendable {
    case oauthNotConfigured
    case oauthCancelled
    case oauthFailed(String)
    case networkError(String)
    case unparseableResponse

    public var errorDescription: String? {
        switch self {
        case .oauthNotConfigured:
            return "Google Drive sign-in is not configured in this build"
        case .oauthCancelled:
            return "Google Drive sign-in was cancelled"
        case .oauthFailed(let reason):
            return reason
        case .networkError(let reason):
            return reason
        case .unparseableResponse:
            return "Google didn't return an access token"
        }
    }
}

/// Stored Google Drive OAuth credential, persisted exclusively in Keychain under
/// `AppSettings.CredentialKey.googleDriveToken`.
public struct GoogleDriveCredential: Codable, Hashable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?

    public init(accessToken: String, refreshToken: String? = nil, expiresAt: Date? = nil) {
        self.accessToken = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRefresh = refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.refreshToken = (trimmedRefresh?.isEmpty == false) ? trimmedRefresh : nil
        self.expiresAt = expiresAt
    }

    public init?(rawStorageValue: String) {
        let trimmed = rawStorageValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{"),
            let decoded = try? JSONDecoder().decode(Self.self, from: Data(trimmed.utf8)),
            !decoded.accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            self.init(
                accessToken: decoded.accessToken,
                refreshToken: decoded.refreshToken,
                expiresAt: decoded.expiresAt
            )
            return
        }
        self.init(accessToken: trimmed)
    }

    public func encodedStorageValue() -> String {
        let trimmedAccess = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAccess.isEmpty else { return "" }
        if refreshToken == nil, expiresAt == nil {
            return trimmedAccess
        }
        guard let data = try? JSONEncoder().encode(self),
            let text = String(data: data, encoding: .utf8)
        else {
            return trimmedAccess
        }
        return text
    }

    public func isExpired(at now: Date = Date(), skew: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return now.addingTimeInterval(skew) >= expiresAt
    }
}

/// OAuth PKCE configuration for Google Drive `drive.appdata` access.
///
/// Matches `SpotifyLibraryConfiguration`: client credentials are never hardcoded in source; they
/// come from `Info.plist` (`GOOGLE_DRIVE_CLIENT_ID` and optional `GOOGLE_DRIVE_REDIRECT_URI`).
/// When unconfigured, ``isConfigured`` is false and live cross-platform access degrades cleanly
/// while manual JSON backup/restore remains unaffected.
public struct GoogleDriveOAuthConfiguration: Hashable, Sendable {
    public static let appDataScope = "https://www.googleapis.com/auth/drive.appdata"
    public static let authorizeEndpoint = "https://accounts.google.com/o/oauth2/v2/auth"
    public static let tokenEndpoint = "https://oauth2.googleapis.com/token"
    public static let revokeEndpoint = "https://oauth2.googleapis.com/revoke"
    public static let defaultRedirectURI = "bitchord://google-drive-callback"

    public var clientId: String
    public var redirectURI: String

    public init(clientId: String = "", redirectURI: String = defaultRedirectURI) {
        self.clientId = Self.sanitized(clientId)
        let normalizedRedirect = Self.sanitized(redirectURI)
        self.redirectURI = normalizedRedirect.isEmpty ? Self.defaultRedirectURI : normalizedRedirect
    }

    public var isConfigured: Bool {
        !clientId.isEmpty && redirectCallbackScheme != nil
    }

    public var redirectCallbackScheme: String? {
        guard let url = URL(string: redirectURI),
            let scheme = url.scheme?.trimmingCharacters(in: .whitespacesAndNewlines),
            !scheme.isEmpty
        else { return nil }
        return scheme
    }

    public static func resolved(bundle: Bundle = .main) -> GoogleDriveOAuthConfiguration {
        let clientId = (bundle.object(forInfoDictionaryKey: "GOOGLE_DRIVE_CLIENT_ID") as? String) ?? ""
        let redirectURI = (bundle.object(forInfoDictionaryKey: "GOOGLE_DRIVE_REDIRECT_URI") as? String) ?? ""
        return GoogleDriveOAuthConfiguration(clientId: clientId, redirectURI: redirectURI)
    }

    public static func generatePKCE() -> (verifier: String, challenge: String) {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let verifierData = status == errSecSuccess ? Data(bytes) : Data(UUID().uuidString.utf8)
        let verifier = base64URL(verifierData)
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = base64URL(Data(digest))
        return (verifier, challenge)
    }

    public static func generateState() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return base64URL(Data(bytes))
        }
        return UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    public func authorizeURL(codeChallenge: String, state: String, loginHint: String? = nil) -> URL? {
        guard isConfigured, var components = URLComponents(string: Self.authorizeEndpoint) else { return nil }
        var items = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "scope", value: Self.appDataScope),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: loginHint == nil ? "select_account consent" : "consent")
        ]
        if let loginHint = loginHint?.trimmingCharacters(in: .whitespacesAndNewlines), !loginHint.isEmpty {
            items.append(URLQueryItem(name: "login_hint", value: loginHint))
        }
        components.queryItems = items
        return components.url
    }

    public static func parseCallbackURL(_ url: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let error = items.first(where: { $0.name == "error" })?.value, !error.isEmpty {
            if error == "access_denied" { throw GoogleDriveOAuthError.oauthCancelled }
            throw GoogleDriveOAuthError.oauthFailed(error)
        }
        let state = items.first(where: { $0.name == "state" })?.value
        guard state == expectedState else {
            throw GoogleDriveOAuthError.oauthFailed("State mismatch")
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw GoogleDriveOAuthError.oauthFailed("Missing authorization code")
        }
        return code
    }

    public func exchangeCode(
        _ code: String,
        codeVerifier: String,
        session: URLSession = BitChordHTTP.session,
        now: Date = Date()
    ) async throws -> GoogleDriveCredential {
        guard isConfigured else { throw GoogleDriveOAuthError.oauthNotConfigured }
        return try await postTokenForm(
            [
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": redirectURI,
                "client_id": clientId,
                "code_verifier": codeVerifier
            ],
            session: session,
            now: now
        )
    }

    public func refreshCredential(
        _ refreshToken: String,
        session: URLSession = BitChordHTTP.session,
        now: Date = Date()
    ) async throws -> GoogleDriveCredential {
        guard isConfigured else { throw GoogleDriveOAuthError.oauthNotConfigured }
        return try await postTokenForm(
            [
                "grant_type": "refresh_token",
                "refresh_token": refreshToken,
                "client_id": clientId
            ],
            fallbackRefreshToken: refreshToken,
            session: session,
            now: now
        )
    }

    /// Best-effort revocation against Google's OAuth revoke endpoint (`https://oauth2.googleapis.com/revoke`).
    public func revokeToken(
        _ token: String,
        session: URLSession = BitChordHTTP.session
    ) async {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: Self.revokeEndpoint) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody(["token": trimmed])
        _ = try? await session.data(for: request)
    }

    private func postTokenForm(
        _ parameters: [String: String],
        fallbackRefreshToken: String? = nil,
        session: URLSession,
        now: Date
    ) async throws -> GoogleDriveCredential {
        guard let url = URL(string: Self.tokenEndpoint) else {
            throw GoogleDriveOAuthError.oauthNotConfigured
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody(parameters)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw GoogleDriveOAuthError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw GoogleDriveOAuthError.unparseableResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 429 || (500...599).contains(http.statusCode) {
                throw GoogleDriveOAuthError.networkError("HTTP \(http.statusCode)")
            }
            let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let message =
                (parsed?["error_description"] as? String)
                ?? (parsed?["error"] as? String)
                ?? "HTTP \(http.statusCode)"
            throw GoogleDriveOAuthError.oauthFailed(message)
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let accessToken = (root["access_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !accessToken.isEmpty
        else {
            throw GoogleDriveOAuthError.unparseableResponse
        }
        let returnedRefresh = (root["refresh_token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let refresh = (returnedRefresh?.isEmpty == false ? returnedRefresh : nil) ?? fallbackRefreshToken
        let expiresIn: Double?
        if let number = root["expires_in"] as? NSNumber {
            expiresIn = number.doubleValue
        } else if let str = root["expires_in"] as? String {
            expiresIn = Double(str)
        } else {
            expiresIn = nil
        }
        let expiresAt = expiresIn.map { now.addingTimeInterval($0) }
        return GoogleDriveCredential(accessToken: accessToken, refreshToken: refresh, expiresAt: expiresAt)
    }

    private func formBody(_ parameters: [String: String]) -> Data {
        var components = URLComponents()
        components.queryItems = parameters.sorted { $0.key < $1.key }.map {
            URLQueryItem(name: $0.key, value: $0.value)
        }
        return Data((components.percentEncodedQuery ?? "").utf8)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func sanitized(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.hasPrefix("$(") { return "" }
        return trimmed
    }
}
