import BitChordCore
import CryptoKit
import Foundation
import Security

// Ports data/spotify/SpotifyLibrary.kt for authenticated Spotify library browsing (Liked Songs
// and user playlists). Kept completely isolated from Canvas (`spotifySpdcToken`) and T29's public
// unauthenticated playlist importer.

/// Configuration for live Spotify Web API OAuth PKCE authorization.
///
/// Client credentials are never hardcoded in source: they come from `Info.plist` (`SPOTIFY_CLIENT_ID`
/// and optional `SPOTIFY_REDIRECT_URI` build settings) and remain unconfigured unless supplied by an
/// approved build.
public struct SpotifyLibraryConfiguration: Hashable, Sendable {
    public static let defaultRedirectURI = "bitchord://spotify-callback"
    public static let authorizeEndpoint = "https://accounts.spotify.com/authorize"
    public static let tokenEndpoint = "https://accounts.spotify.com/api/token"
    public static let scopes = [
        "user-library-read",
        "playlist-read-private",
        "playlist-read-collaborative"
    ]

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

    public static func resolved(bundle: Bundle = .main) -> SpotifyLibraryConfiguration {
        let clientId = (bundle.object(forInfoDictionaryKey: "SPOTIFY_CLIENT_ID") as? String) ?? ""
        let redirectURI = (bundle.object(forInfoDictionaryKey: "SPOTIFY_REDIRECT_URI") as? String) ?? ""
        return SpotifyLibraryConfiguration(clientId: clientId, redirectURI: redirectURI)
    }

    /// Generates a cryptographically random PKCE verifier and its S256 challenge.
    public static func generatePKCE() -> (verifier: String, challenge: String) {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with OSStatus \(status)")
        let verifier = base64URL(Data(bytes))
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = base64URL(Data(digest))
        return (verifier, challenge)
    }

    /// Generates an opaque CSRF state token for OAuth callbacks.
    public static func generateState() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        precondition(status == errSecSuccess, "SecRandomCopyBytes failed with OSStatus \(status)")
        return base64URL(Data(bytes))
    }

    public func authorizeURL(codeChallenge: String, state: String) -> URL? {
        guard isConfigured, var components = URLComponents(string: Self.authorizeEndpoint) else { return nil }
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: Self.scopes.joined(separator: " ")),
            URLQueryItem(name: "show_dialog", value: "true")
        ]
        return components.url
    }

    /// Extracts the authorization code from an OAuth redirect URL after verifying `expectedState`.
    public static func parseCallbackURL(_ url: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let error = items.first(where: { $0.name == "error" })?.value, !error.isEmpty {
            if error == "access_denied" { throw SpotifyLibraryError.oauthCancelled }
            throw SpotifyLibraryError.oauthFailed(error)
        }
        let state = items.first(where: { $0.name == "state" })?.value
        guard state == expectedState else {
            throw SpotifyLibraryError.oauthFailed("State mismatch")
        }
        guard let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else {
            throw SpotifyLibraryError.oauthFailed("Missing authorization code")
        }
        return code
    }

    /// Exchanges an authorization code for a Spotify Web API access/refresh credential using PKCE.
    public func exchangeCode(
        _ code: String,
        codeVerifier: String,
        session: URLSession = BitChordHTTP.session,
        now: Date = Date()
    ) async throws -> SpotifyLibraryCredential {
        guard isConfigured else { throw SpotifyLibraryError.oauthNotConfigured }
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

    /// Refreshes an expired Spotify Web API credential.
    public func refreshCredential(
        _ refreshToken: String,
        session: URLSession = BitChordHTTP.session,
        now: Date = Date()
    ) async throws -> SpotifyLibraryCredential {
        guard isConfigured else { throw SpotifyLibraryError.oauthNotConfigured }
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

    private func postTokenForm(
        _ parameters: [String: String],
        fallbackRefreshToken: String? = nil,
        session: URLSession,
        now: Date
    ) async throws -> SpotifyLibraryCredential {
        guard let url = URL(string: Self.tokenEndpoint) else {
            throw SpotifyLibraryError.oauthNotConfigured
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
            throw SpotifyLibraryError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw SpotifyLibraryError.unparseableResponse
        }
        guard (200..<300).contains(http.statusCode) else {
            let parsed = try? InnerTubeJSON.parse(data)
            let message =
                parsed?.s("error_description")
                ?? parsed?.s("error")
                ?? "HTTP \(http.statusCode)"
            if http.statusCode == 400 || http.statusCode == 401 {
                throw SpotifyLibraryError.oauthFailed(message)
            }
            throw SpotifyLibraryError.httpStatus(http.statusCode)
        }

        guard let root = try? InnerTubeJSON.parse(data),
            let accessToken = root.s("access_token")?.trimmedText,
            !accessToken.isEmpty
        else {
            throw SpotifyLibraryError.unparseableResponse
        }
        let refresh = root.s("refresh_token")?.trimmedText.nilIfEmpty ?? fallbackRefreshToken
        let expiresIn = root.s("expires_in").flatMap(Double.init)
        let expiresAt = expiresIn.map { now.addingTimeInterval($0) }
        return SpotifyLibraryCredential(accessToken: accessToken, refreshToken: refresh, expiresAt: expiresAt)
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
        let trimmed = raw.trimmedText
        if trimmed.isEmpty || trimmed.hasPrefix("$(") { return "" }
        return trimmed
    }
}

/// Stored Spotify OAuth library credential (Keychain-backed under `spotify_library_token`).
public struct SpotifyLibraryCredential: Codable, Hashable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?

    public init(accessToken: String, refreshToken: String? = nil, expiresAt: Date? = nil) {
        self.accessToken = accessToken.trimmedText
        self.refreshToken = refreshToken?.trimmedText.nilIfEmpty
        self.expiresAt = expiresAt
    }

    public init?(rawStorageValue: String) {
        let trimmed = rawStorageValue.trimmedText
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{"),
            let decoded = try? JSONDecoder().decode(Self.self, from: Data(trimmed.utf8)),
            !decoded.accessToken.trimmedText.isEmpty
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
        let trimmedAccess = accessToken.trimmedText
        guard !trimmedAccess.isEmpty else { return "" }
        if refreshToken == nil, expiresAt == nil {
            return trimmedAccess
        }
        guard let data = try? JSONEncoder().encode(self),
            let json = String(data: data, encoding: .utf8)
        else { return trimmedAccess }
        return json
    }

    public func isExpired(now: Date = Date(), leeway: TimeInterval = 60) -> Bool {
        guard let expiresAt else { return false }
        return now.addingTimeInterval(leeway) >= expiresAt
    }
}

/// Connected Spotify user identity.
public struct SpotifyLibraryProfile: Hashable, Sendable, Identifiable {
    public let id: String
    public let displayName: String
    public let imageURL: String?

    public init(id: String, displayName: String, imageURL: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.imageURL = imageURL
    }
}

/// A playlist (or Liked Songs collection) returned from the connected Spotify library.
public struct SpotifyLibraryPlaylist: Hashable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let ownerName: String
    public let trackCount: Int?
    public let thumbnailUrl: String?
    public let isLikedSongs: Bool
    public let sourceURL: URL?

    public init(
        id: String,
        title: String,
        ownerName: String = "",
        trackCount: Int? = nil,
        thumbnailUrl: String? = nil,
        isLikedSongs: Bool = false,
        sourceURL: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.ownerName = ownerName
        self.trackCount = trackCount
        self.thumbnailUrl = thumbnailUrl
        self.isLikedSongs = isLikedSongs
        self.sourceURL = sourceURL
    }
}

/// One track entry from a connected Spotify library page, preserving source unavailability.
public struct SpotifyLibraryTrackEntry: Hashable, Sendable, Identifiable {
    public var id: String { track.id }
    public let track: SpotifyTrack
    public let isUnavailableOnSource: Bool
    public let unavailableReason: String?

    public init(
        track: SpotifyTrack,
        isUnavailableOnSource: Bool = false,
        unavailableReason: String? = nil
    ) {
        self.track = track
        self.isUnavailableOnSource = isUnavailableOnSource
        self.unavailableReason = unavailableReason
    }
}

/// One paginated slice returned by a connected Spotify library endpoint.
public struct SpotifyLibraryPage<Item: Hashable & Sendable>: Hashable, Sendable {
    public let items: [Item]
    public let nextOffset: Int?
    public let total: Int?

    public var hasMore: Bool { nextOffset != nil }

    public init(items: [Item], nextOffset: Int? = nil, total: Int? = nil) {
        self.items = items
        self.nextOffset = nextOffset
        self.total = total
    }
}

/// Errors surfaced while authorizing or paging a connected Spotify library.
public enum SpotifyLibraryError: Error, LocalizedError, Equatable, Sendable {
    case oauthNotConfigured
    case oauthCancelled
    case oauthFailed(String)
    case notConnected
    case unauthorized
    case forbidden
    case rateLimited(retryAfterSeconds: Int?)
    case httpStatus(Int)
    case networkError(String)
    case unparseableResponse

    public var errorDescription: String? {
        switch self {
        case .oauthNotConfigured:
            return "Spotify sign-in requires configured provider credentials."
        case .oauthCancelled:
            return "Spotify sign-in was cancelled."
        case .oauthFailed(let message):
            return message.isEmpty ? "Spotify sign-in failed." : message
        case .notConnected:
            return "Spotify is not connected."
        case .unauthorized:
            return "Spotify session expired. Reconnect your Spotify account."
        case .forbidden:
            return "Spotify denied access to this library."
        case .rateLimited(let seconds):
            if let seconds {
                return "Spotify rate limit reached. Try again in \(seconds)s."
            }
            return "Spotify rate limit reached. Try again later."
        case .httpStatus(let code):
            return "Spotify returned HTTP \(code)."
        case .networkError(let message):
            return message.isEmpty ? "Network request failed." : message
        case .unparseableResponse:
            return "Could not read library data from Spotify."
        }
    }
}

/// Injectable client boundary for connected Spotify Web API library reads.
public protocol SpotifyLibraryProviding: Sendable {
    func fetchCurrentUser(accessToken: String) async throws -> SpotifyLibraryProfile
    func fetchLikedSongs(
        accessToken: String,
        offset: Int,
        limit: Int
    ) async throws -> SpotifyLibraryPage<SpotifyLibraryTrackEntry>
    func fetchUserPlaylists(
        accessToken: String,
        offset: Int,
        limit: Int
    ) async throws -> SpotifyLibraryPage<SpotifyLibraryPlaylist>
    func fetchPlaylistTracks(
        playlistId: String,
        accessToken: String,
        offset: Int,
        limit: Int
    ) async throws -> SpotifyLibraryPage<SpotifyLibraryTrackEntry>
}

/// Live `URLSession`-backed Spotify Web API client for Liked Songs and user playlists.
public struct SpotifyWebLibraryClient: SpotifyLibraryProviding, Sendable {
    private let session: URLSession
    private let baseURL: URL

    public init(
        session: URLSession = BitChordHTTP.session,
        baseURL: URL = URL(string: "https://api.spotify.com/v1")!
    ) {
        self.session = session
        self.baseURL = baseURL
    }

    public func fetchCurrentUser(accessToken: String) async throws -> SpotifyLibraryProfile {
        let root = try await getJSON(path: "me", query: [], accessToken: accessToken)
        guard let id = root.s("id")?.trimmedText.nilIfEmpty else {
            throw SpotifyLibraryError.unparseableResponse
        }
        let name = root.s("display_name")?.trimmedText.nilIfEmpty ?? id
        let image = bestImageURL(from: root.a("images"))
        return SpotifyLibraryProfile(id: id, displayName: name, imageURL: image)
    }

    public func fetchLikedSongs(
        accessToken: String,
        offset: Int = 0,
        limit: Int = 50
    ) async throws -> SpotifyLibraryPage<SpotifyLibraryTrackEntry> {
        let boundedOffset = max(0, offset)
        let boundedLimit = min(max(1, limit), 50)
        let root = try await getJSON(
            path: "me/tracks",
            query: [
                URLQueryItem(name: "offset", value: "\(boundedOffset)"),
                URLQueryItem(name: "limit", value: "\(boundedLimit)"),
                URLQueryItem(name: "market", value: "from_token")
            ],
            accessToken: accessToken
        )
        return try parseTrackPage(root, offset: boundedOffset)
    }

    public func fetchUserPlaylists(
        accessToken: String,
        offset: Int = 0,
        limit: Int = 50
    ) async throws -> SpotifyLibraryPage<SpotifyLibraryPlaylist> {
        let boundedOffset = max(0, offset)
        let boundedLimit = min(max(1, limit), 50)
        let root = try await getJSON(
            path: "me/playlists",
            query: [
                URLQueryItem(name: "offset", value: "\(boundedOffset)"),
                URLQueryItem(name: "limit", value: "\(boundedLimit)")
            ],
            accessToken: accessToken
        )
        guard let rawItems = root.a("items") else {
            throw SpotifyLibraryError.unparseableResponse
        }
        let playlists = rawItems.compactMap { item -> SpotifyLibraryPlaylist? in
            guard let id = item.s("id")?.trimmedText.nilIfEmpty else { return nil }
            let title = item.s("name")?.trimmedText.nilIfEmpty ?? id
            let owner = item.o("owner").s("display_name")?.trimmedText.nilIfEmpty ?? ""
            let trackCount = item.o("tracks").s("total").flatMap(Int.init)
            let image = bestImageURL(from: item.a("images"))
            let externalURL =
                item.o("external_urls").s("spotify").flatMap(URL.init(string:))
                ?? URL(string: "https://open.spotify.com/playlist/\(id)")
            return SpotifyLibraryPlaylist(
                id: id,
                title: title,
                ownerName: owner,
                trackCount: trackCount,
                thumbnailUrl: image,
                isLikedSongs: false,
                sourceURL: externalURL
            )
        }
        let total = root.s("total").flatMap(Int.init)
        let nextOffset = resolveNextOffset(
            root: root,
            currentOffset: boundedOffset,
            rawCount: rawItems.count,
            total: total
        )
        return SpotifyLibraryPage(items: playlists, nextOffset: nextOffset, total: total)
    }

    public func fetchPlaylistTracks(
        playlistId: String,
        accessToken: String,
        offset: Int = 0,
        limit: Int = 50
    ) async throws -> SpotifyLibraryPage<SpotifyLibraryTrackEntry> {
        let trimmedId = playlistId.trimmedText
        guard !trimmedId.isEmpty,
            trimmedId.range(of: #"^[A-Za-z0-9_-]{1,64}$"#, options: .regularExpression) != nil
        else { throw SpotifyLibraryError.unparseableResponse }
        let boundedOffset = max(0, offset)
        let boundedLimit = min(max(1, limit), 100)
        let root = try await getJSON(
            path: "playlists/\(trimmedId)/tracks",
            query: [
                URLQueryItem(name: "offset", value: "\(boundedOffset)"),
                URLQueryItem(name: "limit", value: "\(boundedLimit)"),
                URLQueryItem(name: "market", value: "from_token")
            ],
            accessToken: accessToken
        )
        return try parseTrackPage(root, offset: boundedOffset)
    }

    // MARK: - HTTP & Parsing

    private func getJSON(path: String, query: [URLQueryItem], accessToken: String) async throws -> InnerTubeJSON {
        let token = accessToken.trimmedText
        guard !token.isEmpty else { throw SpotifyLibraryError.notConnected }
        let target = baseURL.appending(path: path)
        var components = URLComponents(url: target, resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw SpotifyLibraryError.unparseableResponse }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw SpotifyLibraryError.networkError(error.localizedDescription)
        }

        guard let http = response as? HTTPURLResponse else {
            throw SpotifyLibraryError.unparseableResponse
        }
        switch http.statusCode {
        case 200..<300:
            guard let json = try? InnerTubeJSON.parse(data) else {
                throw SpotifyLibraryError.unparseableResponse
            }
            return json
        case 401:
            throw SpotifyLibraryError.unauthorized
        case 403:
            throw SpotifyLibraryError.forbidden
        case 429:
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(Int.init)
            throw SpotifyLibraryError.rateLimited(retryAfterSeconds: retry)
        default:
            throw SpotifyLibraryError.httpStatus(http.statusCode)
        }
    }

    private func parseTrackPage(
        _ root: InnerTubeJSON,
        offset: Int
    ) throws -> SpotifyLibraryPage<SpotifyLibraryTrackEntry> {
        guard let rawItems = root.a("items") else {
            throw SpotifyLibraryError.unparseableResponse
        }
        let entries = rawItems.enumerated().map { index, entry -> SpotifyLibraryTrackEntry in
            let position = offset + index
            let isLocal = boolValue(entry.s("is_local")) ?? false
            guard let trackObj = entry.o("track") else {
                return SpotifyLibraryTrackEntry(
                    track: SpotifyTrack(
                        position: position,
                        spotifyTrackId: nil,
                        title: "Unavailable track",
                        artist: ""
                    ),
                    isUnavailableOnSource: true,
                    unavailableReason: "Unavailable on Spotify"
                )
            }
            let trackIsLocal = isLocal || (boolValue(trackObj.s("is_local")) ?? false)
            let isPlayable = boolValue(trackObj.s("is_playable")) ?? true
            let hasRestrictions = trackObj.o("restrictions") != nil
            let unavailable = trackIsLocal || !isPlayable || hasRestrictions
            let reason: String? =
                if trackIsLocal {
                    "Local file on Spotify"
                } else if !isPlayable || hasRestrictions {
                    "Unavailable on Spotify"
                } else {
                    nil
                }

            let title = trackObj.s("name")?.trimmedText.nilIfEmpty ?? "Unavailable track"
            let artists = (trackObj.a("artists") ?? []).compactMap { $0.s("name")?.trimmedText.nilIfEmpty }
            let artistString = artists.joined(separator: ", ")
            let album = trackObj.o("album").s("name")?.trimmedText.nilIfEmpty
            let durationMs = trackObj.s("duration_ms").flatMap(Int.init)
            let explicit = boolValue(trackObj.s("explicit"))
            let uri = trackObj.s("uri")
            let trackId = trackObj.s("id")?.trimmedText.nilIfEmpty ?? uri.flatMap(spotifyID(fromURI:))
            let cover = bestImageURL(from: trackObj.o("album").a("images"))

            let track = SpotifyTrack(
                position: position,
                spotifyTrackId: trackId,
                title: title,
                artist: artistString,
                artists: artists,
                album: album,
                durationMillis: durationMs,
                isExplicit: explicit,
                thumbnailUrl: cover
            )
            return SpotifyLibraryTrackEntry(
                track: track,
                isUnavailableOnSource: unavailable || title == "Unavailable track",
                unavailableReason: reason
            )
        }

        let total = root.s("total").flatMap(Int.init)
        let nextOffset = resolveNextOffset(
            root: root,
            currentOffset: offset,
            rawCount: rawItems.count,
            total: total
        )
        return SpotifyLibraryPage(items: entries, nextOffset: nextOffset, total: total)
    }

    private func resolveNextOffset(
        root: InnerTubeJSON,
        currentOffset: Int,
        rawCount: Int,
        total: Int?
    ) -> Int? {
        if let nextString = root.s("next")?.trimmedText.nilIfEmpty,
            let nextURL = URL(string: nextString),
            let offsetParam = URLComponents(url: nextURL, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "offset" })?.value,
            let parsedOffset = Int(offsetParam),
            parsedOffset > currentOffset
        {
            return parsedOffset
        }
        guard rawCount > 0 else { return nil }
        let candidate = currentOffset + rawCount
        if let total, candidate < total {
            return candidate
        }
        return nil
    }

    private func bestImageURL(from images: [InnerTubeJSON]?) -> String? {
        guard let images, !images.isEmpty else { return nil }
        let sorted = images.sorted { lhs, rhs in
            let lw = lhs.s("width").flatMap(Int.init) ?? 0
            let rw = rhs.s("width").flatMap(Int.init) ?? 0
            return lw > rw
        }
        return sorted.compactMap { $0.s("url")?.trimmedText.nilIfEmpty }.first
    }

    private func boolValue(_ raw: String?) -> Bool? {
        switch raw {
        case "true": return true
        case "false": return false
        default: return nil
        }
    }

    private func spotifyID(fromURI uri: String) -> String? {
        let parts = uri.split(separator: ":")
        guard parts.count == 3 else { return nil }
        return String(parts[2]).trimmedText.nilIfEmpty
    }
}

extension String {
    fileprivate var nilIfEmpty: String? {
        let trimmed = trimmedText
        return trimmed.isEmpty ? nil : trimmed
    }
}
