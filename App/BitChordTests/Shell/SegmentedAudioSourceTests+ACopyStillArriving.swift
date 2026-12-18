import AVFoundation
import AudioCache
import BitChordCore
import XCTest

@testable import BitChord

extension SegmentedAudioSourceTests {

    /// AVFoundation can't tell a fragmented file's length from its opening (neither `mehd`, a
    /// `sidx` nor an edit list moved it on CI), so it counted only the fragments it had read: 0:24
    /// of a 3:07 song still arriving. The engine, and so the seek bar, shows the playlist's length.
    @MainActor
    func testACopyStillArrivingShowsThePlaylistsLength() async throws {
        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let harness = PlayerHarness(test: self, cache: cache)
        let seconds = 38.0
        let copy = try await fragmentedHLS(
            of: TestAudio.tone(seconds: seconds, in: harness.directory, name: "arrivingBody"), every: 4)
        let count = copy.bodies.count - 1
        // Every segment 4 s but a shorter last one, as a converted DASH manifest states them.
        var text =
            "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:4\n#EXT-X-MAP:URI=\"https://cdn.example/init.mp4\"\n"
        for index in 0..<count {
            text +=
                """
                #EXTINF:\(index < count - 1 ? 4 : seconds - 4 * Double(count - 1)),\nhttps://\
                cdn.example/seg\(index).m4s\n
                """
        }
        let playlist = text + "#EXT-X-ENDLIST\n"
        let bodies = copy.bodies
        // Only the opening arrives: past the first segment, audio never comes.
        harness.factory.segmented = SegmentedSources(
            playlistText: { _, _ in playlist },
            fetch: { url, _, range in
                guard let body = bodies[url.lastPathComponent] else { throw URLError(.fileDoesNotExist) }
                if let range, range != 0..<SegmentedAudioSource.headBytes, url.lastPathComponent != "seg0.m4s" {
                    try await SyncSignal().wait()
                }
                let slice = (range ?? 0..<Int64(body.count)).clamped(to: 0..<Int64(body.count))
                return (body.subdata(in: Int(slice.lowerBound)..<Int(slice.upperBound)), Int64(body.count))
            })
        harness.resolver.serve(
            "arriving01", from: URL(string: "bitchord-hls://playlist/arriving01.m3u8")!,
            format: StreamFormat(codec: "flac"))

        harness.player.play([Song(videoId: "arriving01", title: "Arriving", artist: "Artist")], startAt: 0)

        await waitUntil("the playlist's length shows with only the opening there", timeout: 20) {
            abs(harness.engine.duration - seconds) < 0.01
        }
    }

    /// A skip to a track read ahead minutes earlier plays the stream read-ahead found, and its
    /// layout is still there: not made again (it took 1.4 s in a logged run).
    func testALayoutAskedForAgainThreeMinutesLaterIsReused() async throws {
        let log = RequestLog()
        let clock = Locked(ContinuousClock.now)
        let current = Locked(playlist)
        let sources = SegmentedSources(
            playlistText: { _, _ in current.value }, fetch: server(bodies, log: log), now: { clock.value })
        var layouts: Int { log.requests(for: "init.mp4").count }

        let first = await sources.source(for: stream)
        clock.value = clock.value.advanced(by: .seconds(180))
        let again = await sources.source(for: stream)

        XCTAssertNotNil(first)
        XCTAssertEqual(again?.parts, first?.parts)
        XCTAssertEqual(layouts, 1, "laid out once")

        // The converted playlist rewritten in place, same URL, with fresh segment links.
        current.value = playlist.replacingOccurrences(of: ".m4s", with: ".m4s?token=fresh")
        let fresh = await sources.source(for: stream)
        XCTAssertEqual(layouts, 2, "a rewritten playlist is laid out afresh")
        XCTAssertEqual(fresh?.parts.first?.url.query, "token=fresh")

        clock.value = clock.value.advanced(by: .seconds(301))
        _ = await sources.source(for: stream)
        XCTAssertEqual(layouts, 3, "past the stream's five minutes it is laid out afresh")
    }

    /// A link too slow to size the copy by the deadline: each segment's head read is held until
    /// `open`. Cancelled, a held read throws, as URLSession's does (`-999`).
    private func holdingHeads(
        _ serve: @escaping SegmentedAudioSource.Fetch, until open: Locked<Bool>
    ) -> SegmentedAudioSource.Fetch {
        { url, headers, range in
            if range != nil {
                _ = await pollAsync(timeout: 5, step: .milliseconds(5)) { open.value }
            }
            return try await serve(url, headers, range)
        }
    }

    /// Asks until the layout is there, each ask under its short deadline.
    private func landed(_ sources: SegmentedSources, _ stream: ResolvedStream) async -> SegmentedAudioSource? {
        let giveUp = ContinuousClock.now + .seconds(10)
        var source: SegmentedAudioSource?
        while source == nil, ContinuousClock.now < giveUp { source = await sources.source(for: stream) }
        return source
    }

    /// On a slow link the deadline cancelled the layout and threw its work away, so the next
    /// open started from nothing and hit the same deadline: most copies were never saved.
    /// Now the wait ends at the deadline, and the one layout lands for the next open.
    func testALayoutPastTheDeadlineIsKeptForTheNextOpenWhichGoesThroughTheCache() async throws {
        let log = RequestLog()
        let open = Locked(false)
        let text = playlist
        let stream = self.stream
        let sources = SegmentedSources(
            playlistText: { _, _ in text }, fetch: holdingHeads(server(bodies, log: log), until: open),
            layoutDeadline: .milliseconds(50))

        async let one = sources.source(for: stream)
        async let two = sources.source(for: stream)
        let (first, second) = await (one, two)
        XCTAssertNil(first, "the row starts now, on the playlist")
        XCTAssertNil(second)
        XCTAssertEqual(log.requests(for: "init.mp4").count, 1, "asked for together, laid out once")

        open.value = true
        let laidOut = await landed(sources, stream)
        let source = try XCTUnwrap(laidOut, "it lands")
        XCTAssertEqual(log.requests(for: "init.mp4").count, 1, "the same layout, not one started again from nothing")

        let cache = try makeTestCache(in: makeTemporaryDirectory(self))
        let key = AudioCacheKey.substitute(videoId: "segmented11", atmosAllowed: true)
        let whole = await cache.cacheCompletely(key, source: source)
        XCTAssertTrue(whole, "and that open is saved")
        for index in sizes.indices {
            XCTAssertEqual(
                log.requests(for: "seg\(index).m4s").filter { $0 == 0..<SegmentedAudioSource.headBytes }.count, 1,
                "segment \(index) is sized once")
        }
    }

    /// A layout's links are as old as its start, however late it landed.
    func testALayoutThatLandedLateIsKeptOnlyForItsFreshnessFromWhenItStarted() async throws {
        let log = RequestLog()
        let open = Locked(false)
        let start = ContinuousClock.now
        let clock = Locked(start)
        let text = playlist
        let stream = self.stream
        let sources = SegmentedSources(
            playlistText: { _, _ in text }, fetch: holdingHeads(server(bodies, log: log), until: open),
            now: { clock.value }, layoutDeadline: .milliseconds(50))
        let first = await sources.source(for: stream)
        XCTAssertNil(first)

        open.value = true
        clock.value = start.advanced(by: .seconds(299))
        let reused = await landed(sources, stream)
        XCTAssertNotNil(reused)
        XCTAssertEqual(log.requests(for: "init.mp4").count, 1, "still fresh")

        clock.value = start.advanced(by: .seconds(301))
        _ = await landed(sources, stream)
        XCTAssertEqual(log.requests(for: "init.mp4").count, 2, "past five minutes from its start it is laid out afresh")
    }

    /// One that fails after nobody is waiting isn't remembered either: there is no waiter left to
    /// forget it, and kept, every open for five minutes would have played uncached.
    func testALayoutThatFailsPastTheDeadlineIsTriedAgain() async throws {
        let log = RequestLog()
        let open = Locked(false)
        let text = playlist
        let stream = self.stream
        let serve = server(bodies, log: log)
        let sources = SegmentedSources(
            playlistText: { _, _ in text },
            fetch: holdingHeads(
                { url, headers, range in
                    if range != nil, log.requests(for: "init.mp4").count == 1 { throw URLError(.timedOut) }
                    return try await serve(url, headers, range)
                }, until: open), layoutDeadline: .milliseconds(50))
        let first = await sources.source(for: stream)
        XCTAssertNil(first)

        open.value = true
        let again = await landed(sources, stream)
        XCTAssertNotNil(again, "laid out by a later open")
        XCTAssertEqual(log.requests(for: "init.mp4").count, 2)
    }

    /// A factory opening `songs` as segmented copies, with each layout's head reads held until `open`.
    @MainActor
    private func factoryWithHeldLayouts(
        serving songs: [Song], until open: Locked<Bool>, log: RequestLog
    ) throws
        -> PlaybackSourceFactory
    {
        let resolver = FakeStreamResolver()
        let factory = PlaybackSourceFactory(
            resolver: resolver, youTube: nil, cache: try makeTestCache(in: makeTemporaryDirectory(self)),
            facts: StreamFactsBook(), request: { .playback(.lossless) }, atmosAllowed: { true })
        let text = playlist
        factory.segmented = SegmentedSources(
            playlistText: { _, _ in text }, fetch: holdingHeads(server(bodies, log: log), until: open),
            layoutDeadline: .milliseconds(50))
        for song in songs {
            resolver.serve(
                song.videoId, from: URL(string: "bitchord-hls://playlist/\(song.videoId).m3u8")!,
                format: StreamFormat(codec: "flac"))
        }
        return factory
    }

    /// A row playing starts on the playlist at the deadline. A row opened ahead (the gapless
    /// preload) doesn't settle for it: preloaded rows that did were uncached for the
    /// whole play, and still waiting a second after being skipped to.
    @MainActor
    func testARowAheadWaitsForItsLayoutWhereARowPlayingStartsAtTheDeadline() async throws {
        let open = Locked(false)
        let playing = Song(videoId: "segmented12", title: "Playing", artist: "Artist")
        let ahead = Song(videoId: "segmented13", title: "Ahead", artist: "Artist")
        let factory = try factoryWithHeldLayouts(serving: [playing, ahead], until: open, log: RequestLog())
        factory.isPlaying = { $0 == playing.videoId }
        guard case .resolvedAsset(let openPlaying) = factory.item(for: playing).source,
            case .resolvedAsset(let openAhead) = factory.item(for: ahead).source
        else { return XCTFail("streamed rows open assets") }

        let started = try await openPlaying()
        XCTAssertNil(AudioStreamCache.knownDuration(of: started.asset), "on the playlist, uncached")

        let finished = Locked(false)
        let opening = Task { () -> AVURLAsset in
            defer { finished.value = true }
            return try await openAhead().asset
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(finished.value, "still waiting, well past the deadline")

        open.value = true
        let asset = try await opening.value
        XCTAssertNotNil(AudioStreamCache.knownDuration(of: asset), "through the cache")
    }

    /// A queue edit lets go of a row ahead while it waits. The engine keeps whatever an open
    /// answers, even one nobody waits for now, so a playlist answered here would be what the row
    /// plays when it is reached, long after its layout landed.
    @MainActor
    func testARowLetGoOfWhileItWaitsForItsLayoutDoesNotAnswerWithThePlaylist() async throws {
        let log = RequestLog()
        let ahead = Song(videoId: "segmented14", title: "Ahead", artist: "Artist")
        let factory = try factoryWithHeldLayouts(serving: [ahead], until: Locked(false), log: log)
        factory.isPlaying = { _ in false }
        guard case .resolvedAsset(let openAhead) = factory.item(for: ahead).source else {
            return XCTFail("a streamed row opens an asset")
        }

        let opening = Task { try await openAhead().asset }
        await waitUntil("its layout is under way") { !log.requests(for: "init.mp4").isEmpty }
        opening.cancel()

        do {
            _ = try await opening.value
            XCTFail("answered with the playlist")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
    }

    /// The CDN once the playlist's `token=stale` links are dead: their audio is refused with a
    /// 403, past the first segment (sizing them still works, as it did when they were laid out).
    func refusingStaleLinks(
        _ serve: @escaping SegmentedAudioSource.Fetch, refusals: Locked<Int>
    ) -> SegmentedAudioSource.Fetch {
        { url, headers, range in
            if url.query == "token=stale", (range?.count ?? .max) > SegmentedAudioSource.headBytes,
                url.lastPathComponent != "seg0.m4s"
            {
                refusals.value += 1
                throw AudioCacheError.httpStatus(403, url: url)
            }
            return try await serve(url, headers, range)
        }
    }
}
