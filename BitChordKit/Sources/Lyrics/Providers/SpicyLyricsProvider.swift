import BitChordCore
import Foundation

/// Looks up display-only lyrics through the app operator's approved backend.
public struct SpicyLyricsProvider: LyricsProvider {
    private static let spotifyID = LyricsRegex("[A-Za-z0-9]{22}")
    private static let isrc = LyricsRegex("[A-Z]{2}[A-Z0-9]{3}[0-9]{7}")
    private static let deadline = LyricsHTTP.standardDeadline
    private static let maximumTimeMs = 86_400_000

    private let endpoint: URL
    private let session: URLSession

    public init?(endpoint: String, session: URLSession = BitChordHTTP.session) {
        guard let url = Self.httpsURL(endpoint), let host = url.host()?.lowercased(),
            host != "spicylyrics.org", !host.hasSuffix(".spicylyrics.org"),
            url.query() == nil, url.fragment() == nil
        else { return nil }
        self.endpoint = url
        self.session = session
    }

    public func lyrics(for request: LyricsProviderRequest) async throws -> LyricsProviderAnswer? {
        guard let lookup = Lookup(request) else { return nil }
        var post = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.deadline)
        post.httpMethod = "POST"
        post.setValue("application/json", forHTTPHeaderField: "Content-Type")
        post.setValue("application/json", forHTTPHeaderField: "Accept")
        post.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        post.httpBody = try JSONEncoder().encode(lookup)
        let sent = post

        let (data, response) = try await withLyricsDeadline(Self.deadline) { [session] in
            try await session.data(for: sent, delegate: NoRedirects())
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 1_048_576 else { return nil }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard Self.spotifyID.matches(reply.spotifyTrackID), reply.matches(lookup),
            let attribution = reply.attribution, let lines = reply.lyrics()
        else { return nil }
        return LyricsProviderAnswer(lines: lines, attribution: attribution)
    }

    private static func httpsURL(_ string: String) -> URL? {
        guard let url = URL(string: string, encodingInvalidCharacters: false), url.scheme?.lowercased() == "https",
            let host = url.host(), !host.isEmpty, url.user() == nil, url.password() == nil
        else { return nil }
        return url
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? {
            nil
        }
    }

    private struct Lookup: Encodable {
        var spotifyTrackID: String?
        var isrc: String?
        var title: String?
        var artist: String?
        var durationMs: Int?
        var album: String?

        init?(_ request: LyricsProviderRequest) {
            if let id = request.spotifyTrackID, spotifyID.matches(id) {
                spotifyTrackID = id
            } else if let code = request.isrc?.uppercased(), SpicyLyricsProvider.isrc.matches(code) {
                isrc = code
            } else {
                guard !request.title.kIsBlank, !request.artist.kIsBlank,
                    (1...maximumTimeMs).contains(request.durationMs)
                else { return nil }
                title = request.title
                artist = request.artist
                durationMs = request.durationMs
                album = request.album
            }
        }
    }

    private enum Sync: String, Decodable {
        case syllable, line, `static`
    }

    private struct Match: Decodable {
        let tier: String
        let title: String
        let artists: [String]
        let durationMs: Int
    }

    private struct Credit: Decodable {
        let name: String
        let url: String

        var contributor: LyricsAttribution.Contributor? {
            guard !name.kIsBlank, let link = httpsURL(url) else { return nil }
            return LyricsAttribution.Contributor(name: name, url: link)
        }
    }

    private struct Reply: Decodable {
        let spotifyTrackID: String
        let isrc: String?
        let match: Match?
        let source: String?
        let uploader: Credit?
        let maker: Credit?
        let sync: Sync
        let lines: [Row]

        func matches(_ lookup: Lookup) -> Bool {
            if let id = lookup.spotifyTrackID { return spotifyTrackID == id }
            if let code = lookup.isrc { return isrc?.uppercased() == code }
            guard let match, match.tier == "exact", let duration = lookup.durationMs,
                (1...maximumTimeMs).contains(match.durationMs), abs(match.durationMs - duration) <= 2_000,
                let title = lookup.title, let artist = lookup.artist
            else { return false }
            return match.title.forSpicyLyricsSearch.compare(title, options: .caseInsensitive) == .orderedSame
                && match.artists.joined(separator: ", ").compare(artist, options: .caseInsensitive) == .orderedSame
        }

        var attribution: LyricsAttribution? {
            switch source {
            case "spicy_lyrics":
                guard let uploader = uploader?.contributor, maker == nil || maker?.contributor != nil else {
                    return nil
                }
                return LyricsAttribution(provider: "Spicy Lyrics", uploader: uploader, maker: maker?.contributor)
            case "apple_music":
                return LyricsAttribution(provider: "Apple Music", uploader: nil, maker: nil)
            default:
                return LyricsAttribution(provider: nil, uploader: nil, maker: nil)
            }
        }

        func lyrics() -> [LyricLine]? {
            var parsed = [LyricLine]()
            for row in lines {
                guard var line = row.lead.lyric(sync: sync) else { return nil }
                if let background = row.background {
                    guard let vocal = background.lyric(sync: sync) else { return nil }
                    line.background = vocal
                }
                if row.oppositeAligned == true { line.alignment = .end }
                parsed.append(line)
            }
            guard parsed.contains(where: { !$0.text.kIsBlank }) else { return nil }
            return parsed.kSortedBy(\.timeMs)
        }
    }

    private struct Row: Decodable {
        let lead: Vocal
        let background: Vocal?
        let oppositeAligned: Bool?
    }

    private struct Syllable: Decodable {
        let text: String
        let startMs: Int
        let endMs: Int
        let joinsNext: Bool?
    }

    private struct Vocal: Decodable {
        let text: String
        let startMs: Int?
        let endMs: Int?
        let syllables: [Syllable]?

        func lyric(sync: Sync) -> LyricLine? {
            if sync == .static { return LyricLine(timeMs: 0, text: text) }
            guard let startMs, (0...maximumTimeMs).contains(startMs),
                endMs.map({ (startMs...maximumTimeMs).contains($0) }) ?? true
            else { return nil }
            guard sync == .syllable, !text.isEmpty else {
                return LyricLine(timeMs: startMs, text: text, sungUntilMs: endMs)
            }
            guard let syllables, !syllables.isEmpty, let words = words(from: syllables, beginningAt: startMs) else {
                return nil
            }
            return LyricLine(timeMs: startMs, text: text, words: words, sungUntilMs: endMs)
        }

        private func words(from syllables: [Syllable], beginningAt startMs: Int) -> [LyricWord]? {
            var words = [LyricWord]()
            var word: LyricWord?
            var parts = [LyricWord.Syllable]()
            var previousStart = startMs
            for syllable in syllables {
                guard !syllable.text.kIsBlank, syllable.startMs >= previousStart,
                    syllable.startMs <= maximumTimeMs,
                    (syllable.startMs...maximumTimeMs).contains(syllable.endMs)
                else { return nil }
                previousStart = syllable.startMs
                if var partial = word {
                    partial.text += syllable.text
                    partial.endMs = max(partial.endMs, syllable.endMs)
                    word = partial
                } else {
                    word = LyricWord(startMs: syllable.startMs, endMs: syllable.endMs, text: syllable.text)
                }
                parts.append(LyricWord.Syllable(startMs: syllable.startMs, endMs: syllable.endMs, text: syllable.text))
                if syllable.joinsNext != true, var complete = word {
                    if parts.count > 1 { complete.syllables = parts }
                    words.append(complete)
                    word = nil
                    parts.removeAll(keepingCapacity: true)
                }
            }
            return word == nil ? words : nil
        }
    }
}
