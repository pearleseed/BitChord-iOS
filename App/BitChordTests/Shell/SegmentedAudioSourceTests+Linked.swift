import AVFoundation
import AudioCache
import BitChordCore
import XCTest

@testable import BitChord

extension SegmentedAudioSourceTests {

    /// Found again, the converted playlist is rewritten in place with fresh links.
    func linked(_ token: String, _ text: String) -> String {
        text.replacingOccurrences(of: ".m4s", with: ".m4s?token=\(token)")
    }

    /// A long track on mobile data outlives its segment links: the stream is found again, laid
    /// out again, and the read carries on at the same byte, as an HTTP copy's would.
    func testAnExpiredSegmentMidReadIsFoundAgainAndTheReadGetsEveryByte() async throws {
        let current = Locked(linked("stale", playlist))
        let refusals = Locked(0)
        let finds = Locked(0)
        let sources = SegmentedSources(
            playlistText: { _, _ in current.value },
            fetch: refusingStaleLinks(server(bodies, log: RequestLog()), refusals: refusals))
        let fresh = linked("fresh", playlist)
        let resolved = stream
        let made = await sources.source(for: stream) {
            finds.value += 1
            current.value = fresh
            return resolved
        }
        let source = try XCTUnwrap(made)

        let read = try await source.read(0..<source.contentLength)

        XCTAssertEqual(
            read, expectedFile, "every byte, the first segment's from the old links and the rest from the new")
        XCTAssertEqual(refusals.value, 1)
        XCTAssertEqual(finds.value, 1, "found again once, not once per segment")
    }

    /// Found again as another copy (another representation: other segment sizes), the read fails
    /// rather than carrying on in the middle of a different file, and the player's recovery falls
    /// back to YouTube.
    func testAStreamFoundAgainWithAnotherLayoutFailsTheReadRatherThanSplicing() async throws {
        let current = Locked(linked("stale", playlist))
        var served = bodies
        served["seg1.m4s"] = Self.segment(2, bytes: 4_000)
        let other = served
        let log = RequestLog()
        let original = server(bodies, log: log)
        let reencoded = server(other, log: log)
        let switched = Locked(false)
        let fetch = refusingStaleLinks(
            { url, headers, range in
                try await (switched.value ? reencoded : original)(url, headers, range)
            }, refusals: Locked(0))
        let sources = SegmentedSources(playlistText: { _, _ in current.value }, fetch: fetch)
        let fresh = linked("fresh", playlist)
        let resolved = stream
        let made = await sources.source(for: stream) {
            switched.value = true
            current.value = fresh
            return resolved
        }
        let source = try XCTUnwrap(made)

        do {
            _ = try await source.read(0..<source.contentLength)
            XCTFail("a different layout is not spliced in")
        } catch AudioCacheError.contentChanged {
        } catch {
            XCTFail("failed with \(error), not as another copy")
        }
        let audio = log.requests(for: "seg1.m4s").filter { ($0?.count ?? .max) > SegmentedAudioSource.headBytes }
        XCTAssertTrue(audio.isEmpty, "none of the other copy's audio is fetched")
    }

    /// Links past the stream's expiry (a copy found ahead counts as expired past its freshness)
    /// are found again before they are used, not after a refusal.
    func testLinksPastTheStreamsExpiryAreFoundAgainBeforeTheyAreUsed() async throws {
        let current = Locked(linked("stale", playlist))
        let refusals = Locked(0)
        let finds = Locked(0)
        let sources = SegmentedSources(
            playlistText: { _, _ in current.value },
            fetch: refusingStaleLinks(server(bodies, log: RequestLog()), refusals: refusals))
        var expiring = stream
        expiring.expiresAt = Date().addingTimeInterval(30)
        let fresh = linked("fresh", playlist)
        let resolved = stream
        let made = await sources.source(for: expiring) {
            finds.value += 1
            current.value = fresh
            return resolved
        }
        let source = try XCTUnwrap(made)

        let read = try await source.read(0..<source.contentLength)

        XCTAssertEqual(read, expectedFile)
        XCTAssertEqual(refusals.value, 0, "the stale links are never asked")
        XCTAssertEqual(finds.value, 1)
    }

    /// An add-on that signs only the segment links again hands back the same playlist URL: the
    /// stream found again is laid out from its playlist anew, not taken from the layout kept for
    /// that URL, whose links are the ones just refused.
    func testARemotePlaylistFoundAgainAtTheSameURLIsLaidOutAfresh() async throws {
        let current = Locked(linked("stale", playlist))
        let refusals = Locked(0)
        let sources = SegmentedSources(
            playlistText: { _, _ in current.value },
            fetch: refusingStaleLinks(server(bodies, log: RequestLog()), refusals: refusals))
        let remote = ResolvedStream(
            url: URL(string: "https://addon.example/abc.m3u8")!, origin: .addon, mimeType: "application/x-mpegURL",
            format: StreamFormat(codec: "flac"))
        let fresh = linked("fresh", playlist)
        let made = await sources.source(for: remote) {
            current.value = fresh
            return remote
        }
        let source = try XCTUnwrap(made)

        let read = try await source.read(0..<source.contentLength)

        XCTAssertEqual(read, expectedFile)
        XCTAssertEqual(refusals.value, 1, "the stale links are asked once, not again after the stream is found again")
    }

    /// Links renewed for their expiry can be refused too: found again once more, as an HTTP copy
    /// whose stream expired can still re-mint a refused range.
    func testLinksRenewedForTheirExpiryAndThenRefusedAreFoundAgain() async throws {
        let current = Locked(linked("stale", playlist))
        let refusals = Locked(0)
        let finds = Locked(0)
        let serve = server(bodies, log: RequestLog())
        // Only the third links work; sizing (a head's kilobyte) works with any.
        let sources = SegmentedSources(
            playlistText: { _, _ in current.value },
            fetch: { url, headers, range in
                if let query = url.query, query != "token=fresher",
                    (range?.count ?? .max) > SegmentedAudioSource.headBytes
                {
                    refusals.value += 1
                    throw AudioCacheError.httpStatus(403, url: url)
                }
                return try await serve(url, headers, range)
            })
        var expiring = stream
        expiring.expiresAt = Date().addingTimeInterval(30)
        let fresh = linked("fresh", playlist)
        let fresher = linked("fresher", playlist)
        let resolved = stream
        let made = await sources.source(for: expiring) {
            finds.value += 1
            current.value = finds.value == 1 ? fresh : fresher
            return resolved
        }
        let source = try XCTUnwrap(made)

        let read = try await source.read(0..<source.contentLength)

        XCTAssertEqual(read, expectedFile)
        XCTAssertEqual(refusals.value, 1, "the links renewed for their expiry, refused once")
        XCTAssertEqual(finds.value, 2, "once for the expiry, once for the refusal")
    }

    // MARK: A segment's bytes as they arrive

    /// The fake CDN's audio as it arrives: the `reads` first reads of `name` send `sent` bytes and
    /// then hang until they are cut, or throw `failure`. Reads are logged in `log`, apart from the
    /// layout's heads, which are `fetch`'s.
    func audio(
        _ bodies: [String: Data], log: RequestLog, hanging name: String? = nil, after sent: Int = 0, reads: Int = 1,
        failure: Error? = nil
    ) -> SegmentedAudioSource.ReadSegment {
        { url, _, range, deliver in
            let body = try XCTUnwrap(bodies[url.lastPathComponent])
            log.record(url.lastPathComponent, range)
            func bytes(_ count: Int64) -> Data {
                body.subdata(in: Int(range.lowerBound)..<Int(range.lowerBound + count))
            }
            guard url.lastPathComponent == name, log.requests(for: url.lastPathComponent).count <= reads else {
                deliver(bytes(Int64(range.count)))
                return
            }
            deliver(bytes(Int64(sent)))
            if let failure { throw failure }
            // Cut, it ends quietly, as a read of URLSession's events does.
            try? await Task.sleep(for: .seconds(3_600))
        }
    }

    func layOut(
        reading readSegment: @escaping SegmentedAudioSource.ReadSegment, windows: StallWindows = StallWindows(),
        bodies: [String: Data]? = nil
    ) async throws -> SegmentedAudioSource {
        let text = playlist
        return try await SegmentedAudioSource.make(
            stream, playlistText: { _, _ in text }, fetch: server(bodies ?? self.bodies, log: RequestLog()),
            readSegment: readSegment, stallTimer: { try await windows.wait() })
    }

    /// Where the second segment's bytes start in the file.
    var secondSegment: Int { Self.initSegment.count + Self.fragment(1, bytes: sizes[0]).count }

    /// AVPlayer reads every fragment's `moof` before it starts. On macOS at 2 Mbps, handed only whole
    /// slices it read a whole file and never started; handed bytes as they came it started in 17 s.
    func testASegmentsBytesReachTheReaderBeforeItIsWhole() async throws {
        let source = try await layOut(reading: audio(bodies, log: RequestLog(), hanging: "seg1.m4s", after: 1_000))
        let count = secondSegment + 1_000
        let expected = expectedFile.prefix(count)

        let received: Data? = await withDeadline(.seconds(10)) {
            var bytes = Data()
            do {
                for try await piece in source.stream(0..<source.contentLength) {
                    bytes.append(piece)
                    if bytes.count >= count { return bytes }
                }
            } catch {}
            return nil
        }

        XCTAssertEqual(received, expected, "what arrived of the hung segment, while it is still hung")
    }

    /// One segment hung at 1.75 MB of 2.54 MB for five minutes, and a timeout started it again from
    /// its first byte. The read is cut at the end of a window and asks only for the rest.
    @MainActor
    func testAStalledReadResumesFromTheByteReachedAndAsksOnlyForTheRest() async throws {
        let reads = RequestLog()
        let windows = StallWindows()
        let source = try await layOut(
            reading: audio(bodies, log: reads, hanging: "seg1.m4s", after: 1_000), windows: windows)

        let reading = Task { try await source.read(0..<source.contentLength) }
        await waitUntil("the second segment is being read") { !reads.requests(for: "seg1.m4s").isEmpty }
        windows.end()
        let read = try await reading.value

        XCTAssertEqual(read, expectedFile, "every byte, in order, once")
        let asked = reads.requests(for: "seg1.m4s").compactMap { $0 }
        XCTAssertEqual(asked.count, 2, "one cut, one resume")
        XCTAssertEqual(asked.last?.lowerBound, asked.first.map { $0.lowerBound + 1_000 }, "from the byte reached")
        XCTAssertEqual(asked.last?.upperBound, asked.first?.upperBound, "to the same end")
    }

    /// A read bringing the floor in a window is slow, not stuck, and a new request wouldn't help.
    /// The first window with less is the one that cuts it.
    @MainActor
    func testAReadBringingTheFloorInAWindowIsLeftAlone() async throws {
        let floor = Int(SegmentedAudioSource.stallFloorBytes)
        var bodies = self.bodies
        bodies["seg0.m4s"] = Self.segment(1, bytes: floor * 2)
        let reads = RequestLog()
        let windows = StallWindows()
        let source = try await layOut(
            reading: audio(bodies, log: reads, hanging: "seg0.m4s", after: floor), windows: windows, bodies: bodies)

        let reading = Task { try await source.read(0..<source.contentLength) }
        await waitUntil("the first segment is being read") { !reads.requests(for: "seg0.m4s").isEmpty }
        windows.end()
        await waitUntil("that window is judged and the next begins") { windows.started >= 2 }
        XCTAssertEqual(reads.requests(for: "seg0.m4s").count, 1, "not cut")

        windows.end()
        let read = try await reading.value

        XCTAssertEqual(reads.requests(for: "seg0.m4s").count, 2, "cut by the window that brought nothing")
        XCTAssertEqual(Int64(read.count), source.contentLength)
    }
}
