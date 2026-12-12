import BitChordCore
import CryptoKit
import Foundation

/// Rich word timing, with line-synced fallback, from Musixmatch's web API.
///
/// Every call is signed: HMAC-SHA256 over the URL and today's UTC date, with a key the
/// current web client carries (base64, reversed) in one of its JavaScript chunks. The key
/// and the user token both rotate, so both are cached and refreshed once on an auth failure.
public final class MusixmatchProvider: LyricsProvider, Sendable {
    static let base = "https://apic.musixmatch.com/ws/1.1"
    static let appID = "mobile-app-v1.0"
    static let searchPage = "https://www.musixmatch.com/search"
    static let browserAgent =
        """
        Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/\
        131.0.0.0 Safari/537.36
        """
    /// Used only if the public page serving the rotating key is briefly unavailable.
    static let fallbackSigningSecret = "f09016176ba43a1cfd1031fbd6b3d26c"
    static let deadline: TimeInterval = 8

    let http: LyricsHTTP
    let credentials = Credentials()
    let guid = UUID().uuidString.lowercased()
    let now: @Sendable () -> Date

    public init(session: URLSession = BitChordHTTP.session) {
        http = LyricsHTTP(session: session)
        now = { Date() }
    }

    init(session: URLSession, now: @escaping @Sendable () -> Date) {
        http = LyricsHTTP(session: session)
        self.now = now
    }

    static let appScript = LyricsRegex(
        #"src=["']([^"']*/_next/static/chunks/pages/_app-[^"']+\.js)["']"#,
        caseInsensitive: true
    )
    static let encodedSecret = LyricsRegex(#"from\([ \t\n\x0B\f\r]*["']([^"']+)["'][ \t\n\x0B\f\r]*\.split"#)

}

extension MusixmatchProvider {

    public func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        try await lyrics(title: request.title, artist: request.artist, durationMs: request.durationMs)?.answer
    }

    public func lyrics(title: String, artist: String, durationMs: Int) async throws -> [LyricLine]? {
        let seconds = durationMs / 1000
        guard let track = await bestTrack(title: title, artist: artist, seconds: seconds) else { return nil }

        // The subtitle endpoint is line-timed by design. Prefer the separate rich-sync tier
        // so tracks that have syllable data do not get flattened on ingestion.
        if track.hasRichSync != 0, let body = await fetchRichSync(track.trackID) {
            let rich = Self.parseRichSyncBody(body)
            if rich.contains(where: \.isWordSynced) { return rich }
        }

        guard track.hasSubtitles != 0, let subtitle = await fetchSubtitle(track.trackID) else { return nil }
        let lrc = Self.subtitleToLRC(subtitle)
        guard !lrc.kIsBlank else { return nil }
        return LRCFormat.parse(lrc).nonEmpty
    }

    // MARK: Search

    struct Track: Equatable {
        let trackID: Int
        let trackName: String
        let artistName: String
        let trackLength: Int?
        let hasSubtitles: Int?
        let hasRichSync: Int?
    }

    private func bestTrack(title: String, artist: String, seconds: Int) async -> Track? {
        guard let tracks = await searchTrack(title: title, artist: artist) else { return nil }
        return tracks.kMaxBy { Self.score($0, title: title, artist: artist, seconds: seconds) }
    }

    static func score(_ track: Track, title: String, artist: String, seconds: Int) -> Double {
        var score = 0.0
        let name = track.trackName.kTrimmed.lowercased()
        let target = title.kTrimmed.lowercased()
        if name == target {
            score += 80
        } else if name.kContains(target) || target.kContains(name) {
            score += 40
        }
        if track.artistName.kTrimmed.lowercased().kContains(artist.kTrimmed.lowercased()) { score += 40 }
        if let length = track.trackLength {
            let diff = abs(length - seconds)
            score += diff <= 2 ? 30 : diff <= 5 ? 15 : diff <= 10 ? 5 : -20
        }
        return score
    }

    private func searchTrack(title: String, artist: String) async -> [Track]? {
        let response = await signedGet { token in
            LyricsURL.string(
                Self.base + "/track.search",
                [
                    ("app_id", Self.appID), ("format", "json"), ("q_track", title), ("q_artist", artist),
                    ("f_has_lyrics", "1"), ("s_track_rating", "desc"), ("quorum_factor", "1"),
                    ("page_size", "10"), ("page", "1"), ("usertoken", token)
                ])
        }
        return response.flatMap(Self.tracks(inSearch:))
    }

    static func tracks(inSearch body: String) -> [Track]? {
        guard let message = LyricsJSON.parse(body)?["message"], message["header"] != nil else { return nil }
        guard let list = message["body"]?["track_list"]?.array else { return nil }
        var tracks = [Track]()
        for wrapper in list {
            guard let track = wrapper["track"],
                let id = track["track_id"]?.long,
                let name = track["track_name"]?.content
            else { return nil }
            tracks.append(
                Track(
                    trackID: id,
                    trackName: name,
                    artistName: track["artist_name"]?.content ?? "",
                    trackLength: track["track_length"]?.long,
                    hasSubtitles: track["has_subtitles"]?.long,
                    hasRichSync: track["has_richsync"]?.long
                ))
        }
        return tracks
    }

    private func fetchSubtitle(_ trackID: Int) async -> String? {
        let response = await signedGet { token in
            LyricsURL.string(
                Self.base + "/track.subtitle.get",
                [
                    ("app_id", Self.appID), ("format", "json"), ("track_id", String(trackID)),
                    ("subtitle_format", "mxm"), ("usertoken", token)
                ])
        }
        return response.flatMap { LyricsJSON.parse($0)?["message"]?["body"]?["subtitle"]?["subtitle_body"]?.content }
    }

    private func fetchRichSync(_ trackID: Int) async -> String? {
        let response = await signedGet { token in
            LyricsURL.string(
                Self.base + "/track.richsync.get",
                [
                    ("app_id", Self.appID), ("format", "json"), ("track_id", String(trackID)), ("usertoken", token)
                ])
        }
        return response.flatMap { LyricsJSON.parse($0)?["message"]?["body"]?["richsync"]?["richsync_body"]?.content }
    }

    // MARK: Parsing

    /// Decodes rich-sync offsets without flattening them through line LRC. Source order is
    /// retained because punctuation and syllable fragments may share a stamp.
    static func parseRichSyncBody(_ body: String) -> [LyricLine] {
        guard let entries = LyricsJSON.parse(body)?.array else { return [] }
        var parsed = [LyricLine]()
        for entry in entries {
            guard let startSeconds = entry["ts"]?.double, let endSeconds = entry["te"]?.double else { return [] }
            var fragments = [(text: String, offset: Double)]()
            for fragment in entry["l"]?.array ?? [] {
                guard let text = fragment["c"]?.content, let offset = fragment["o"]?.double else { return [] }
                fragments.append((text, offset))
            }
            let lineStart = milliseconds(startSeconds)
            let lineEnd = max(lineStart, milliseconds(endSeconds))
            let words = richSyncWords(fragments, startSeconds: startSeconds, lineStart: lineStart, lineEnd: lineEnd)
            let stated = (entry["x"]?.content ?? "").kTrimmed
            let text = stated.isEmpty ? words.map(\.text).joined(separator: " ") : stated
            if text.isEmpty { continue }
            parsed.append(
                LyricLine(
                    timeMs: min(lineStart, words.first?.startMs ?? lineStart),
                    text: text,
                    words: words,
                    sungUntilMs: lineEnd > lineStart ? lineEnd : nil
                ))
        }
        return parsed.kSortedBy(\.timeMs).withInstrumentalGaps()
    }

    private static func richSyncWords(
        _ fragments: [(text: String, offset: Double)], startSeconds: Double, lineStart: Int, lineEnd: Int
    ) -> [LyricWord] {
        var words = [LyricWord]()
        var current = ""
        var currentStart = lineStart
        var currentEnd = lineStart
        var previousStart = lineStart
        var syllables: [LyricWord.Syllable] = []

        func flush() {
            let text = current.kTrimmed
            current = ""
            if !text.isEmpty {
                words.append(
                    LyricWord(
                        startMs: currentStart, endMs: max(currentStart, currentEnd), text: text,
                        syllables: syllables.count > 1 ? syllables : nil))
            }
            syllables.removeAll(keepingCapacity: true)
        }

        for (index, fragment) in fragments.enumerated() {
            let raw = fragment.text
            if raw.isEmpty { continue }
            let start = max(lineStart, previousStart, milliseconds(startSeconds + fragment.offset))
            let next = fragments.kGet(index + 1).map { milliseconds(startSeconds + $0.offset) } ?? lineEnd
            let end = max(start, min(lineEnd, next))
            previousStart = start

            if raw.unicodeScalars.first?.kIsWhitespace == true { flush() }
            let content = raw.kTrimmed
            if !content.isEmpty {
                if current.isEmpty { currentStart = start }
                current += content
                currentEnd = end
                syllables.append(.init(startMs: start, endMs: end, text: content))
            }
            if raw.unicodeScalars.last?.kIsWhitespace == true { flush() }
        }
        flush()
        return words
    }

    /// Musixmatch's `mxm` subtitle JSON, converted only for the line-sync fallback.
    static func subtitleToLRC(_ subtitleBody: String) -> String {
        guard let lines = LyricsJSON.parse(subtitleBody)?.array else { return "" }
        var rows = [String]()
        for line in lines {
            guard let text = line["text"]?.content, let total = line["time"]?["total"]?.double else { return "" }
            if text.kIsBlank { continue }
            let totalMs = milliseconds(total)
            let minutes = totalMs / 1000 / 60
            let seconds = (totalMs / 1000) % 60
            let millis = totalMs % 1000
            rows.append("[" + pad(minutes, 2) + ":" + pad(seconds, 2) + "." + pad(millis, 3) + "]" + text)
        }
        return rows.joined(separator: "\n").kTrimmed
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return digits.count < width ? String(repeating: "0", count: width - digits.count) + digits : digits
    }

    private static func milliseconds(_ seconds: Double) -> Int { kLong(seconds * 1_000.0) }
}
