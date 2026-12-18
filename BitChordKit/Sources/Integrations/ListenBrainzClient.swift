import BitChordCore
import Foundation

/// ListenBrainz submission client (ports `ListenBrainzManager.kt`).
///
/// Two listen types: `playing_now` while the track plays and `single` when it
/// finishes. The API rejects a zero/negative `duration_ms`, and it is
/// optional — so it is only sent when actually known, matching the Kotlin.
/// `release_name` is omitted when the album is blank. JSON is built with
/// `JSONSerialization` (never string interpolation) so titles with quotes or
/// backslashes can't break the payload — the Kotlin hand-escapes; encoding
/// properly removes the need.
public actor ListenBrainzClient {
    public static let submitURL = URL(string: "https://api.listenbrainz.org/1/submit-listens")!
    public static let submissionClient = "BitChord"
    /// ListenBrainz ignores absurdly old timestamps; the Kotlin clamps to "now" below this floor.
    public static let minimumListenTimestamp: Int64 = 1_033_430_400

    private let session: URLSession

    public init(session: URLSession = BitChordHTTP.session) {
        self.session = session
    }

    // MARK: - Payload builders (public for tests)

    private struct TrackMetadataPayload: Encodable {
        let artistName: String
        let trackName: String
        let releaseName: String
        let additionalInfo: AdditionalInfoPayload

        enum CodingKeys: String, CodingKey {
            case artistName = "artist_name"
            case trackName = "track_name"
            case releaseName = "release_name"
            case additionalInfo = "additional_info"
        }
    }

    private struct AdditionalInfoPayload: Encodable {
        let positionMs: Int64?
        let startMs: Int64?
        let endMs: Int64?
        let durationMs: Int64?
        let submissionClient: String

        enum CodingKeys: String, CodingKey {
            case positionMs = "position_ms"
            case startMs = "start_ms"
            case endMs = "end_ms"
            case durationMs = "duration_ms"
            case submissionClient = "submission_client"
        }
    }

    private struct ListenPayloadEntry: Encodable {
        let listenedAt: Int64?
        let trackMetadata: TrackMetadataPayload

        enum CodingKeys: String, CodingKey {
            case listenedAt = "listened_at"
            case trackMetadata = "track_metadata"
        }
    }

    private struct SubmitListensRequest: Encodable {
        let listenType: String
        let payload: [ListenPayloadEntry]

        enum CodingKeys: String, CodingKey {
            case listenType = "listen_type"
            case payload
        }
    }

    private static let bodyEncoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    /// Body for a `playing_now` submission, or `nil` when there is nothing to send.
    public static func playingNowBody(
        song: Song,
        positionMs: Int64,
        durationMsOverride: Int64? = nil,
        primaryArtistOnly: Bool = false
    ) -> Data? {
        guard !song.title.isEmpty else { return nil }
        let durationMs = durationMsOverride ?? ScrobbleTiming.parseDurationMs(song.durationText)
        let metadata = TrackMetadataPayload(
            artistName: primaryArtistOnly ? ArtistCredit.primary(of: song.artist) : song.artist,
            trackName: song.title,
            releaseName: song.albumName ?? "",
            additionalInfo: AdditionalInfoPayload(
                positionMs: positionMs,
                startMs: nil,
                endMs: nil,
                durationMs: durationMs > 0 ? durationMs : nil,
                submissionClient: submissionClient
            )
        )
        // Kotlin always emits release_name (possibly empty); keep the wire shape identical.
        let request = SubmitListensRequest(
            listenType: "playing_now",
            payload: [ListenPayloadEntry(listenedAt: nil, trackMetadata: metadata)]
        )
        return try? bodyEncoder.encode(request)
    }

    /// Body for a finished (`single`) listen, or `nil` when there is nothing to send.
    public static func finishedBody(
        song: Song,
        startMs: Int64,
        endMs: Int64,
        nowSeconds: Int64? = nil,
        durationMsOverride: Int64? = nil,
        primaryArtistOnly: Bool = false
    ) -> Data? {
        guard !song.title.isEmpty else { return nil }
        let durationMs = durationMsOverride ?? ScrobbleTiming.parseDurationMs(song.durationText)
        var listenedAt = startMs / 1000
        if listenedAt < minimumListenTimestamp {
            listenedAt = nowSeconds ?? Int64(Date().timeIntervalSince1970)
        }
        let metadata = TrackMetadataPayload(
            artistName: primaryArtistOnly ? ArtistCredit.primary(of: song.artist) : song.artist,
            trackName: song.title,
            releaseName: song.albumName ?? "",
            additionalInfo: AdditionalInfoPayload(
                positionMs: nil,
                startMs: startMs,
                endMs: endMs,
                durationMs: durationMs > 0 ? durationMs : nil,
                submissionClient: submissionClient
            )
        )
        let request = SubmitListensRequest(
            listenType: "single",
            payload: [ListenPayloadEntry(listenedAt: listenedAt, trackMetadata: metadata)]
        )
        return try? bodyEncoder.encode(request)
    }

    // MARK: - Submission

    /// Submits a `playing_now` listen. Returns `false` (never throws) when the
    /// token/song is missing or the request fails, mirroring the Kotlin.
    @discardableResult
    public func submitPlayingNow(
        token: String,
        song: Song?,
        positionMs: Int64,
        durationMsOverride: Int64? = nil,
        primaryArtistOnly: Bool = false
    ) async -> Bool {
        guard !token.isEmpty, let song,
            let body = Self.playingNowBody(
                song: song, positionMs: positionMs,
                durationMsOverride: durationMsOverride, primaryArtistOnly: primaryArtistOnly
            )
        else { return false }
        return await post(token: token, body: body)
    }

    /// Submits a finished (`single`) listen. Returns `false` (never throws) on
    /// missing input or failure, mirroring the Kotlin.
    @discardableResult
    public func submitFinished(
        token: String,
        song: Song?,
        startMs: Int64,
        endMs: Int64,
        durationMsOverride: Int64? = nil,
        primaryArtistOnly: Bool = false
    ) async -> Bool {
        guard !token.isEmpty, let song,
            let body = Self.finishedBody(
                song: song, startMs: startMs, endMs: endMs,
                durationMsOverride: durationMsOverride, primaryArtistOnly: primaryArtistOnly
            )
        else { return false }
        return await post(token: token, body: body)
    }

    private func post(token: String, body: Data) async -> Bool {
        (200...299).contains(await status(token: token, body: body))
    }

    /// Keep the response code so the outbox can distinguish rejection from a retryable outage.
    func status(token: String, body: Data) async -> Int {
        var request = URLRequest(url: Self.submitURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Token \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = body
        do {
            let (_, response) = try await session.data(for: request)
            return (response as? HTTPURLResponse)?.statusCode ?? -1
        } catch {
            return -1
        }
    }
}
