import BitChordCore
import CryptoKit
import Foundation

/// A live snapshot for ScrobbleRetry.kt's account checks. Only the credential fingerprint
/// and listener key go on disk. Switching listeners pauses delivery, replacing a token retires it.
public struct ScrobbleSession: Equatable, Sendable {
    public internal(set) var listener: String?
    public internal(set) var online: Bool
    var lastFM: LastFMConfiguration
    var listenBrainzToken: String
    var lastFMEnabled = true
    var listenBrainzEnabled = true
    var lastFMReadFailed = false
    var listenBrainzReadFailed = false

    fileprivate func readFailed(_ provider: Provider) -> Bool {
        switch provider {
        case .lastFM: lastFMReadFailed
        case .listenBrainz: listenBrainzReadFailed
        }
    }

    fileprivate func fingerprint(_ provider: Provider) -> Data? {
        let credential: String
        switch provider {
        case .lastFM:
            guard let key = lastFM.sessionKey, !key.isEmpty else { return nil }
            credential = lastFM.endpoint + "\0" + key
        case .listenBrainz:
            guard !listenBrainzToken.isEmpty else { return nil }
            credential = listenBrainzToken
        }
        return Data(SHA256.hash(data: Data(credential.utf8)))
    }

    fileprivate func enabled(_ provider: Provider) -> Bool {
        guard !readFailed(provider) else { return false }
        return switch provider {
        case .lastFM: lastFMEnabled && lastFM.isConfigured
        case .listenBrainz: listenBrainzEnabled
        }
    }
}

extension ScrobbleSession {
    @MainActor
    public init(listener: String?, online: Bool, settings: AppSettings) {
        self.init(
            listener: listener, online: online, lastFM: .resolved(settings: settings),
            listenBrainzToken: settings.listenBrainzToken,
            lastFMEnabled: settings.lastfmEnabled && settings.lastfmScrobbleEnabled,
            listenBrainzEnabled: settings.listenBrainzEnabled,
            lastFMReadFailed: settings.lastfmSessionReadFailed,
            listenBrainzReadFailed: settings.listenBrainzTokenReadFailed)
    }
}

private enum Provider: String, Codable { case lastFM, listenBrainz }

/// Ports ScrobbleOutbox.kt. Each provider has its own acknowledgement. A lost response may
/// lead to a second submission, so every retry carries the original timestamp.
public actor ScrobbleOutbox {
    private struct Key: Codable, Hashable {
        let listener: String
        let provider: Provider
        let fingerprint: Data
        let artist: String
        let title: String
        let timestamp: Int64
    }

    private static let attemptLimit = 8

    private struct Row: Codable {
        let key: Key
        let album: String?
        let durationSeconds: Int
        let startMs: Int64
        let endMs: Int64
        var attempts = 0
        var due: TimeInterval = 0
    }

    private struct Recovered: Decodable {
        let row: Row?
        init(from decoder: Decoder) throws {
            guard let decoded = try? Row(from: decoder),
                (0..<ScrobbleOutbox.attemptLimit).contains(decoded.attempts),
                (0...Int64.max / 1000).contains(Int64(decoded.durationSeconds))
            else {
                row = nil
                return
            }
            row = decoded
        }
    }

    private let store: JSONFileStore
    private let session: URLSession
    private let now: @Sendable () -> TimeInterval
    private let jitter: @Sendable (Double) -> Double
    private let filename = "pending.json"
    private var rows: [Row] = []
    private var loaded = false
    private var draining = false

    public init(
        store: JSONFileStore = .applicationSupport("Scrobbles"),
        session: URLSession = BitChordHTTP.session,
        now: @escaping @Sendable () -> TimeInterval = { Date().timeIntervalSince1970 },
        jitter: @escaping @Sendable (Double) -> Double = { .random(in: 0...$0) }
    ) {
        self.store = store
        self.session = session
        self.now = now
        self.jitter = jitter
    }

    public func enqueue(_ event: ScrobbleTracker.ScrobbleEvent, for state: ScrobbleSession) throws {
        guard let listener = state.listener, state.enabled(.lastFM),
            let fingerprint = state.fingerprint(.lastFM)
        else { return }
        let key = Key(
            listener: listener, provider: .lastFM, fingerprint: fingerprint,
            artist: event.artist, title: event.title, timestamp: event.timestamp)
        try append(
            Row(
                key: key, album: event.album, durationSeconds: event.durationSeconds,
                startMs: event.timestamp * 1000, endMs: event.timestamp * 1000))
    }

    public func enqueue(
        _ song: Song, startMs: Int64, endMs: Int64, primaryArtistOnly: Bool,
        for state: ScrobbleSession
    ) throws {
        guard !song.title.isEmpty, let listener = state.listener, state.enabled(.listenBrainz),
            let fingerprint = state.fingerprint(.listenBrainz)
        else { return }
        let timestamp = startMs / 1000
        let key = Key(
            listener: listener, provider: .listenBrainz, fingerprint: fingerprint,
            artist: primaryArtistOnly ? ArtistCredit.primary(of: song.artist) : song.artist,
            title: song.title,
            timestamp: timestamp < ListenBrainzClient.minimumListenTimestamp ? Int64(now()) : timestamp)
        try append(
            Row(
                key: key, album: song.albumName,
                durationSeconds: ScrobbleTiming.parseDurationSeconds(song.durationText),
                startMs: startMs, endMs: endMs))
    }

    private func load() throws {
        guard !loaded else { return }
        do {
            var seen = Set<Key>()
            let recovered = try store.load([Recovered].self, from: filename) ?? []
            rows = Array(recovered.compactMap(\.row).filter { seen.insert($0.key).inserted }.suffix(500))
        } catch is DecodingError {
            rows = []
        }
        loaded = true
    }

    private func append(_ row: Row) throws {
        try load()
        guard !rows.contains(where: { $0.key == row.key }) else { return }
        let updated = Array(rows.suffix(499)) + [row]
        try store.save(updated, to: filename)
        rows = updated
    }

    /// Re-read the live session before each request. An enqueue can run during network I/O,
    /// so the response applies only to the matching row, never a previously captured index.
    public func drain(current: @MainActor @Sendable () -> ScrobbleSession) async throws -> TimeInterval? {
        guard !draining else { return nil }
        draining = true
        defer { draining = false }
        try load()
        while true {
            let state = await current()
            guard let listener = state.listener else { return nil }
            let count = rows.count
            rows.removeAll {
                !state.readFailed($0.key.provider) && $0.key.fingerprint != state.fingerprint($0.key.provider)
            }
            if count != rows.count { try store.save(rows, to: filename) }
            guard state.online else { return nil }
            let eligible = rows.filter { $0.key.listener == listener && state.enabled($0.key.provider) }
            guard let row = eligible.first(where: { $0.due <= now() }) else {
                return eligible.map(\.due).min().map { max(0, $0 - now()) }
            }
            let outcome = try await deliver(row, state: state)
            guard let index = rows.firstIndex(where: { $0.key == row.key }) else { continue }
            let attempts = row.attempts + 1
            if case .retry(let after) = outcome, attempts < Self.attemptLimit {
                rows[index].attempts = attempts
                rows[index].due = now() + (after ?? Self.backoff(attempt: attempts, jitter: jitter))
            } else {
                rows.remove(at: index)
            }
            try store.save(rows, to: filename)
        }
    }

    static func backoff(attempt: Int, jitter: (Double) -> Double) -> Double {
        let window = min(21600, 30 * pow(2.0, Double(attempt - 1)))
        return window + jitter(min(window / 5, 60))
    }

    private enum Outcome {
        case sent, permanent
        case retry(TimeInterval?)
    }

    private func deliver(_ row: Row, state: ScrobbleSession) async throws -> Outcome {
        let key = row.key
        switch key.provider {
        case .lastFM:
            do {
                try await LastFMClient(configuration: state.lastFM, session: session).scrobble(
                    artist: key.artist, track: key.title, timestamp: key.timestamp,
                    album: row.album, durationSeconds: row.durationSeconds)
                return .sent
            } catch is CancellationError {
                throw CancellationError()
            } catch let error as LastFMError {
                switch error.code {
                case 29, 429: return .retry(900)
                case 8, 11, 16, 408, 500...599: return .retry(nil)
                default: return .permanent
                }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                return .retry(nil)
            }
        case .listenBrainz:
            let song = Song(videoId: "", title: key.title, artist: key.artist, albumName: row.album)
            guard
                let body = ListenBrainzClient.finishedBody(
                    song: song, startMs: row.startMs, endMs: row.endMs, nowSeconds: key.timestamp,
                    durationMsOverride: Int64(row.durationSeconds) * 1000)
            else { return .permanent }
            let code = await ListenBrainzClient(session: session).status(token: state.listenBrainzToken, body: body)
            try Task.checkCancellation()
            switch code {
            case 200...299: return .sent
            case 429: return .retry(900)
            case 408: return .retry(nil)
            case 400...499: return .permanent
            default: return .retry(nil)
            }
        }
    }
}
