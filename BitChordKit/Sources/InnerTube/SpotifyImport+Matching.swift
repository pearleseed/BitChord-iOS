import BitChordCore
import Foundation

extension SpotifyImport {
    private static let minimumCandidateScore = 45
    private static let confidentScoreThreshold = 70
    private static let ambiguityScoreMargin = 8

    private static let bracketedPattern = TextPattern(#"[(\[]([^()\[\]]*)[)\]]"#)
    private static let dashPattern = TextPattern(#"\s+[-–—|]+\s+"#)
    private static let mainTitleFeaturingPattern = TextPattern(#"\b(feat|ft|featuring)\b.*"#, caseInsensitive: true)
    private static let segmentFeaturingPattern = TextPattern(#"\b(feat|ft|featuring|with)\b.*"#, caseInsensitive: true)

    private static let versionWords: Set<String> = [
        "remix", "remixes", "rmx", "refix", "flip", "bootleg", "mashup", "medley",
        "live", "concert", "unplugged", "acoustic", "instrumental", "karaoke",
        "vocals", "vocal", "acapella", "acappella", "backing", "stems", "stem",
        "cover", "demo", "reprise", "remake", "rework", "extended", "edit",
        "version", "mix", "dub", "vip", "session", "sessions",
        "sped", "slowed", "reverb", "nightcore", "lofi", "orchestral", "symphonic"
    ]

    private static let neutralSegments: Set<String> = [
        "albumversion", "originalversion", "originalmix", "singleversion",
        "radioversion", "radioedit", "stereoversion", "monoversion",
        "studioversion", "fullversion", "standardversion", "explicitversion",
        "deluxeversion", "originaltrack", "remaster", "remastered"
    ]

    private static let trailingNoise: Set<String> = [
        "official", "video", "audio", "lyrics", "lyric", "lyrical", "remaster", "remastered"
    ]

    private static let albumNoiseWords: Set<String> = [
        "album", "deluxe", "edition", "expanded", "remaster", "remastered",
        "version", "explicit", "clean", "bonus", "anniversary", "soundtrack"
    ]

    private struct TitleParts {
        var displayWords: [String]
        var words: [String]
        var core: String
        var versions: [String]
    }

    public static func searchQueries(for track: SpotifyTrack) -> [String] {
        let titleParts = parseTitle(track.title, artist: track.artist)
        let cleanTitle = (titleParts.displayWords + titleParts.versions).joined(separator: " ").trimmedText
        let queryTitle = cleanTitle.isEmpty ? track.title.trimmedText : cleanTitle
        guard !queryTitle.isEmpty else { return [] }

        let primaryArtist = (track.artists.first ?? TrackMatchScoring.splitArtists(track.artist).first ?? "")
            .trimmedText
        if primaryArtist.isEmpty {
            return [queryTitle]
        }
        return ["\(queryTitle) \(primaryArtist)", queryTitle]
    }

    public static func matchTracks(
        _ tracks: [SpotifyTrack],
        maxConcurrency: Int = 4,
        perTrackTimeout: Duration = .seconds(8),
        search: @escaping @Sendable (String) async throws -> [Song]
    ) async throws -> [SpotifyMatchedTrack] {
        guard !tracks.isEmpty else { return [] }
        let concurrency = max(1, min(maxConcurrency, tracks.count))
        var ordered = [SpotifyMatchedTrack?](repeating: nil, count: tracks.count)

        try await withThrowingTaskGroup(of: (Int, SpotifyMatchedTrack).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard nextIndex < tracks.count else { return }
                let index = nextIndex
                let track = tracks[index]
                nextIndex += 1
                group.addTask {
                    try Task.checkCancellation()
                    let row = await matchSingleTrack(
                        index: index,
                        track: track,
                        timeout: perTrackTimeout,
                        search: search
                    )
                    try Task.checkCancellation()
                    return (index, row)
                }
            }

            for _ in 0..<concurrency {
                enqueueNext()
            }

            while let (index, row) = try await group.next() {
                ordered[index] = row
                enqueueNext()
            }
        }

        return ordered.enumerated().map { index, row in
            row ?? SpotifyMatchedTrack(index: index, source: tracks[index], status: .unmatched(.noResults))
        }
    }

    private static func matchSingleTrack(
        index: Int,
        track: SpotifyTrack,
        timeout: Duration,
        search: @escaping @Sendable (String) async throws -> [Song]
    ) async -> SpotifyMatchedTrack {
        let queries = searchQueries(for: track)
        guard !queries.isEmpty else {
            return SpotifyMatchedTrack(index: index, source: track, status: .unmatched(.noResults))
        }

        enum RaceOutcome: Sendable {
            case completed(SpotifyMatchStatus)
            case timedOut
            case parentCancelled
        }

        let outcome = await withTaskGroup(of: RaceOutcome.self) { group in
            group.addTask {
                do {
                    var candidates: [Song] = []
                    for query in queries {
                        try Task.checkCancellation()
                        let found = try await search(query)
                        if !found.isEmpty {
                            candidates = found
                            break
                        }
                    }
                    return .completed(classifyMatch(for: track, among: candidates))
                } catch is CancellationError {
                    return .parentCancelled
                } catch {
                    return .completed(.unmatched(.lookupFailed(error.localizedDescription)))
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                    return .timedOut
                } catch {
                    return .parentCancelled
                }
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            return first
        }

        switch outcome {
        case .completed(let status):
            return SpotifyMatchedTrack(index: index, source: track, status: status)
        case .timedOut:
            return SpotifyMatchedTrack(index: index, source: track, status: .unmatched(.timedOut))
        case .parentCancelled:
            return SpotifyMatchedTrack(index: index, source: track, status: .unmatched(.noResults))
        }
    }

    public static func classifyMatch(for track: SpotifyTrack, among candidates: [Song]) -> SpotifyMatchStatus {
        guard !candidates.isEmpty else { return .unmatched(.noResults) }

        var bestByID: [String: (song: Song, score: Int, order: Int)] = [:]
        for (order, candidate) in candidates.enumerated() {
            guard !LocalBrowseID.isLocal(candidate.videoId),
                let score = scoreCandidate(candidate, for: track),
                score >= minimumCandidateScore
            else { continue }
            if let existing = bestByID[candidate.videoId] {
                if score > existing.score {
                    bestByID[candidate.videoId] = (candidate, score, existing.order)
                }
            } else {
                bestByID[candidate.videoId] = (candidate, score, order)
            }
        }

        let ranked = bestByID.values.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.order < rhs.order
        }

        guard let top = ranked.first else {
            return .unmatched(.lowConfidence)
        }

        if top.score < confidentScoreThreshold {
            return .ambiguous(Array(ranked.prefix(5).map(\.song)), topScore: top.score)
        }

        if ranked.count >= 2, (top.score - ranked[1].score) <= ambiguityScoreMargin {
            let close = ranked.filter { (top.score - $0.score) <= ambiguityScoreMargin }.prefix(5).map(\.song)
            return .ambiguous(Array(close), topScore: top.score)
        }

        return .matched(top.song, score: top.score)
    }

    public static func scoreCandidate(_ candidate: Song, for track: SpotifyTrack) -> Int? {
        let wantedTitle = parseTitle(track.title, artist: track.artist)
        let gotTitle = parseTitle(candidate.title, artist: candidate.artist)
        guard !wantedTitle.core.isEmpty, !gotTitle.core.isEmpty else { return nil }
        guard wantedTitle.versions == gotTitle.versions else { return nil }

        let titleScore: Int
        if wantedTitle.core == gotTitle.core {
            titleScore = 45
        } else {
            let wantSet = Set(wantedTitle.words)
            let gotSet = Set(gotTitle.words)
            if wantSet.isSubset(of: gotSet) || gotSet.isSubset(of: wantSet) {
                titleScore = 25
            } else {
                let unionCount = wantSet.union(gotSet).count
                let overlap = unionCount > 0 ? Double(wantSet.intersection(gotSet).count) / Double(unionCount) : 0
                guard overlap >= 0.5 else { return nil }
                titleScore = 15
            }
        }

        let artistPoints = scoreArtists(wanted: track.artists, fallbackCredit: track.artist, got: candidate.artist)

        let durationPoints: Int
        if let wantSec = track.durationSeconds, candidate.durationMillis > 0 {
            let gotSec = candidate.durationMillis / 1_000
            let diff = abs(wantSec - gotSec)
            if diff <= 3 {
                durationPoints = 25
            } else if diff <= 10 {
                durationPoints = 15
            } else if diff <= 30 {
                durationPoints = 5
            } else if diff <= 60 {
                durationPoints = -15
            } else if diff <= 90, wantedTitle.core == gotTitle.core, artistPoints >= 20 {
                durationPoints = -25
            } else {
                return nil
            }
        } else {
            durationPoints = 0
        }

        let albumPoints = scoreAlbums(track.album, candidate.albumName)
        let explicitPoints: Int
        if let wantExplicit = track.isExplicit, let gotExplicit = candidate.isExplicit {
            explicitPoints = wantExplicit == gotExplicit ? 5 : -5
        } else {
            explicitPoints = 0
        }

        return titleScore + artistPoints + durationPoints + albumPoints + explicitPoints
    }

    private static func parseTitle(_ raw: String, artist: String) -> TitleParts {
        var versions = Set<String>()
        var text = raw

        for _ in 0..<3 {
            guard let inner = bracketedPattern.firstGroup(in: text),
                let full = bracketedPattern.firstMatch(in: text)
            else { break }
            classifySegment(TrackMatchScoring.normalizedFolded(inner), into: &versions)
            text = text.replacingOccurrences(of: full, with: " ")
        }
        if let open = text.firstIndex(where: { $0 == "(" || $0 == "[" }) {
            classifySegment(TrackMatchScoring.normalizedFolded(String(text[open...])), into: &versions)
            text = String(text[..<open])
        }

        for _ in 0..<3 {
            guard let separator = dashPattern.firstMatch(in: text),
                let range = text.range(of: separator)
            else { break }
            let head = String(text[..<range.lowerBound])
            let tail = String(text[range.upperBound...])
            if isArtistHead(TrackMatchScoring.normalizedFolded(head), artist: artist) {
                classifySegment(TrackMatchScoring.normalizedFolded(head), into: &versions)
                text = tail
            } else {
                classifySegment(TrackMatchScoring.normalizedFolded(tail), into: &versions)
                text = head
            }
        }

        if let feat = mainTitleFeaturingPattern.firstMatch(in: text) {
            text = text.replacingOccurrences(of: feat, with: " ")
        }
        var displayWords =
            text
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .map { $0.trimmedText }
            .filter { !$0.isEmpty }
        while displayWords.count > 1, let last = displayWords.last,
            trailingNoise.contains(
                TrackMatchScoring.normalizedFolded(last.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)))
        {
            displayWords.removeLast()
        }
        let foldedForCore = TrackMatchScoring.normalizedFolded(text).replacingOccurrences(of: "&", with: " and ")
        var words = TrackMatchScoring.alphanumericWords(in: foldedForCore).filter { $0 != "and" }
        while words.count > 1, let last = words.last, trailingNoise.contains(last) {
            words.removeLast()
        }
        return TitleParts(
            displayWords: displayWords,
            words: words,
            core: words.joined(),
            versions: versions.sorted()
        )
    }

    private static func classifySegment(_ segment: String, into versions: inout Set<String>) {
        let subsegments = segment.components(separatedBy: CharacterSet(charactersIn: "-–—,|/"))
        for rawPiece in subsegments {
            var piece = rawPiece
            if let feat = segmentFeaturingPattern.firstMatch(in: piece) {
                piece = piece.replacingOccurrences(of: feat, with: " ")
            }
            let words = TrackMatchScoring.alphanumericWords(in: piece)
            guard !words.isEmpty else { continue }
            if neutralSegments.contains(words.joined()) { continue }
            if words.allSatisfy({ neutralSegments.contains($0) || $0.allSatisfy(\.isNumber) }) { continue }

            var filteredWords: [String] = []
            var index = 0
            while index < words.count {
                if index + 1 < words.count && neutralSegments.contains(words[index] + words[index + 1]) {
                    index += 2
                    continue
                }
                filteredWords.append(words[index])
                index += 1
            }

            for word in filteredWords where versionWords.contains(word) {
                versions.insert(word)
            }
        }
    }

    private static func isArtistHead(_ text: String, artist: String) -> Bool {
        let headWords = TrackMatchScoring.alphanumericWords(in: text)
        let artistWords = Set(TrackMatchScoring.alphanumericWords(in: TrackMatchScoring.normalizedFolded(artist)))
        guard !headWords.isEmpty, !artistWords.isEmpty else { return false }
        return headWords.allSatisfy { artistWords.contains($0) }
    }

    private static func scoreArtists(wanted: [String], fallbackCredit: String, got: String) -> Int {
        let wantNames = TrackMatchScoring.artistTokens(
            from: wanted.isEmpty ? TrackMatchScoring.splitArtists(fallbackCredit) : wanted)
        let gotNames = TrackMatchScoring.artistTokens(from: TrackMatchScoring.splitArtists(got))
        if wantNames.isEmpty || gotNames.isEmpty { return 0 }
        if wantNames == gotNames { return 30 }
        if wantNames.contains(where: { want in
            gotNames.contains { TrackMatchScoring.sameArtistName(want, $0) }
        }) {
            return 20
        }
        let wantWords = Set(wantNames.flatMap { $0 })
        let gotWords = Set(gotNames.flatMap { $0 })
        if !wantWords.isDisjoint(with: gotWords) { return 5 }
        return -25
    }

    private static func scoreAlbums(_ wanted: String?, _ got: String?) -> Int {
        guard let want = normalizeAlbum(wanted), let have = normalizeAlbum(got) else { return 0 }
        if want == have { return 20 }
        if want.contains(have) || have.contains(want) { return 10 }
        return 0
    }

    private static func normalizeAlbum(_ value: String?) -> String? {
        guard let value = nonEmpty(value) else { return nil }
        var text = TrackMatchScoring.normalizedFolded(value)
        for _ in 0..<3 {
            guard let full = bracketedPattern.firstMatch(in: text) else { break }
            text = text.replacingOccurrences(of: full, with: " ")
        }
        let words = TrackMatchScoring.alphanumericWords(in: text).filter { !albumNoiseWords.contains($0) }
        return words.isEmpty ? nil : words.joined()
    }
}
