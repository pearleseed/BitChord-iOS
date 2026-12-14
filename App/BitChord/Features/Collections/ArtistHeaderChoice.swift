import BitChordCore
import Canvas
import Foundation
import Observation

/// Resolved third-party artwork candidates for an artist page header.
struct ArtistHeaderMedia: Equatable, Sendable {
    var photoURL: String?
    var logoURL: String?
}

/// Pure selection and validation rules for artist page header photography and title artwork.
enum ArtistHeaderChoice {
    /// Chooses title artwork: catalogue title logo always wins over an opt-in signature image.
    static func artwork(logo: String?, signature: String?, optedIn: Bool) -> String? {
        if let resolvedLogo = trimmedNonEmpty(logo) {
            return resolvedLogo
        }
        guard optedIn else { return nil }
        return trimmedNonEmpty(signature)
    }

    /// Chooses header photography: existing primary (YouTube/seed) photography wins over Apple
    /// catalogue fallback.
    static func photo(primary: String?, catalogueFallback: String?) -> String? {
        trimmedNonEmpty(primary) ?? trimmedNonEmpty(catalogueFallback)
    }

    /// Validates a user-configured signature API endpoint or returned image URL, allowing only
    /// well-formed `https://` URLs with a non-empty host.
    static func validatedEndpointURL(_ raw: String) -> URL? {
        guard let trimmed = trimmedNonEmpty(raw),
            !trimmed.contains(where: \.isWhitespace),
            let components = URLComponents(string: trimmed),
            components.scheme?.lowercased() == "https",
            let host = components.host,
            !host.isEmpty
        else { return nil }
        return components.url
    }

    static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Loads optional artist catalogue photography fallback and opt-in signature artwork for
/// ``ArtistScreen``, cancelling stale requests whenever the active artist or settings change.
@MainActor
@Observable
final class ArtistHeaderLoader {
    private(set) var activeBrowseId: String?
    private(set) var cataloguePhotoURL: String?
    private(set) var logoURL: String?
    private(set) var signatureURL: String?
    private(set) var isLoading = false

    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private let appleTokens: CanvasAppleTokenStore
    @ObservationIgnored private let storefront: String
    @ObservationIgnored private let catalogueLookupOverride: (@MainActor (String, String) async -> ArtistHeaderMedia)?
    @ObservationIgnored private let signatureLookupOverride: (@MainActor (URL, String, String) async -> String?)?

    init(
        session: URLSession = BitChordHTTP.session,
        appleTokens: CanvasAppleTokenStore? = nil,
        storefront: String? = nil,
        catalogueLookup: (@MainActor (String, String) async -> ArtistHeaderMedia)? = nil,
        signatureLookup: (@MainActor (URL, String, String) async -> String?)? = nil
    ) {
        self.session = session
        self.appleTokens = appleTokens ?? CanvasAppleTokenStore(session: session)
        self.storefront = storefront ?? AppleMusicCanvas.deviceStorefront
        self.catalogueLookupOverride = catalogueLookup
        self.signatureLookupOverride = signatureLookup
    }

    func reset() {
        activeTask?.cancel()
        activeTask = nil
        generation += 1
        activeBrowseId = nil
        cataloguePhotoURL = nil
        logoURL = nil
        signatureURL = nil
        isLoading = false
    }

    func load(
        browseId: String,
        artistName: String,
        existingPhotoURL: String?,
        existingLogoURL: String? = nil,
        signatureOptedIn: Bool,
        signatureAPIURL: String
    ) async {
        activeTask?.cancel()
        generation += 1
        let currentGeneration = generation

        let trimmedBrowseId = browseId.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = artistName.trimmingCharacters(in: .whitespacesAndNewlines)
        let initialLogo = ArtistHeaderChoice.trimmedNonEmpty(existingLogoURL)

        activeBrowseId = trimmedBrowseId
        cataloguePhotoURL = nil
        logoURL = initialLogo
        signatureURL = nil

        guard !trimmedBrowseId.isEmpty, !trimmedName.isEmpty else {
            isLoading = false
            return
        }

        let needsCatalogueLookup =
            ArtistHeaderChoice.trimmedNonEmpty(existingPhotoURL) == nil || initialLogo == nil
        let validEndpoint = signatureOptedIn ? ArtistHeaderChoice.validatedEndpointURL(signatureAPIURL) : nil
        let needsSignatureInitially = initialLogo == nil && validEndpoint != nil

        guard needsCatalogueLookup || needsSignatureInitially else {
            isLoading = false
            return
        }

        isLoading = true
        let task = Task { [weak self] in
            guard let self else { return }
            await self.performLoad(
                generation: currentGeneration,
                browseId: trimmedBrowseId,
                artistName: trimmedName,
                needsCatalogueLookup: needsCatalogueLookup,
                initialLogo: initialLogo,
                signatureEndpoint: validEndpoint
            )
        }
        activeTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performLoad(
        generation: Int,
        browseId: String,
        artistName: String,
        needsCatalogueLookup: Bool,
        initialLogo: String?,
        signatureEndpoint: URL?
    ) async {
        var resolvedLogo = initialLogo

        if needsCatalogueLookup {
            let media: ArtistHeaderMedia
            if let catalogueLookupOverride {
                media = await catalogueLookupOverride(artistName, browseId)
            } else {
                media = await Self.fetchAppleArtistMedia(
                    artistName: artistName,
                    storefront: storefront,
                    session: session,
                    tokens: appleTokens
                )
            }
            guard !Task.isCancelled, self.generation == generation, self.activeBrowseId == browseId else { return }
            cataloguePhotoURL = ArtistHeaderChoice.trimmedNonEmpty(media.photoURL)
            resolvedLogo = initialLogo ?? ArtistHeaderChoice.trimmedNonEmpty(media.logoURL)
            logoURL = resolvedLogo
        }

        if resolvedLogo == nil, let signatureEndpoint {
            let signature: String?
            if let signatureLookupOverride {
                signature = await signatureLookupOverride(signatureEndpoint, artistName, browseId)
            } else {
                signature = await Self.fetchSignatureArtwork(
                    endpoint: signatureEndpoint,
                    artistName: artistName,
                    session: session
                )
            }
            guard !Task.isCancelled, self.generation == generation, self.activeBrowseId == browseId else { return }
            signatureURL = ArtistHeaderChoice.trimmedNonEmpty(signature)
        }

        if self.generation == generation, self.activeBrowseId == browseId {
            isLoading = false
        }
    }

    // MARK: - Remote Lookups

    private nonisolated static let catalogBaseURL = "https://amp-api.music.apple.com/v1/catalog"
    private nonisolated static let userAgent =
        "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) "
        + "Chrome/122.0.0.0 Safari/537.36"

    private nonisolated static func fetchAppleArtistMedia(
        artistName: String,
        storefront: String,
        session: URLSession,
        tokens: CanvasAppleTokenStore
    ) async -> ArtistHeaderMedia {
        guard let bearer = await tokens.token() else { return ArtistHeaderMedia() }
        var components = URLComponents(string: "\(catalogBaseURL)/\(storefront)/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: artistName),
            URLQueryItem(name: "types", value: "artists"),
            URLQueryItem(name: "limit", value: "5"),
            URLQueryItem(name: "extend", value: "editorialArtwork")
        ]
        guard let url = components?.url else { return ArtistHeaderMedia() }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            if status == 401 {
                await tokens.noteRejection(bearer)
                return ArtistHeaderMedia()
            }
            guard (200..<300).contains(status) else { return ArtistHeaderMedia() }
            return parseAppleArtistMedia(data: data, targetArtist: artistName)
        } catch {
            return ArtistHeaderMedia()
        }
    }

    nonisolated static func parseAppleArtistMedia(data: Data, targetArtist: String) -> ArtistHeaderMedia {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let results = root["results"] as? [String: Any],
            let artists = results["artists"] as? [String: Any],
            let hits = artists["data"] as? [[String: Any]]
        else { return ArtistHeaderMedia() }

        let target = normalizedArtistName(targetArtist)
        guard !target.isEmpty else { return ArtistHeaderMedia() }

        let matched =
            hits.first { hit in
                guard let attributes = hit["attributes"] as? [String: Any],
                    let name = attributes["name"] as? String
                else { return false }
                return normalizedArtistName(name) == target
            }
            ?? hits.first { hit in
                guard let attributes = hit["attributes"] as? [String: Any],
                    let name = attributes["name"] as? String
                else { return false }
                let candidate = normalizedArtistName(name)
                return candidate.contains(target) || target.contains(candidate)
            }

        guard let attributes = matched?["attributes"] as? [String: Any] else {
            return ArtistHeaderMedia()
        }

        let editorial = attributes["editorialArtwork"] as? [String: Any]
        let photoKeys = [
            "centeredFullScreenBackground",
            "superHeroWide",
            "bannerUber",
            "storeFlowcase"
        ]
        var photoURL: String?
        for key in photoKeys {
            if let entry = editorial?[key] as? [String: Any],
                let template = entry["url"] as? String,
                let resolved = expandedArtworkURL(template)
            {
                photoURL = resolved
                break
            }
        }
        if photoURL == nil,
            let artwork = attributes["artwork"] as? [String: Any],
            let template = artwork["url"] as? String
        {
            photoURL = expandedArtworkURL(template)
        }

        let logoKeys = [
            "titleLogo",
            "centeredFullScreenBackgroundLogo",
            "artistNameLogo"
        ]
        var logoURL: String?
        for key in logoKeys {
            if let entry = editorial?[key] as? [String: Any],
                let template = entry["url"] as? String,
                let resolved = expandedArtworkURL(template)
            {
                logoURL = resolved
                break
            }
        }

        return ArtistHeaderMedia(photoURL: photoURL, logoURL: logoURL)
    }

    private nonisolated static func expandedArtworkURL(_ template: String, pixels: Int = 1200) -> String? {
        let sized =
            template
            .replacingOccurrences(of: "{w}", with: "\(pixels)")
            .replacingOccurrences(of: "{h}", with: "\(pixels)")
        return ArtistHeaderChoice.validatedEndpointURL(sized)?.absoluteString
    }

    private nonisolated static func normalizedArtistName(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private nonisolated static func fetchSignatureArtwork(
        endpoint: URL,
        artistName: String,
        session: URLSession
    ) async -> String? {
        guard let requestURL = signatureRequestURL(endpoint: endpoint, artistName: artistName) else { return nil }
        var request = URLRequest(url: requestURL)
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return nil
            }
            return parseSignatureResponse(data: data)
        } catch {
            return nil
        }
    }

    private nonisolated static let templateAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    nonisolated static func signatureRequestURL(endpoint: URL, artistName: String) -> URL? {
        let raw = endpoint.absoluteString
        let encodedArtist = artistName.addingPercentEncoding(withAllowedCharacters: templateAllowed) ?? artistName
        if raw.contains("{artist}") {
            return ArtistHeaderChoice.validatedEndpointURL(
                raw.replacingOccurrences(of: "{artist}", with: encodedArtist))
        }
        if raw.contains("%7Bartist%7D") {
            return ArtistHeaderChoice.validatedEndpointURL(
                raw.replacingOccurrences(of: "%7Bartist%7D", with: encodedArtist))
        }
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { return nil }
        var items = components.queryItems ?? []
        if !items.contains(where: { $0.name == "artist" }) {
            items.append(URLQueryItem(name: "artist", value: artistName))
            components.queryItems = items
        }
        guard let url = components.url else { return nil }
        return ArtistHeaderChoice.validatedEndpointURL(url.absoluteString)
    }

    nonisolated static func parseSignatureResponse(data: Data) -> String? {
        let candidateKeys = [
            "signatureUrl", "signature_url", "signature",
            "url", "logoUrl", "logo_url", "logo",
            "artworkUrl", "artwork_url", "artwork",
            "imageUrl", "image_url", "image"
        ]
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            for key in candidateKeys {
                if let value = root[key] as? String,
                    let valid = ArtistHeaderChoice.validatedEndpointURL(value)?.absoluteString
                {
                    return valid
                }
            }
            if let nested = root["data"] as? [String: Any] {
                for key in candidateKeys {
                    if let value = nested[key] as? String,
                        let valid = ArtistHeaderChoice.validatedEndpointURL(value)?.absoluteString
                    {
                        return valid
                    }
                }
            }
            return nil
        }
        if let rawText = String(data: data, encoding: .utf8),
            let valid = ArtistHeaderChoice.validatedEndpointURL(rawText)?.absoluteString
        {
            return valid
        }
        return nil
    }
}
