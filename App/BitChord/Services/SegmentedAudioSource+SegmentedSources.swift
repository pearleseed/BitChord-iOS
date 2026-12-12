import AudioCache
import BitChordCore
import Downloads
import Foundation

/// The laid-out sources for the streams in play, so a stream opened twice (an upgrade's silent
/// proof, then its swap; a retry) is sized once.
final class SegmentedSources: @unchecked Sendable {
    let lock = NSLock()
    /// By stream URL, for as long as the stream itself is used (``ReadAheadStreams/freshness``):
    /// an upgrade's silent proof and its swap open the same stream seconds apart, and a skip to a
    /// track read ahead minutes earlier plays the stream read-ahead found, so it is laid out once.
    /// Keyed by the playlist's text too: a converted playlist keeps its URL when it is rewritten
    /// with fresh segment links or another representation (the Atmos switch changed), and a layout
    /// must not outlive the links it was made from. Never past the expiry of the stream it was
    /// made from either, as for ``ReadAheadStreams``. Its age counts from when it started, not from
    /// when it landed: the links in it are no younger for having taken long to size.
    private var building:
        [Layout: (
            task: Task<SegmentedAudioSource?, Never>, at: ContinuousClock.Instant, stream: ResolvedStream, token: UUID
        )] = [:]
    private struct Layout: Hashable {
        let url: URL
        let playlist: String?
    }
    static let reuseFor: Duration = .seconds(ReadAheadStreams.freshness)
    /// Longest a start waits for the layout before playing the stream the old way. Only the wait
    /// ends here: the layout goes on and is kept. On a saturated link one can take longer than this,
    /// and cancelled, it started again from nothing at each open and never landed.
    static let layoutDeadline: Duration = .seconds(8)
    /// How often a row nobody is listening to yet looks at whether somebody has started to.
    private static let listeningPoll: Duration = .milliseconds(150)
    let playlistText: @Sendable (URL, [String: String]) async throws -> String
    let fetch: SegmentedAudioSource.Fetch
    let readSegment: SegmentedAudioSource.ReadSegment?
    let stallTimer: SegmentedAudioSource.StallTimer
    let now: @Sendable () -> ContinuousClock.Instant
    private let deadline: Duration

    init(
        playlistText: @escaping @Sendable (URL, [String: String]) async throws -> String,
        fetch: @escaping SegmentedAudioSource.Fetch,
        readSegment: SegmentedAudioSource.ReadSegment? = nil,
        stallTimer: @escaping SegmentedAudioSource.StallTimer = SegmentedAudioSource.waitOutStallWindow,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
        layoutDeadline: Duration = SegmentedSources.layoutDeadline
    ) {
        self.playlistText = playlistText
        self.fetch = fetch
        self.readSegment = readSegment
        self.stallTimer = stallTimer
        self.now = now
        self.deadline = layoutDeadline
    }

    /// Over HTTP, with converted playlists read through `localPlaylist`.
    convenience init(
        session: URLSession, localPlaylist: @escaping @Sendable (URL) -> String?,
        stallTimer: @escaping SegmentedAudioSource.StallTimer = SegmentedAudioSource.waitOutStallWindow
    ) {
        @Sendable func request(_ url: URL, _ headers: [String: String], _ range: Range<Int64>?) -> URLRequest {
            var request = URLRequest(url: url)
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            if let range {
                request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
                if request.value(forHTTPHeaderField: "Accept-Encoding") == nil {
                    // Byte offsets must mean bytes of the file, not of a compressed transfer.
                    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                }
            }
            return request
        }
        self.init(
            playlistText: { url, headers in
                if let local = localPlaylist(url) { return local }
                let (data, response) = try await session.data(for: request(url, headers, nil))
                guard (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0) else {
                    throw URLError(.badServerResponse)
                }
                return String(repairingUTF8: data)
            },
            fetch: { url, headers, range in
                let (data, response) = try await session.data(for: request(url, headers, range))
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                // A refusal by status, which says the segment's link went stale (see `stream(_:)`).
                guard (200..<300).contains(http.statusCode) else {
                    throw AudioCacheError.httpStatus(http.statusCode, url: url)
                }
                guard let range else { return (data, Int64(data.count)) }
                if http.statusCode == 206 {
                    // "bytes 0-1023/52311": the size after the slash.
                    let total = http.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap {
                        Int64($0)
                    }
                    return (data, total)
                }
                // The server ignored the range and sent the whole segment.
                let whole = Int64(data.count)
                let slice = range.clamped(to: 0..<whole)
                return (data.subdata(in: Int(slice.lowerBound)..<Int(slice.upperBound)), whole)
            },
            readSegment: { url, headers, range, deliver in
                // How HTTPAudioSource streams a range. Ending this loop cancels the request.
                var unwanted: Int64 = 0
                var left = Int64(range.count)
                for try await event in HTTPAudioSource.events(for: request(url, headers, range), session: session) {
                    switch event {
                    case .response(let http):
                        // A refusal by status, which says the segment's link went stale (see `stream(_:)`).
                        guard (200..<300).contains(http.statusCode) else {
                            throw AudioCacheError.httpStatus(http.statusCode, url: url)
                        }
                        // A captive portal's page is not this segment, and must not reach the disk.
                        if HTTPAudioSource.isWebPage(http) {
                            throw AudioCacheError.badResponse(
                                "a web page, not audio (a captive portal?) from \(url.host() ?? "a segment")")
                        }
                        if http.statusCode == 206 {
                            guard
                                HTTPAudioSource.parseContentRange(
                                    http.value(forHTTPHeaderField: "Content-Range") ?? "")?.start == range.lowerBound
                            else {
                                throw AudioCacheError.badResponse(
                                    "a segment's answer doesn't start at \(range.lowerBound)")
                            }
                        } else {
                            // The server ignored the range and is sending the whole segment.
                            unwanted = range.lowerBound
                            if unwanted > 0 {
                                TrackLog.d(
                                    "AudioCache",
                                    "a segment's server ignored its range: \(unwanted) bytes downloaded again")
                            }
                        }
                    case .data(let raw):
                        let dropped = min(unwanted, Int64(raw.count))
                        unwanted -= dropped
                        let piece = raw.dropFirst(Int(dropped)).prefix(Int(left))
                        if !piece.isEmpty {
                            left -= Int64(piece.count)
                            deliver(Data(piece))
                        }
                        if left == 0 { return }
                    }
                }
            }, stallTimer: stallTimer)
    }

    /// The laid-out source for `stream`, or nil when it can't be one file (the caller plays it as
    /// a playlist, uncached, as before). With `refresh`, links refused or past the stream's expiry
    /// mid-read are found again: the stream resolved and laid out anew, and the read resumed where
    /// it was if the layout is the same (see ``SegmentedAudioSource/refreshing(_:expiresAt:)``).
    ///
    /// ``layoutDeadline`` counts from when `listening` says somebody is waiting to hear the stream.
    /// Until then the wait lasts as long as the layout does: an open settled on the playlist stays
    /// on it for the whole play, however soon the layout lands after it.
    func source(
        for stream: ResolvedStream, refresh: HTTPAudioSource.Resolver? = nil,
        listening: @Sendable () async -> Bool = { true }
    ) async -> SegmentedAudioSource? {
        guard let source = await layout(for: stream, listening: listening) else { return nil }
        var again: SegmentedAudioSource.Refresh?
        if let refresh {
            again = {
                let fresh = try await refresh()
                // Laid out anew even under the same key: a remote playlist keeps its URL when only
                // the segment links inside it are signed again, and the layout kept for it holds the
                // links that just went stale.
                guard SegmentedAudioSource.handles(fresh), let source = await self.layout(for: fresh, reuse: false)
                else {
                    throw SegmentedSourceError.unsupported("the stream found again can't be laid out")
                }
                return source.refreshing(nil, expiresAt: fresh.expiresAt)
            }
        }
        return source.refreshing(again, expiresAt: stream.expiresAt)
    }

    func layout(
        for stream: ResolvedStream, reuse: Bool = true, listening: @Sendable () async -> Bool = { true }
    ) async -> SegmentedAudioSource? {
        // A converted playlist is a file on this device, rewritten in place: read now (at no cost)
        // to tell a rewrite from the one laid out, and handed to the layout so it isn't read twice.
        // A remote playlist is keyed by its URL alone, which a fresh resolution signs anew.
        let playlistText = self.playlistText
        let text = stream.url.scheme == "bitchord-hls" ? try? await playlistText(stream.url, stream.headers) : nil
        let layout = Layout(url: stream.url, playlist: text)
        let task: Task<SegmentedAudioSource?, Never> = lock.withLock {
            let now = self.now()
            building = building.filter { now - $0.value.at < Self.reuseFor && !$0.value.stream.isExpired() }
            if reuse, let running = building[layout] { return running.task }
            let fetch = self.fetch
            let readSegment = self.readSegment
            let stallTimer = self.stallTimer
            let token = UUID()
            // Its own task, which no waiter's deadline or skip cancels.
            let task = Task<SegmentedAudioSource?, Never> {
                let started = ContinuousClock.now
                do {
                    let source = try await SegmentedAudioSource.make(
                        stream,
                        playlistText: { url, headers in
                            if url == stream.url, let text { return text }
                            return try await playlistText(url, headers)
                        }, fetch: fetch, readSegment: readSegment, stallTimer: stallTimer)
                    TrackLog.d(
                        "AudioCache",
                        "segmented stream laid out: \(source.parts.count) segments, \(source.contentLength) bytes, "
                            + "\(TrackLog.ms(since: started))ms")
                    return source
                } catch {
                    TrackLog.d("AudioCache", "segmented stream plays uncached: \(error)")
                    // A failure isn't remembered: the next open tries again.
                    self.lock.withLock {
                        if self.building[layout]?.token == token { self.building[layout] = nil }
                    }
                    return nil
                }
            }
            building[layout] = (task, now, stream, token)
            return task
        }
        return await waited(for: task, listening: listening)
    }

    /// What `task` lands on, or nil once somebody has been listening for ``deadline`` (or the caller
    /// is cancelled). Only this wait ends: the layout runs on for the next open.
    private func waited(
        for task: Task<SegmentedAudioSource?, Never>, listening: @Sendable () async -> Bool
    ) async
        -> SegmentedAudioSource?
    {
        let landed = { @Sendable () async -> SegmentedAudioSource?? in .some(await task.value) }
        while !Task.isCancelled, await !listening() {
            if let answer = await withDeadline(Self.listeningPoll, landed) { return answer }
        }
        let started = ContinuousClock.now
        if let answer = await withDeadline(deadline, landed) { return answer }
        if !Task.isCancelled {
            TrackLog.d(
                "AudioCache",
                """
                segmented stream plays uncached after \(TrackLog.ms(since: started))ms; its layout goes\
                 on for the next open
                """
            )
        }
        return nil
    }
}
