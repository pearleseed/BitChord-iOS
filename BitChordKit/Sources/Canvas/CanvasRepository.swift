import BitChordCore
import Foundation

/// Whether canvas lookups may run at all, mirroring `AppSettings.animatedCanvasAllowed(on:)`
/// so the player can gate without reaching into settings itself:
///
/// - `animatedCanvas` is the master switch (Settings > Animated canvas).
/// - `canvasOverCellular` lets clips stream on a metered connection; off by default, because a
///   clip loops for the whole track and a metered loop is an expensive loop.
public enum CanvasPolicy: Sendable {
    public static func isAllowed(
        animatedCanvas: Bool, canvasOverCellular: Bool, network: NetworkStatus
    ) -> Bool {
        animatedCanvas && (canvasOverCellular || network.isMetered != true)
    }
}

/// Finds the looping video that belongs behind a track's or a release's cover art — Spotify's
/// Canvas, Apple's motion artwork (Android: `CanvasRepository` in
/// `data/canvas/CanvasRepository.kt`).
///
/// Four sources, asked in turn until one answers. They cover genuinely different ground rather
/// than being four routes to the same catalogue: Apple has the most, Tidal has square covers
/// on a lot of what Apple misses, the community index is the only one that reaches back
/// catalogue, and Spotify has the original Canvas but needs the listener's own session cookie
/// to reach (see `CanvasSpotifyTokenStore`) and is a free no-op without one. Spotify goes
/// last by default even once it's set up: it's the heaviest of the four to reach (a web-view
/// harvest, not just a request) and the other three between them already cover most of what
/// it would have answered. Pass `spotifyFirst: true` (the Spotify integration setting) to put
/// it first when its original Canvas matters more than that lookup cost.
///
/// Every source is a public endpoint belonging to someone else, reached without an account,
/// and all of them will confidently answer a search with the wrong record. So the shape of
/// this is: ask, then re-check the answer against what was asked for
/// (`CanvasArtwork.matches`), and treat any failure — network, parse, mismatch — as simply
/// no canvas. The still art is always underneath, so nothing here can break the player or the
/// album page.
///
/// Results are cached, misses included: nothing having a canvas is the common case, and
/// without negative caching every revisit would pay for three lookups again to learn the same
/// thing.
///
/// An actor, but a reentrant one: while a lookup waits on the network, the next call gets in.
/// What keeps the requests down is `inFlight`: a second ask for a key that is already being
/// looked up waits for that lookup instead of starting its own, so the player and the lock
/// screen asking about the same track share one round of requests.
public actor CanvasRepository {
    /// The player mounts this when a lookup misses and there is nothing to animate.
    public static let cacheCapacity = 64

    /// A negative result can be a transient network failure. Share it briefly,
    /// and reopen it immediately when a better album credit arrives.
    struct Entry: Sendable {
        var artwork: CanvasArtwork?
        var album: String?
        var resolvedAt = Date()

        func isReusable(for requested: String?) -> Bool {
            if let artwork {
                guard let requested, let found = artwork.album, !found.isBlankForCanvas else { return true }
                return found.normalizedForCanvasMatch == requested.normalizedForCanvasMatch
            }
            return (requested == nil || requested == album) && Date().timeIntervalSince(resolvedAt) < 60
        }
    }

    private let network: (any NetworkStatusProviding)?
    private let apple: AppleMusicCanvas
    private let tidal: TidalCanvas
    private let community: CommunityCanvas
    private let spotify: SpotifyCanvas
    private let spotifyEnabled: @Sendable () async -> Bool

    private var cache: [String: Entry] = [:]
    private var recency: [String] = []

    /// A lookup that has started and not yet stored its answer. It runs to completion even if
    /// the caller that started it is cancelled (the player moves on): a cancelled network call
    /// reads as "no canvas", and that miss must not be cached as the track's answer.
    private struct InFlight {
        var id = UUID()
        var task: Task<CanvasArtwork?, Never>
        var album: String?
    }
    private var inFlight: [String: InFlight] = [:]

    public init(
        session: URLSession = BitChordHTTP.session,
        tokens: CanvasSpotifyTokenStore? = nil,
        appleTokens: CanvasAppleTokenStore? = nil,
        storefront: String? = nil,
        countryCode: String? = nil,
        network: (any NetworkStatusProviding)? = nil,
        spotifyEnabled: @escaping @Sendable () async -> Bool = { true }
    ) {
        self.network = network
        self.spotifyEnabled = spotifyEnabled
        apple = AppleMusicCanvas(session: session, storefront: storefront, tokens: appleTokens)
        tidal = TidalCanvas(session: session, countryCode: countryCode)
        community = CommunityCanvas(session: session)
        spotify = SpotifyCanvas(
            session: session,
            tokens: tokens ?? CanvasSpotifyTokenStore(session: session), enabled: spotifyEnabled)
    }

    /// Test seam: fixed answers per source instead of the network.
    init(
        apple: AppleMusicCanvas,
        tidal: TidalCanvas,
        community: CommunityCanvas,
        spotify: SpotifyCanvas
    ) {
        self.network = nil
        self.apple = apple
        self.tidal = tidal
        self.community = community
        self.spotifyEnabled = { true }
        self.spotify = spotify
    }

    /// The canvas for `song`, or nil when there isn't one. Never throws.
    ///
    /// A local file with no catalogue identity (no `Song.videoId`) is answered as a miss
    /// without a request — there is nothing to search on. Downloaded tracks carry a videoId
    /// and full metadata, so they get the same canvas lookup as streaming ones; the
    /// Wi-Fi-only guard lives in the caller (see `CanvasPolicy`), which checks it before
    /// asking.
    public func canvasFor(_ song: Song, spotifyFirst: Bool = false) async -> CanvasArtwork? {
        // Only skip when there is no catalogue identity to search on.
        if song.videoId.isBlankForCanvas, song.localUri != nil || song.localPath != nil { return nil }

        let title = CanvasText.cleanedTrackText(song.title)
        let artist = CanvasText.cleanedArtist(song.artist)
        if title.isBlankForCanvas || artist.isBlankForCanvas { return nil }

        // Keyed on the track alone. The album is deliberately not part of this: it arrives
        // after the player opens, and keying on it made the late arrival look like a different
        // question and run the whole chain a second time. `Entry.isReusable` decides when the
        // earlier answer still stands instead.
        let album = song.albumName.flatMap { $0.isBlankForCanvas ? nil : $0 }
        let enabled = await spotifyEnabled()
        let key = lookupKey(base: Self.songKey(song), spotifyFirst: spotifyFirst, enabled: enabled)
        return await resolve(key: key, enabled: enabled, album: album) {
            if enabled && spotifyFirst {
                await self.firstHit(
                    { enabled ? await self.spotify.search(title: title, artist: artist, album: album) : nil },
                    { await self.appleClip(title: title, artist: artist, album: album) },
                    { await self.tidal.search(title: title, artist: artist, album: album) },
                    { await self.community.search(title: title, artist: artist, album: album) },
                    accept: { $0.matches(title: title, artist: artist, album: album) })
            } else {
                await self.firstHit(
                    { await self.appleClip(title: title, artist: artist, album: album) },
                    { await self.tidal.search(title: title, artist: artist, album: album) },
                    { await self.community.search(title: title, artist: artist, album: album) },
                    { enabled ? await self.spotify.search(title: title, artist: artist, album: album) : nil },
                    accept: { $0.matches(title: title, artist: artist, album: album) })
            }
        }
    }

    // Queue metadata can be corrected without changing videoId. A miss for the
    // provisional credit must not suppress the real query on either surface.
    private static func songKey(_ song: Song) -> String {
        [song.videoId, song.title, song.artist].joined(separator: "\u{1F}")
    }

    private func appleClip(title: String, artist: String, album: String?) async -> CanvasArtwork? {
        if let hit = await apple.search(title: title, artist: artist, album: album),
            hit.matches(title: title, artist: artist, album: album)
        {
            return hit
        }
        // Motion is attached to the release. Track titles can differ across
        // catalogues, so only reuse a release with the exact album and artist.
        guard let album, var release = await apple.searchAlbum(album: album, artist: artist),
            release.album != nil, release.artist != nil,
            release.matches(title: album, artist: artist, album: album)
        else { return nil }
        release.title = title
        return release
    }

    /// A foreground player without album metadata can join the lock screen's search immediately.
    public func existingLookup(for song: Song, spotifyFirst: Bool) async -> Task<CanvasArtwork?, Never>? {
        let enabled = await spotifyEnabled()
        let key = lookupKey(base: Self.songKey(song), spotifyFirst: spotifyFirst, enabled: enabled)
        guard network?.status.isOnline != false, let running = inFlight[key],
            song.albumName == nil || running.album == song.albumName
        else { return nil }
        return running.task
    }

    /// A canvas already worked out for `song`, without going near the network.
    ///
    /// Lets a caller paint what it knows before it starts waiting on anything — reopening the
    /// player on a track resolved a minute ago should not go through the settling delay again
    /// to arrive back at the same clip.
    public func cached(_ song: Song, spotifyFirst: Bool = false) async -> CanvasArtwork? {
        let enabled = await spotifyEnabled()
        let key = lookupKey(base: Self.songKey(song), spotifyFirst: spotifyFirst, enabled: enabled)
        guard let entry = cache[key], entry.isReusable(for: song.albumName) else { return nil }
        return entry.artwork
    }

    /// The canvas for a release, for the album page's header artwork.
    ///
    /// A separate lookup rather than the first track's: the services hang motion artwork off
    /// the album, so asking for it directly is both fewer requests and a better match than
    /// picking a song and hoping it sits on the right edition.
    public func canvasForAlbum(_ album: String, artist: String, spotifyFirst: Bool = false) async -> CanvasArtwork? {
        let name = CanvasText.cleanedTrackText(album)
        let credit = CanvasText.cleanedArtist(artist)
        if name.isBlankForCanvas || credit.isBlankForCanvas { return nil }

        let enabled = await spotifyEnabled()
        return await resolve(
            key: lookupKey(
                base: "album|\(name)|\(credit)", spotifyFirst: spotifyFirst, enabled: enabled), enabled: enabled,
            album: name
        ) {
            if enabled && spotifyFirst {
                await self.firstHit(
                    { enabled ? await self.spotify.searchAlbum(album: name, artist: credit) : nil },
                    { await self.apple.searchAlbum(album: name, artist: credit) },
                    { await self.tidal.searchAlbum(album: name, artist: credit) },
                    { await self.community.searchAlbum(album: name, artist: credit) },
                    accept: { $0.matches(title: name, artist: credit, album: name) })
            } else {
                await self.firstHit(
                    { await self.apple.searchAlbum(album: name, artist: credit) },
                    { await self.tidal.searchAlbum(album: name, artist: credit) },
                    { await self.community.searchAlbum(album: name, artist: credit) },
                    { enabled ? await self.spotify.searchAlbum(album: name, artist: credit) : nil },
                    accept: { $0.matches(title: name, artist: credit, album: name) })
            }
        }
    }

    // Switching Spotify off should not evict or refetch a settled public clip.
    private func lookupKey(base: String, spotifyFirst: Bool, enabled: Bool) -> String {
        if !enabled {
            for priority in [false, true] {
                let key = Self.cacheKey(base: base, spotifyFirst: priority)
                if let artwork = cache[key]?.artwork, artwork.source != .spotify { return key }
            }
        }
        return Self.cacheKey(base: base, spotifyFirst: spotifyFirst, enabled: enabled)
    }

    /// Priority is part of the question, so toggling the Spotify-first setting never reuses
    /// the other order's answer.
    static func cacheKey(base: String, spotifyFirst: Bool, enabled: Bool = true) -> String {
        guard enabled else { return "\(base)|noSpotify" }
        return "\(base)|spotifyFirst=\(spotifyFirst)"
    }

    private func resolve(
        key: String, enabled: Bool, album: String?, lookUp: @escaping @Sendable () async -> CanvasArtwork?
    ) async -> CanvasArtwork? {
        if let entry = cache[key], entry.isReusable(for: album) {
            touch(key)
            return entry.artwork
        }
        // NetworkMonitor starts offline until the first path arrives. A cached
        // hit still works, but an offline lookup must never seed a negative entry.
        guard network?.status.isOnline != false else { return nil }
        // A blind lookup can't answer for one that now knows the album, same as a stored miss.
        if let running = inFlight[key], running.album == album || album == nil {
            return await running.task.value
        }
        let id = UUID()
        let task = Task { () -> CanvasArtwork? in
            let found = await lookUp()
            // An eligibility change can turn an otherwise successful lookup into a
            // miss. Do not let that result suppress a future Spotify lookup.
            guard await self.spotifyEnabled() == enabled, found != nil || self.network?.status.isOnline != false else {
                if self.inFlight[key]?.id == id { self.inFlight[key] = nil }
                return nil
            }
            self.settle(key: key, id: id, entry: Entry(artwork: found, album: album))
            return found
        }
        inFlight[key] = InFlight(id: id, task: task, album: album)
        return await task.value
    }

    private func settle(key: String, id: UUID, entry: Entry) {
        // A superseded request may finish last, even with a different release.
        guard inFlight[key]?.id == id else { return }
        inFlight[key] = nil
        store(key: key, entry: entry)
    }

    /// The first source that answers with something that survives `accept`.
    ///
    /// Sources run one at a time so each is only reached — and only paid for — if the ones
    /// before it came up empty. A source never throws (each returns nil on any failure), but
    /// the lookup is still guarded: none of these hosts are ours, and a missing canvas is not
    /// worth surfacing as an error.
    private func firstHit(
        _ sources: () async -> CanvasArtwork?...,
        accept: (CanvasArtwork) -> Bool
    ) async -> CanvasArtwork? {
        for source in sources {
            guard let found = await source() else { continue }
            if found.source == .spotify, !(await spotifyEnabled()) { continue }
            if !accept(found) {
                canvasLogDebug("CanvasRepository: rejected '\(found.title ?? "?")' by '\(found.artist ?? "?")'")
                continue
            }
            return found
        }
        return nil
    }

    private func store(key: String, entry: Entry) {
        cache[key] = entry
        touch(key)
        while recency.count > Self.cacheCapacity, let oldest = recency.first {
            recency.removeFirst()
            cache.removeValue(forKey: oldest)
        }
    }

    private func touch(_ key: String) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }

    /// Test hook: how many settled answers are held.
    var cacheCount: Int { cache.count }

    /// Test hook: drop every settled answer.
    func clearCache() {
        cache.removeAll()
        recency.removeAll()
    }
}
