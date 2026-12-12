import AudioCache
import BitChordCore
import Downloads
import Foundation

/// A segmented stream as one file, for the audio cache.
///
/// A playlist stream (HLS, or a source's DASH manifest converted to one: an add-on's lossless and
/// Dolby Atmos) used to be handed to AVFoundation, which fetches the segments itself, outside the
/// cache. So it was downloaded again on every play, never read ahead, and never there with no
/// connection. Android's player cache holds those segments; this is the iOS counterpart.
///
/// An fMP4 playlist's init segment followed by each segment's `moof`/`mdat` *is* a fragmented MP4
/// file (what Downloads saves a package as). This lays that file out without fetching it: the init
/// segment in hand, and for every media segment its size and where its `moof` starts, learned from
/// one small ranged request each. The cache then asks for byte ranges of the file, each range is
/// fetched from the segment it falls in, and what arrives is written to disk as the track plays —
/// once. From the next play on the track is on disk: at once, at this quality, offline too.
///
/// A segment's bytes go on as they arrive. AVPlayer reads every fragment's `moof` across the file
/// before it starts, so bytes held until a whole slice landed could mean it never started (measured
/// at 2 Mbps). A read that stops making progress is cut and asked again from the byte reached:
/// what it brought is already on its way to the disk and isn't downloaded twice.
struct SegmentedAudioSource: AudioRangeDataSource {

    let initialization: Data
    let parts: [Part]
    let headers: [String: String]
    let fetch: Fetch
    let readSegment: ReadSegment
    let stallTimer: StallTimer
    /// The whole length, from the playlist: AVFoundation can't tell it from a fragmented file's
    /// opening (neither `mehd`, a `sidx` nor an edit list moves it: measured on CI), so it
    /// knows only the fragments it has read — 0:24 of a 3:07 song still arriving. The player
    /// shows this instead meanwhile.
    let knownDuration: TimeInterval?
    /// The length the cache recorded for the entry being filled (``expectContentLength(_:)``):
    /// an add-on can answer one track with its Atmos mix one time and its FLAC the next, under the
    /// same entry, and the two must never be spliced.
    let expected = LockedLength()
    /// How a copy whose segment links went stale mid-read (refused, or past the stream's expiry)
    /// is found again, as an HTTP copy's URL is. Nil: a refused segment fails the read.
    var refresh: Refresh?
    /// The segment links reads use: the layout's own until ``refresh`` replaces them.
    var links: Links

    /// Without `readSegment`, each read is `fetch`'s, handed over whole.
    init(
        initialization: Data, parts: [Part], headers: [String: String], fetch: @escaping Fetch,
        readSegment: ReadSegment? = nil,
        stallTimer: @escaping StallTimer = SegmentedAudioSource.waitOutStallWindow, knownDuration: TimeInterval? = nil
    ) {
        self.initialization = initialization
        self.parts = parts
        self.headers = headers
        self.fetch = fetch
        let whole: ReadSegment = { url, headers, range, deliver in
            let data = try await fetch(url, headers, range).data
            deliver(data)
        }
        self.readSegment = readSegment ?? whole
        self.stallTimer = stallTimer
        self.knownDuration = knownDuration
        self.links = Links(Links.State(parts: parts, headers: headers, expiresAt: nil))
    }

    /// How much of each segment's opening is read to find its `moof`: `styp` and `sidx` together
    /// are well under a hundred bytes.
    static let headBytes: Int64 = 1_024
    /// How many segments are sized at once. High on purpose: the requests are a kilobyte each and
    /// share one HTTP/2 connection, so a four-minute track's sixty-odd segments are sized in about
    /// a round trip rather than eight — the start waits on this.
    static let concurrency = 64
    /// How long a segment's read gets to show progress. A new request gets past a stuck answer (one
    /// segment sat at 1.75 MB of 2.54 MB for five minutes while the next arrived in under a second),
    /// and it costs a round trip, so this is short: 10 s is a long gap for a player waiting
    /// on its first audio, and long enough for a slow first byte on a busy link.
    static let stallWindow: Duration = .seconds(10)
    /// What a window has to bring or the read is cut: 16 kB/s, 128 kbps. URLSession's limit is 30 s
    /// between bytes, which a trickle never reaches. Fixed rather than a share of the stream's
    /// bitrate: an add-on's segmented copies are lossless or Atmos, several times this, and a
    /// hi-res copy's share could exceed a link that is merely slow. Cut on such a link, a read loses
    /// a round trip and nothing it received.
    static let stallFloorBytes: Int64 = 160 * 1_024
    /// How many times one slice's read is cut before it fails as timed out. Three windows bringing
    /// nothing are the 30 s URLSession gave a dead read, so a dead link fails no later than before.
    /// The loader's retries then carry on from the byte reached (`serveBytes`).
    static let maxCuts = 2
    static let waitOutStallWindow: StallTimer = { try await Task.sleep(for: SegmentedAudioSource.stallWindow) }

}

extension SegmentedAudioSource {
    /// One media segment's place in the file.
    struct Part: Hashable, Sendable {
        let url: URL
        /// Bytes at the segment's start that are left out (`styp`, `sidx`: they describe the
        /// segment as a file of its own and mean nothing mid-stream).
        let skip: Int64
        /// Bytes of the segment that are in the file.
        let length: Int64
        /// Where they start in the file.
        let offset: Int64
    }

    /// One ranged request: the bytes, and the resource's whole size when the answer states it.
    /// A refusal throws ``AudioCacheError/httpStatus(_:url:)``. What a layout is made from.
    typealias Fetch =
        @Sendable (_ url: URL, _ headers: [String: String], _ range: Range<Int64>?) async throws -> (
            data: Data, total: Int64?
        )
    /// One ranged request for a segment's audio: `deliver` gets the bytes as they arrive, in order
    /// from the range's start and none past its end. Returning having delivered fewer means the
    /// answer ended early. A refusal throws ``AudioCacheError/httpStatus(_:url:)``. Cancelled, it
    /// stops the request and returns or throws at once.
    typealias ReadSegment =
        @Sendable (
            _ url: URL, _ headers: [String: String], _ range: Range<Int64>,
            _ deliver: @escaping @Sendable (Data) -> Void
        ) async throws -> Void
    /// Returns when one stall window has passed; throws when cancelled.
    typealias StallTimer = @Sendable () async throws -> Void
    /// The stream found again and laid out afresh (see ``refreshing(_:expiresAt:)``).
    typealias Refresh = @Sendable () async throws -> SegmentedAudioSource

    /// This layout, read with links that expire at `expiresAt` and are found again through
    /// `refresh` once refused or expired.
    func refreshing(_ refresh: Refresh?, expiresAt: Date?) -> SegmentedAudioSource {
        var copy = self
        copy.refresh = refresh
        copy.links = Links(Links.State(parts: parts, headers: headers, expiresAt: expiresAt))
        return copy
    }

    var contentLength: Int64 { parts.last.map { $0.offset + $0.length } ?? Int64(initialization.count) }

    var statedContentLength: Int64? { contentLength }

    /// Whether `stream` is a playlist rather than one file.
    static func handles(_ stream: ResolvedStream) -> Bool {
        stream.isHLS || stream.url.scheme == "bitchord-hls"
    }

    /// Lays `stream` out. Throws for a playlist that isn't fMP4 segments at whole URLs (MPEG-TS,
    /// encrypted, byte-range), or whose server doesn't answer ranges: the caller plays those the
    /// old way.
    static func make(
        _ stream: ResolvedStream,
        playlistText: @Sendable (URL, [String: String]) async throws -> String,
        fetch: @escaping Fetch,
        readSegment: ReadSegment? = nil,
        stallTimer: @escaping StallTimer = SegmentedAudioSource.waitOutStallWindow
    ) async throws -> SegmentedAudioSource {
        var url = stream.url
        var urls: [URL] = []
        var durations: [Double] = []
        // One level of indirection at most: a master playlist names media playlists.
        for _ in 0..<2 where urls.isEmpty {
            let text = try await playlistText(url, stream.headers)
            switch try StreamPackage.parse(playlist: text, base: url) {
            case .segments(let found):
                urls = found
                durations = segmentSeconds(text)
            case .variant(let next): url = next
            }
        }
        guard urls.count > 1 else { throw SegmentedSourceError.unsupported("no segments") }
        let headers = stream.headers
        let initialization = try await fetch(urls[0], headers, nil).data
        // Checked the way the package saver checks it: a `moov`, and not MPEG-TS.
        _ = try StreamPackage.flatten(initialization, isInitialization: true)

        let media = Array(urls.dropFirst())
        var measured = [(skip: Int64, length: Int64)?](repeating: nil, count: media.count)
        try await withThrowingTaskGroup(of: (Int, Int64, Int64).self) { group in
            var next = 0
            func add() {
                guard next < media.count else { return }
                let index = next
                next += 1
                group.addTask {
                    let head = try await fetch(media[index], headers, 0..<headBytes)
                    guard let total = head.total, total > 0 else {
                        throw SegmentedSourceError.unsupported("a segment's size isn't stated")
                    }
                    let skip = try moofOffset(in: head.data)
                    return (index, skip, total - skip)
                }
            }
            for _ in 0..<concurrency { add() }
            while let (index, skip, length) = try await group.next() {
                measured[index] = (skip, length)
                add()
            }
        }
        let sizes = try measured.map { measure -> (skip: Int64, length: Int64) in
            guard let measure, measure.length > 0 else { throw SegmentedSourceError.unsupported("an empty segment") }
            return measure
        }
        var parts: [Part] = []
        var offset = Int64(initialization.count)
        for (index, size) in sizes.enumerated() {
            parts.append(Part(url: media[index], skip: size.skip, length: size.length, offset: offset))
            offset += size.length
        }
        // The playlist's figure when it states every segment's (a repeated URL is fetched once, a
        // tag may not parse), failing that the track's.
        let seconds = durations.count == media.count ? durations.reduce(0, +) : 0
        let known = seconds > 0 ? seconds : stream.durationSeconds.map(TimeInterval.init)
        return SegmentedAudioSource(
            initialization: initialization, parts: parts, headers: headers, fetch: fetch, readSegment: readSegment,
            stallTimer: stallTimer, knownDuration: known)
    }

    /// Each media segment's length from its `#EXTINF`, in playlist order.
    static func segmentSeconds(_ text: String) -> [Double] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.hasPrefix("#EXTINF:") else { return nil }
            return Double(line.dropFirst(8).prefix { $0 != "," }.trimmingCharacters(in: .whitespaces))
        }
    }

    /// Where the first `moof` starts in a segment's opening bytes.
    static func moofOffset(in head: Data) throws -> Int64 {
        let bytes = [UInt8](head)
        var offset = 0
        while offset + 8 <= bytes.count {
            let size =
                Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8
                | Int(bytes[offset + 3])
            if bytes[offset + 4...offset + 7].elementsEqual("moof".utf8) { return Int64(offset) }
            // A 64-bit or open-ended box before the first fragment: not a shape this reads.
            guard size >= 8 else { break }
            offset += size
        }
        throw SegmentedSourceError.unsupported("no moof in a segment's first \(bytes.count) bytes")
    }

    // MARK: AudioRangeDataSource

    func expectContentLength(_ length: Int64?) {
        expected.value = length
    }

    func contentInfo() async throws -> AudioContentInfo {
        AudioContentInfo(contentLength: contentLength, mimeType: "audio/mp4")
    }

    func read(_ range: Range<Int64>) async throws -> Data {
        var out = Data()
        for try await piece in stream(range) { out.append(piece) }
        return out
    }

    func stream(_ range: Range<Int64>) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if let expected = expected.value, expected != contentLength {
                        throw AudioCacheError.contentChanged(key: nil, expected: expected, actual: contentLength)
                    }
                    let wanted = range.clamped(to: 0..<contentLength)
                    let opening = wanted.clamped(to: 0..<Int64(initialization.count))
                    if !opening.isEmpty {
                        continuation.yield(
                            initialization.subdata(in: Int(opening.lowerBound)..<Int(opening.upperBound)))
                    }
                    for index in parts.indices
                    where parts[index].offset < wanted.upperBound
                        && parts[index].offset + parts[index].length > wanted.lowerBound
                    {
                        // Found again at most once per segment for a refusal, as an HTTP copy is
                        // once per range, and apart from that once for links past their expiry: as
                        // for an HTTP copy, links renewed for their expiry can still be refused.
                        var renewedForExpiry = false
                        var renewedForRefusal = false
                        let slice = wanted.clamped(
                            to: parts[index].offset..<(parts[index].offset + parts[index].length))
                        let progress = ReadProgress()
                        let started = ContinuousClock.now
                        var cuts = 0
                        while progress.arrived < Int64(slice.count) {
                            try Task.checkCancellation()
                            var current = links.state
                            if refresh != nil, !renewedForExpiry, current.isExpired {
                                renewedForExpiry = true
                                current = try await renew(from: current)
                            }
                            let part = current.parts[index]
                            let before = progress.arrived
                            // Only what hasn't arrived: never the bytes an earlier attempt brought.
                            let start = slice.lowerBound + before - part.offset + part.skip
                            let end = slice.upperBound - part.offset + part.skip
                            let rest = start..<end
                            do {
                                try await readWatching(part.url, current.headers, rest, progress) {
                                    continuation.yield($0)
                                }
                                // A cancelled read ends quietly, which mustn't pass for an early end.
                                try Task.checkCancellation()
                                // An answer that ended early is asked for the rest; one that brought
                                // nothing never will.
                                guard progress.arrived > before else {
                                    throw SegmentedSourceError.unsupported(
                                        "a segment answered \(before) of \(slice.count) bytes")
                                }
                            } catch is StalledRead {
                                cuts += 1
                                let reached = slice.lowerBound + progress.arrived
                                guard cuts <= Self.maxCuts else {
                                    TrackLog.d(
                                        "AudioCache",
                                        """
                                        segment \(index) stalled at \(reached) of [\(slice.lowerBound),\
                                         \(slice.upperBound)); giving up after \(Self.maxCuts) cuts
                                        """
                                    )
                                    throw URLError(.timedOut)
                                }
                                TrackLog.d(
                                    "AudioCache",
                                    """
                                    segment \(index) stalled at \(reached) of [\(slice.lowerBound),\
                                     \(slice.upperBound)); cut \(cuts) of \(Self.maxCuts), asking for the rest
                                    """
                                )
                            } catch AudioCacheError.httpStatus(let code, _)
                                where refresh != nil && !renewedForRefusal
                                && HTTPAudioSource.refusalCodes.contains(code)
                            {
                                TrackLog.d("AudioCache", "segment \(index) refused (\(code)); finding the stream again")
                                renewedForRefusal = true
                                _ = try await renew(from: current)
                            }
                        }
                        if cuts > 0 {
                            TrackLog.d(
                                "AudioCache",
                                """
                                segment \(index) [\(slice.lowerBound), \(slice.upperBound)) arrived after\
                                 \(cuts) \(cuts == 1 ? "cut" : "cuts"), \(TrackLog.ms(since: started))ms
                                """
                            )
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
