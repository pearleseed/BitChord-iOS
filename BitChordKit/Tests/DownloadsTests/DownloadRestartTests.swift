import AVFoundation
import BitChordCore
import BitChordTestSupport
import CoreMedia
import Foundation
import XCTest

@testable import Downloads

#if TEST_DEPENDENCY_LYRICS
    import Lyrics
#endif

@MainActor
final class DownloadRestartTests: XCTestCase {

    // MARK: - Required RED/GREEN boundary checks

    func testChangedValidator() {
        XCTAssertEqual(DownloadRestart.resumeOffset(written: 8192, validatorMatches: false), 0)
    }

    func testMatchingValidatorKeepsResumeOffset() {
        XCTAssertEqual(DownloadRestart.resumeOffset(written: 8192, validatorMatches: true), 8192)
        XCTAssertEqual(DownloadRestart.resumeOffset(written: -64, validatorMatches: true), 0)
    }

    func testTransferCheckpointDecodesLegacyJSONWithoutValidators() throws {
        let json = """
            {
              "written": 4096,
              "stream": {
                "url": "https://rr1---sn-test.googlevideo.com/videoplayback?id=a&clen=8192",
                "origin": "youtube",
                "format": {},
                "headers": {},
                "belowRequest": false
              },
              "reresolved": false,
              "nextSegment": 0
            }
            """
        let checkpoint = try JSONDecoder().decode(TransferCheckpoint.self, from: Data(json.utf8))
        XCTAssertEqual(checkpoint.written, 4096)
        XCTAssertNil(checkpoint.etag)
        XCTAssertNil(checkpoint.lastModified)
    }

    // MARK: - Single-file recovery & offline playback

    func testSingleFileKillBetweenPartWriteAndCheckpointRecoversAndPlaysOffline() async throws {
        let dir = try makeTemporaryDirectory()
        let body = try await TestAudio.youtubeShaped(seconds: 4, in: dir)
        let chunkBytes: Int64 = 8_192
        XCTAssertGreaterThan(body.count, Int(chunkBytes) * 3)

        let plainLyrics = "[00:01.00]Single file offline line"
        let wordLyrics = "[00:01.00]<00:01.00>Single <00:01.50>file"
        let harness = DownloadHarness(
            root: dir.appending(path: "store"),
            chunkBytes: chunkBytes,
            lyrics: { _ in DownloadLyrics(plain: plainLyrics, enhanced: wordLyrics) }
        )
        let headers = [
            "ETag": "\"single-v1\"",
            "Last-Modified": "Mon, 01 Dec 2026 00:00:00 GMT"
        ]
        let gate = Gate()
        harness.resolver.answer { track, _ in
            ResolvedStream(
                url: googleVideoURL(track.videoId, length: body.count),
                origin: .youtube,
                mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
                format: StreamFormat(codec: "aac", kbps: 130)
            )
        }
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=\(chunkBytes * 2)-") == true {
                gate.wait()
            }
            return try Self.rangeResponse(body, headers: headers)(request)
        }
        harness.serveArtwork(TestImages.image(width: 400, height: 400, type: .jpeg))

        let track = song(
            "sf-kill",
            title: "Recovered Track",
            artist: "Offline Artist",
            album: "Offline Album",
            thumbnail: "https://lh3.googleusercontent.com/cover=w120-h120"
        )
        harness.manager.enqueue(track)
        await waitUntil("third range to be requested") { ranges(harness.stub).count == 3 }

        harness.terminate()

        // Simulate a kill between writing uncheckpointed bytes to `.part` and persisting the checkpoint.
        let partName = try XCTUnwrap(harness.partFiles.first)
        let partURL = harness.library.store.tracksDirectory.appending(path: partName)
        let checkpointSize = DownloadStore.fileSize(partURL)
        XCTAssertEqual(checkpointSize, chunkBytes * 2)
        let handle = try FileHandle(forWritingTo: partURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0xEE, count: 2_048))
        try handle.close()
        XCTAssertEqual(DownloadStore.fileSize(partURL), checkpointSize + 2_048)

        gate.open()
        harness.launch()
        await harness.manager.waitUntilIdle()

        let saved = try XCTUnwrap(harness.library.savedFileURL(for: "sf-kill"))
        XCTAssertTrue(harness.partFiles.isEmpty)
        XCTAssertLessThanOrEqual(
            ranges(harness.stub).filter { $0 == "bytes=0-\(chunkBytes - 1)" }.count, 1,
            "checkpointed first range was not re-fetched"
        )

        try await verifyOfflinePlayback(
            file: saved,
            expectedDuration: 4,
            title: "Recovered Track",
            artist: "Offline Artist",
            album: "Offline Album",
            plainLyrics: plainLyrics,
            expectedLyricWords: "Single file"
        )
    }

    func testSingleFileReopenWithExpiredURLReResolvesBeforeFetching() async throws {
        let dir = try makeTemporaryDirectory()
        let body = try await TestAudio.youtubeShaped(seconds: 4, in: dir)
        let chunkBytes: Int64 = 16_384

        let harness = DownloadHarness(
            root: dir.appending(path: "store-expired"),
            chunkBytes: chunkBytes,
            lyrics: { _ in DownloadLyrics(plain: "[00:01.00]Preemptive expiry line") }
        )
        let resolveCount = LockedCounter()
        let gate = Gate()
        harness.resolver.answer { track, _ in
            let n = resolveCount.next()
            var url = URLComponents(
                url: googleVideoURL(track.videoId, length: body.count), resolvingAgainstBaseURL: false)!
            url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "gen", value: "\(n)")]
            // Inside 60s margin only after ~0.6s so range 0 uses gen=1, then relaunch sees isExpired().
            return ResolvedStream(
                url: url.url!,
                origin: .youtube,
                mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
                format: StreamFormat(codec: "aac", kbps: 130),
                expiresAt: n == 1 ? Date().addingTimeInterval(60.5) : nil
            )
        }
        harness.stub.register(host: youTubeHost) { request in
            if request.url?.query()?.contains("gen=1") == true,
                request.value(forHTTPHeaderField: "Range") == "bytes=\(chunkBytes)-\(chunkBytes * 2 - 1)"
            {
                gate.wait()
            }
            return try Self.rangeResponse(body, headers: ["ETag": "\"preempt-v1\""])(request)
        }

        harness.manager.enqueue(song("preempt", title: "Preempt Expired", artist: "Artist"))
        await waitUntil("second range parked") { ranges(harness.stub).count == 2 }
        harness.terminate()
        await harness.manager.flushPersistence()
        gate.open()
        try await Task.sleep(for: .milliseconds(700))
        let countBeforeLaunch = harness.stub.requests.filter { $0.url?.query()?.contains("gen=1") == true }.count
        harness.launch()
        await harness.manager.waitUntilIdle()

        let saved = try XCTUnwrap(harness.library.savedFileURL(for: "preempt"))
        XCTAssertGreaterThanOrEqual(resolveCount.value, 2)
        // Relaunch re-resolved before sending range 1 again on gen=1.
        let countAfterLaunch = harness.stub.requests.filter { $0.url?.query()?.contains("gen=1") == true }.count
        XCTAssertEqual(countBeforeLaunch, countAfterLaunch)
        try await verifyOfflinePlayback(
            file: saved,
            expectedDuration: 4,
            title: "Preempt Expired",
            artist: "Artist",
            album: nil,
            plainLyrics: "[00:01.00]Preemptive expiry line",
            expectedLyricWords: "Preemptive expiry line"
        )
    }

    func testSingleFileReopenWithExpiredURLAndRefusalReResolvesAndPlaysOffline() async throws {
        let dir = try makeTemporaryDirectory()
        let body = try await TestAudio.youtubeShaped(seconds: 4, in: dir)
        let chunkBytes: Int64 = 16_384

        for refusalStatus in [403, 404, 410] {
            let storeDir = dir.appending(path: "store-\(refusalStatus)")
            let harness = DownloadHarness(
                root: storeDir,
                chunkBytes: chunkBytes,
                lyrics: { _ in DownloadLyrics(plain: "[00:01.00]Expired recovery \(refusalStatus)") }
            )
            let resolveCount = LockedCounter()
            let gate = Gate()
            let parked = LockedFlag()
            harness.resolver.answer { track, _ in
                let n = resolveCount.next()
                var url = URLComponents(
                    url: googleVideoURL(track.videoId, length: body.count), resolvingAgainstBaseURL: false)!
                url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: "gen", value: "\(n)")]
                // First resolve has a short expiry so we can simulate expiry or HTTP refusal on reopen.
                return ResolvedStream(
                    url: url.url!,
                    origin: .youtube,
                    mimeType: "audio/mp4; codecs=\"mp4a.40.2\"",
                    format: StreamFormat(codec: "aac", kbps: 130),
                    expiresAt: n == 1 && refusalStatus == 403 ? Date().addingTimeInterval(65) : nil
                )
            }
            harness.stub.register(host: youTubeHost) { request in
                let isGen1 = request.url?.query()?.contains("gen=1") == true
                if isGen1 && request.value(forHTTPHeaderField: "Range") == "bytes=\(chunkBytes)-\(chunkBytes * 2 - 1)" {
                    if parked.set() { gate.wait() }
                    return .status(refusalStatus)
                }
                return try Self.rangeResponse(body, headers: ["ETag": "\"exp-v1\""])(request)
            }

            let track = song("exp-\(refusalStatus)", title: "Expired \(refusalStatus)", artist: "Artist")
            harness.manager.enqueue(track)
            await waitUntil("second range for \(refusalStatus)") { ranges(harness.stub).count == 2 }
            harness.terminate()
            await harness.manager.flushPersistence()
            gate.open()
            harness.launch()
            await harness.manager.waitUntilIdle()

            let saved = try XCTUnwrap(
                harness.library.savedFileURL(for: "exp-\(refusalStatus)"),
                "expected recovery after HTTP \(refusalStatus), state: \(String(describing: harness.manager.active["exp-\(refusalStatus)"]))"
            )
            XCTAssertGreaterThanOrEqual(resolveCount.value, 2)
            try await verifyOfflinePlayback(
                file: saved,
                expectedDuration: 4,
                title: "Expired \(refusalStatus)",
                artist: "Artist",
                album: nil,
                plainLyrics: "[00:01.00]Expired recovery \(refusalStatus)",
                expectedLyricWords: "Expired recovery \(refusalStatus)"
            )
        }
    }

    func testChangedEntityCannotInheritOldBytes() async throws {
        let dir = try makeTemporaryDirectory()
        let v1 = try await TestAudio.youtubeShaped(seconds: 3, in: dir)
        // Ensure v2 has identical length in one subcase and distinct payload bytes from v1.
        let sameLengthV2 = Data(repeating: 0xAA, count: v1.count)
        let chunkBytes: Int64 = 8_192
        XCTAssertGreaterThan(v1.count, Int(chunkBytes) * 2)

        // Subcase 1: Same length, changed ETag on resume after kill.
        do {
            let harness = DownloadHarness(root: dir.appending(path: "etag"), chunkBytes: chunkBytes)
            let gate = Gate()
            let serveV2 = LockedFlag()
            harness.resolver.answer { track, _ in
                ResolvedStream(
                    url: googleVideoURL(track.videoId, length: v1.count),
                    origin: .youtube,
                    mimeType: "audio/mp4",
                    format: StreamFormat(codec: "aac", kbps: 130)
                )
            }
            harness.stub.register(host: youTubeHost) { request in
                if request.value(forHTTPHeaderField: "Range") == "bytes=\(chunkBytes)-\(chunkBytes * 2 - 1)"
                    && !serveV2.isSet
                {
                    gate.wait()
                }
                let payload = serveV2.isSet ? sameLengthV2 : v1
                let etag = serveV2.isSet ? "\"etag-v2\"" : "\"etag-v1\""
                return try Self.rangeResponse(payload, headers: ["ETag": etag])(request)
            }

            harness.manager.enqueue(song("changed-etag", title: "Changed ETag"))
            await waitUntil("range 1 in flight") { ranges(harness.stub).count == 2 }
            harness.terminate()
            _ = serveV2.set()
            gate.open()
            harness.launch()
            await harness.manager.waitUntilIdle()

            let saved = try XCTUnwrap(harness.library.savedFileURL(for: "changed-etag"))
            XCTAssertEqual(try Data(contentsOf: saved), sameLengthV2, "changed entity must not inherit old v1 bytes")
        }

        // Subcase 2: Expired URL / 403 re-resolve returns changed Last-Modified AND different length (real playable v2).
        do {
            let v2Longer = try await TestAudio.youtubeShaped(seconds: 4, in: dir)
            let harness = DownloadHarness(root: dir.appending(path: "lastmod"), chunkBytes: chunkBytes)
            let gate = Gate()
            let resolveCount = LockedCounter()
            harness.resolver.answer { track, _ in
                let gen = resolveCount.next()
                let payload = gen == 1 ? v1 : v2Longer
                var comps = URLComponents(
                    url: googleVideoURL(track.videoId, length: payload.count), resolvingAgainstBaseURL: false)!
                comps.queryItems = (comps.queryItems ?? []) + [URLQueryItem(name: "gen", value: "\(gen)")]
                return ResolvedStream(
                    url: comps.url!,
                    origin: .youtube,
                    mimeType: "audio/mp4",
                    format: StreamFormat(codec: "aac", kbps: 130),
                    expiresAt: gen == 1 ? Date().addingTimeInterval(30) : nil
                )
            }
            harness.stub.register(host: youTubeHost) { request in
                let isGen1 = request.url?.query()?.contains("gen=1") == true
                if isGen1 && request.value(forHTTPHeaderField: "Range") == "bytes=\(chunkBytes)-\(chunkBytes * 2 - 1)" {
                    gate.wait()
                    return .status(403)
                }
                let payload = isGen1 ? v1 : v2Longer
                let lastMod = isGen1 ? "Mon, 01 Dec 2026 00:00:00 GMT" : "Tue, 02 Dec 2026 00:00:00 GMT"
                return try Self.rangeResponse(payload, headers: ["Last-Modified": lastMod])(request)
            }

            harness.manager.enqueue(song("changed-lm", title: "Changed LastMod", artist: "Artist"))
            await waitUntil("first range fetched") { ranges(harness.stub).count >= 2 }
            harness.terminate()
            await harness.manager.flushPersistence()
            gate.open()
            harness.launch()
            await harness.manager.waitUntilIdle()

            let saved = try XCTUnwrap(harness.library.savedFileURL(for: "changed-lm"))
            let tags = await EmbeddedTags.read(from: saved)
            XCTAssertTrue(tags.isPlayable)
            XCTAssertEqual(
                try XCTUnwrap(tags.durationSeconds), 4, accuracy: 0.25, "must hold full 4s v2, not spliced v1+v2")
        }

        // Subcase 3: Length mismatch where remote file shrank below written offset (HTTP 416).
        do {
            let v2Shorter = try await TestAudio.youtubeShaped(seconds: 2, in: dir)
            // Pick chunk size smaller than v1 so checkpoint >= chunkBytes, and ensure v2Shorter is smaller than v1
            // or force written > v2Shorter by using a larger v1.
            let v1Larger = try await TestAudio.youtubeShaped(seconds: 6, in: dir)
            let largeChunk = Int64(v2Shorter.count + 1_024)
            XCTAssertGreaterThan(v1Larger.count, Int(largeChunk))

            let harness = DownloadHarness(root: dir.appending(path: "shrank"), chunkBytes: largeChunk)
            let gate = Gate()
            let serveShorter = LockedFlag()
            harness.resolver.answer { track, _ in
                ResolvedStream(
                    url: googleVideoURL(track.videoId, length: v1Larger.count),
                    origin: .youtube,
                    mimeType: "audio/mp4",
                    format: StreamFormat(codec: "aac", kbps: 130)
                )
            }
            harness.stub.register(host: youTubeHost) { request in
                if !serveShorter.isSet
                    && request.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=\(largeChunk)-") == true
                {
                    gate.wait()
                }
                let active = serveShorter.isSet ? v2Shorter : v1Larger
                return try Self.rangeResponse(active, headers: ["ETag": serveShorter.isSet ? "\"short\"" : "\"long\""])(
                    request)
            }

            harness.manager.enqueue(song("shrank", title: "Shrank", artist: "Artist"))
            await waitUntil("second chunk parked") { ranges(harness.stub).count == 2 }
            harness.terminate()
            _ = serveShorter.set()
            gate.open()
            harness.launch()
            await harness.manager.waitUntilIdle()

            let saved = try XCTUnwrap(harness.library.savedFileURL(for: "shrank"))
            let tags = await EmbeddedTags.read(from: saved)
            XCTAssertTrue(tags.isPlayable)
            XCTAssertEqual(try XCTUnwrap(tags.durationSeconds), 2, accuracy: 0.25)
        }
    }

    // MARK: - Segmented CMAF/fMP4 package recovery & offline playback

    func testSegmentedPackageKillAndExpiredURLReResolveRecoversAndPlaysOffline() async throws {
        let dir = try makeTemporaryDirectory()
        let source = try TestAudio.m4a(seconds: 5, at: dir.appending(path: "source.m4a"))
        let segments = try await TestAudio.fmp4Segments(from: source)
        XCTAssertGreaterThanOrEqual(segments.media.count, 4)

        func manifest(sig: String) -> String {
            let timescale = 1000
            let timeline = segments.durations.map { #"<S d="\#(Int(($0 * Double(timescale)).rounded()))"/>"# }.joined()
            return """
                <?xml version='1.0' encoding='UTF-8'?><MPD type="static" mediaPresentationDuration="PT5S"><Period id="0">\
                <AdaptationSet contentType="audio"><Representation id="AAC" codecs="mp4a.40.2">\
                <SegmentTemplate timescale="\(timescale)" initialization="init.mp4?sig=\(sig)"\
                 media="seg-$Number$.m4s?sig=\(sig)" startNumber="1">\
                <SegmentTimeline>\(timeline)</SegmentTimeline></SegmentTemplate></Representation></AdaptationSet></\
                Period></MPD>
                """
        }

        let oldManifest = manifest(sig: "old")
        let freshManifest = manifest(sig: "fresh")
        let plainLyrics = "[00:01.00]Segmented offline line"
        let harness = DownloadHarness(
            root: dir.appending(path: "store"),
            lyrics: { _ in DownloadLyrics(plain: plainLyrics) }
        )
        let resolveCount = LockedCounter()
        let gate = Gate()
        harness.resolver.answer { _, _ in
            let gen = resolveCount.next()
            return ResolvedStream(
                url: URL(string: "https://cdn.dash.test/manifests/track.mpd?gen=\(gen)")!,
                origin: .addon,
                mimeType: "application/dash+xml",
                format: StreamFormat(codec: "flac", bitDepth: 16)
            )
        }
        harness.stub.register(host: "cdn.dash.test") { request in
            let path = request.url!.path(percentEncoded: false)
            let query = request.url?.query() ?? ""
            if path.hasSuffix(".mpd") {
                return .text(
                    query.contains("gen=1") ? oldManifest : freshManifest,
                    headers: ["Content-Type": "application/dash+xml", "ETag": "\"dash-v1\""]
                )
            }
            if query.contains("sig=old") && path.hasSuffix("seg-2.m4s") {
                gate.wait()
                return .status(403)
            }
            if path.hasSuffix("init.mp4") { return .data(segments.initialization) }
            let number = Int(path.split(separator: "-").last!.split(separator: ".").first!)!
            return .data(segments.media[number - 1])
        }

        harness.manager.enqueue(
            song("dash-recover", title: "Dash Song", artist: "Dash Artist", album: "Dash Album")
        )
        await waitUntil("seg-2 requested") {
            harness.stub.requests.contains { $0.url?.path(percentEncoded: false).hasSuffix("seg-2.m4s") == true }
        }

        harness.terminate()

        // Append uncheckpointed bytes after seg-1 to simulate kill between write and checkpoint.
        let partName = try XCTUnwrap(harness.partFiles.first)
        let partURL = harness.library.store.tracksDirectory.appending(path: partName)
        let checkpointSize = DownloadStore.fileSize(partURL)
        XCTAssertGreaterThan(checkpointSize, 0)
        let handle = try FileHandle(forWritingTo: partURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0xAB, count: 1_024))
        try handle.close()

        gate.open()
        harness.launch()
        await harness.manager.waitUntilIdle()

        let saved = try XCTUnwrap(
            harness.library.savedFileURL(for: "dash-recover"),
            "segmented download should recover after kill + 403 re-resolve"
        )
        XCTAssertGreaterThanOrEqual(resolveCount.value, 2)
        // Init segment should not be downloaded a second time when validator matched.
        XCTAssertEqual(
            harness.stub.requests.filter { $0.url?.path(percentEncoded: false).hasSuffix("init.mp4") == true }.count,
            1
        )

        try await verifyOfflinePlayback(
            file: saved,
            expectedDuration: 5,
            title: "Dash Song",
            artist: "Dash Artist",
            album: "Dash Album",
            plainLyrics: plainLyrics,
            expectedLyricWords: "Segmented offline line"
        )
    }

    func testSegmentedPackageChangedEntityRestartsFromZero() async throws {
        let dir = try makeTemporaryDirectory()
        let srcV1 = try TestAudio.m4a(seconds: 3, at: dir.appending(path: "v1.m4a"))
        let srcV2 = try TestAudio.m4a(seconds: 5, at: dir.appending(path: "v2.m4a"))
        let segsV1 = try await TestAudio.fmp4Segments(from: srcV1)
        let segsV2 = try await TestAudio.fmp4Segments(from: srcV2)

        func manifest(for segs: (initialization: Data, media: [Data], durations: [Double]), sig: String) -> String {
            let timescale = 1000
            let timeline = segs.durations.map { #"<S d="\#(Int(($0 * Double(timescale)).rounded()))"/>"# }.joined()
            return """
                <?xml version='1.0' encoding='UTF-8'?><MPD type="static" mediaPresentationDuration="PT5S"><Period id="0">\
                <AdaptationSet contentType="audio"><Representation id="AAC" codecs="mp4a.40.2">\
                <SegmentTemplate timescale="\(timescale)" initialization="init.mp4?sig=\(sig)"\
                 media="seg-$Number$.m4s?sig=\(sig)" startNumber="1">\
                <SegmentTimeline>\(timeline)</SegmentTimeline></SegmentTemplate></Representation></AdaptationSet></\
                Period></MPD>
                """
        }

        let manifestV1 = manifest(for: segsV1, sig: "v1")
        let manifestV2 = manifest(for: segsV2, sig: "v2")
        let harness = DownloadHarness(root: dir.appending(path: "store"))
        let useV2 = LockedFlag()
        let gate = Gate()
        harness.resolver.answer { _, _ in
            ResolvedStream(
                url: URL(string: "https://cdn.dash-change.test/manifests/track.mpd")!,
                origin: .addon,
                mimeType: "application/dash+xml",
                format: StreamFormat(codec: "flac")
            )
        }
        harness.stub.register(host: "cdn.dash-change.test") { request in
            let path = request.url!.path(percentEncoded: false)
            if path.hasSuffix(".mpd") {
                let v2 = useV2.isSet
                return .text(
                    v2 ? manifestV2 : manifestV1,
                    headers: ["Content-Type": "application/dash+xml", "ETag": v2 ? "\"pkg-v2\"" : "\"pkg-v1\""]
                )
            }
            if !useV2.isSet && path.hasSuffix("seg-2.m4s") {
                gate.wait()
            }
            let active = (request.url?.query()?.contains("sig=v2") == true) ? segsV2 : segsV1
            if path.hasSuffix("init.mp4") { return .data(active.initialization) }
            let number = Int(path.split(separator: "-").last!.split(separator: ".").first!)!
            return .data(active.media[number - 1])
        }

        harness.manager.enqueue(song("dash-change", title: "Changed Dash", artist: "Artist"))
        await waitUntil("seg-2 in flight") {
            harness.stub.requests.contains { $0.url?.path(percentEncoded: false).hasSuffix("seg-2.m4s") == true }
        }
        harness.terminate()
        _ = useV2.set()
        gate.open()
        harness.launch()
        await harness.manager.waitUntilIdle()

        let saved = try XCTUnwrap(harness.library.savedFileURL(for: "dash-change"))
        let tags = await EmbeddedTags.read(from: saved)
        XCTAssertTrue(tags.isPlayable)
        XCTAssertEqual(
            try XCTUnwrap(tags.durationSeconds), 5, accuracy: 0.25, "must play full 5s v2 package, not spliced v1+v2")
    }

    func testSegmentedPackageFailsOnNon2xxAndRepeatedRefusalManifestRevalidation() async throws {
        let dir = try makeTemporaryDirectory()
        let source = try TestAudio.m4a(seconds: 4, at: dir.appending(path: "source.m4a"))
        let segments = try await TestAudio.fmp4Segments(from: source)
        XCTAssertGreaterThanOrEqual(segments.media.count, 3)

        func manifest(sig: String) -> String {
            let timescale = 1000
            let timeline = segments.durations.map { #"<S d="\#(Int(($0 * Double(timescale)).rounded()))"/>"# }.joined()
            return """
                <?xml version='1.0' encoding='UTF-8'?><MPD type="static" mediaPresentationDuration="PT4S"><Period id="0">\
                <AdaptationSet contentType="audio"><Representation id="AAC" codecs="mp4a.40.2">\
                <SegmentTemplate timescale="\(timescale)" initialization="init.mp4?sig=\(sig)"\
                 media="seg-$Number$.m4s?sig=\(sig)" startNumber="1">\
                <SegmentTimeline>\(timeline)</SegmentTimeline></SegmentTemplate></Representation></AdaptationSet></\
                Period></MPD>
                """
        }

        let manifestV1 = manifest(sig: "v1")
        let manifestG1 = manifest(sig: "g1")
        let manifestG2 = manifest(sig: "g2")

        // Subcase 1: Non-2xx manifest response on resume throws OfflinePackageError instead of fetching segments.
        do {
            let harness = DownloadHarness(root: dir.appending(path: "non2xx"))
            let failManifest = LockedFlag()
            let gate = Gate()
            harness.resolver.answer { _, _ in
                ResolvedStream(
                    url: URL(string: "https://cdn.dash-500.test/manifests/track.mpd")!,
                    origin: .addon,
                    mimeType: "application/dash+xml",
                    format: StreamFormat(codec: "flac")
                )
            }
            harness.stub.register(host: "cdn.dash-500.test") { request in
                let path = request.url!.path(percentEncoded: false)
                if path.hasSuffix(".mpd") {
                    if failManifest.isSet { return .status(500) }
                    return .text(
                        manifestV1,
                        headers: ["Content-Type": "application/dash+xml", "ETag": "\"v1\""]
                    )
                }
                if path.hasSuffix("seg-2.m4s") {
                    if !failManifest.isSet { gate.wait() }
                    return .data(segments.media[1])
                }
                if path.hasSuffix("init.mp4") { return .data(segments.initialization) }
                let number = Int(path.split(separator: "-").last!.split(separator: ".").first!)!
                return .data(segments.media[number - 1])
            }

            harness.manager.enqueue(song("dash-500", title: "Dash 500"))
            await waitUntil("seg-2 in flight") {
                harness.stub.requests.contains { $0.url?.path(percentEncoded: false).hasSuffix("seg-2.m4s") == true }
            }
            harness.terminate()
            let seg2Before = harness.stub.requests.filter {
                $0.url?.path(percentEncoded: false).hasSuffix("seg-2.m4s") == true
            }.count
            _ = failManifest.set()
            gate.open()
            harness.launch()
            await harness.manager.waitUntilIdle()

            XCTAssertNil(harness.library.savedFileURL(for: "dash-500"))
            XCTAssertEqual(
                harness.manager.active["dash-500"],
                .failed(reason: "DASH manifest failed (HTTP 500)")
            )
            let seg2After = harness.stub.requests.filter {
                $0.url?.path(percentEncoded: false).hasSuffix("seg-2.m4s") == true
            }.count
            XCTAssertEqual(seg2After, seg2Before, "must not fetch segments after non-2xx manifest revalidation")
        }

        // Subcase 2: Repeated refusal (state.reresolved == true + manifest 403 on resume) fails cleanly.
        do {
            let harness = DownloadHarness(root: dir.appending(path: "repeat403"))
            let resolveCount = LockedCounter()
            let refuseManifest = LockedFlag()
            let gate = Gate()
            harness.resolver.answer { _, _ in
                let gen = resolveCount.next()
                return ResolvedStream(
                    url: URL(string: "https://cdn.dash-403.test/manifests/track.mpd?gen=\(gen)")!,
                    origin: .addon,
                    mimeType: "application/dash+xml",
                    format: StreamFormat(codec: "flac")
                )
            }
            harness.stub.register(host: "cdn.dash-403.test") { request in
                let path = request.url!.path(percentEncoded: false)
                let query = request.url?.query() ?? ""
                if path.hasSuffix(".mpd") {
                    if refuseManifest.isSet { return .status(403) }
                    return .text(
                        query.contains("gen=1") ? manifestG1 : manifestG2,
                        headers: ["Content-Type": "application/dash+xml", "ETag": "\"same-v1\""]
                    )
                }
                if query.contains("sig=g1") && path.hasSuffix("seg-2.m4s") {
                    return .status(403)
                }
                if query.contains("sig=g2") && path.hasSuffix("seg-2.m4s") {
                    if !refuseManifest.isSet { gate.wait() }
                    return .data(segments.media[1])
                }
                if path.hasSuffix("init.mp4") { return .data(segments.initialization) }
                let number = Int(path.split(separator: "-").last!.split(separator: ".").first!)!
                return .data(segments.media[number - 1])
            }

            harness.manager.enqueue(song("dash-repeat403", title: "Dash Repeat 403"))
            await waitUntil("gen=2 seg-2 in flight") {
                harness.stub.requests.contains {
                    $0.url?.path(percentEncoded: false).hasSuffix("seg-2.m4s") == true
                        && $0.url?.query()?.contains("sig=g2") == true
                }
            }
            harness.terminate()
            let resolvesBefore = resolveCount.value
            let seg2Before = harness.stub.requests.filter {
                $0.url?.path(percentEncoded: false).hasSuffix("seg-2.m4s") == true
            }.count
            _ = refuseManifest.set()
            gate.open()
            harness.launch()
            await harness.manager.waitUntilIdle()

            XCTAssertNil(harness.library.savedFileURL(for: "dash-repeat403"))
            XCTAssertEqual(resolveCount.value, resolvesBefore, "must not re-resolve again after state.reresolved")
            XCTAssertEqual(
                harness.manager.active["dash-repeat403"],
                .failed(reason: "DASH manifest failed (HTTP 403)")
            )
            let seg2After = harness.stub.requests.filter {
                $0.url?.path(percentEncoded: false).hasSuffix("seg-2.m4s") == true
            }.count
            XCTAssertEqual(seg2After, seg2Before, "must not fetch segments after repeated 403 manifest refusal")
        }
    }

    // MARK: - Low disk (ENOSPC / NSFileWriteOutOfSpaceError) & network loss

    func testLowDiskAndNetworkLossFailCleanlyWithoutCorruptingExistingFiles() async throws {
        // Check friendly error mapping directly for ENOSPC and NSFileWriteOutOfSpaceError.
        XCTAssertEqual(
            DownloadManager.friendly(POSIXError(.ENOSPC)),
            "Couldn't save the download to this device's storage"
        )
        XCTAssertEqual(
            DownloadManager.friendly(CocoaError(.fileWriteOutOfSpace)),
            "Couldn't save the download to this device's storage"
        )

        let dir = try makeTemporaryDirectory()
        let existingBody = try await TestAudio.youtubeShaped(seconds: 2, in: dir)
        let chunkBytes: Int64 = 4_096
        XCTAssertGreaterThan(existingBody.count, Int(chunkBytes) * 2)
        let storeRoot = dir.appending(path: "store")
        let harness = DownloadHarness(root: storeRoot, chunkBytes: chunkBytes)
        harness.serveYouTube(existingBody)
        harness.manager.enqueue(song("existing", title: "Existing"))
        await harness.manager.waitUntilIdle()
        let existingURL = try XCTUnwrap(harness.library.savedFileURL(for: "existing"))
        let existingDataBefore = try Data(contentsOf: existingURL)

        // 1. Network loss on relaunch fails cleanly without false completion or touching completed files.
        let gate = Gate()
        let parked = LockedFlag()
        harness.stub.register(host: youTubeHost) { request in
            if request.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=\(chunkBytes)-") == true {
                if parked.set() { gate.wait() }
                return .failure(.notConnectedToInternet)
            }
            return try Self.rangeResponse(existingBody)(request)
        }
        harness.manager.enqueue(song("netloss", title: "Net Loss"))
        await waitUntil("netloss range 1") {
            harness.stub.requests.contains {
                $0.url?.query()?.contains("id=netloss") == true
                    && $0.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=\(chunkBytes)-") == true
            }
        }
        harness.terminate()
        gate.open()
        harness.launch()
        await harness.manager.waitUntilIdle()

        XCTAssertNil(harness.library.savedFileURL(for: "netloss"))
        XCTAssertTrue(harness.partFiles.isEmpty)
        if case .failed(let reason)? = harness.manager.active["netloss"] {
            XCTAssertTrue(reason.contains("-1009"), "expected offline code in \(reason)")
        } else {
            XCTFail("expected netloss failure state")
        }
        XCTAssertEqual(try Data(contentsOf: existingURL), existingDataBefore)

        // 2. Low disk (POSIXError ENOSPC and CocoaError fileWriteOutOfSpace) fails cleanly with storage message.
        for storageError in [POSIXError(.ENOSPC) as Error, CocoaError(.fileWriteOutOfSpace) as Error] {
            let store = DownloadStore(root: storeRoot)
            let stubTransport = URLSessionDownloadTransport(
                configuration: harness.stub.makeConfiguration(), stagingDirectory: store.stagingDirectory)
            let failingTransport = OutOfSpaceTransport(
                wrapping: stubTransport, failAfterDownloads: 1, error: storageError)
            let lowDiskManager = DownloadManager(
                settings: harness.settings,
                resolver: harness.resolver,
                network: harness.network,
                transport: failingTransport,
                library: harness.library,
                http: harness.stub.makeSession(),
                configuration: .init(workers: 1, chunkBytes: 4_096, retryDelays: [0.01])
            )
            defer {
                lowDiskManager.simulateTermination()
                stubTransport.invalidate()
            }
            harness.serveYouTube(existingBody)
            lowDiskManager.enqueue(song("lowdisk", title: "Low Disk"))
            await lowDiskManager.waitUntilIdle()

            XCTAssertNil(harness.library.savedFileURL(for: "lowdisk"))
            XCTAssertEqual(
                lowDiskManager.active["lowdisk"],
                .failed(reason: "Couldn't save the download to this device's storage")
            )
            XCTAssertEqual(try Data(contentsOf: existingURL), existingDataBefore)
            XCTAssertTrue(harness.partFiles.isEmpty)
        }
    }

    // MARK: - Orphan reclaim

    func testOrphanReclaimRemovesOnlyUnreferencedFilesInTracks() async throws {
        let dir = try makeTemporaryDirectory()
        let chunkBytes: Int64 = 4_096
        let harness = DownloadHarness(root: dir.appending(path: "store"), chunkBytes: chunkBytes)
        let audio = try await TestAudio.youtubeShaped(seconds: 2, in: dir)
        XCTAssertGreaterThan(audio.count, Int(chunkBytes) * 2)
        harness.serveYouTube(audio)

        // 1. A completed download.
        harness.manager.enqueue(song("kept", title: "Kept"))
        await harness.manager.waitUntilIdle()
        let keptURL = try XCTUnwrap(harness.library.savedFileURL(for: "kept"))

        // 2. An imported file in Imported/.
        let picked = try TestAudio.m4a(seconds: 1, at: dir.appending(path: "picked.m4a"))
        let importedResult = await LocalMusicImporter(library: harness.library).importItems(at: [picked])
        let importedURL = URL(fileURLWithPath: try XCTUnwrap(importedResult.imported.first?.localPath))

        // 3. An active/queued job with a checkpointed `.part` file.
        let gate = Gate()
        harness.stub.register(host: youTubeHost) { request in
            if request.url?.query()?.contains("id=queued") == true
                && request.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=\(chunkBytes)-") == true
            {
                gate.wait()
            }
            return try Self.rangeResponse(audio)(request)
        }
        harness.manager.enqueue(song("queued", title: "Queued"))
        await waitUntil("queued job has checkpointed part") { harness.partFiles.count == 1 }
        let queuedPartName = try XCTUnwrap(harness.partFiles.first)
        let queuedPartURL = harness.library.store.tracksDirectory.appending(path: queuedPartName)

        harness.terminate()

        // 4. Plant unreferenced orphans in Tracks/.
        let tracksDir = harness.library.store.tracksDirectory
        let orphanAudio = tracksDir.appending(path: "Orphan - Stray Track.m4a")
        let orphanPart = tracksDir.appending(path: ".Stale.deadbeef.part")
        let orphanTagging = tracksDir.appending(path: ".Artist - Kept.m4a.tagging")
        try Data("orphan audio".utf8).write(to: orphanAudio)
        try Data("orphan part".utf8).write(to: orphanPart)
        try Data("orphan tag".utf8).write(to: orphanTagging)

        // Relaunch (with queued transfer blocked by gate so we inspect right after restoreQueue()).
        harness.network.send(.cellular) // keep workers paused so queued `.part` stays on disk during check
        harness.launch()
        await waitUntil("network paused") { !harness.manager.downloadsAllowed }

        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: keptURL.path(percentEncoded: false)), "completed download preserved")
        XCTAssertTrue(fm.fileExists(atPath: importedURL.path(percentEncoded: false)), "imported file preserved")
        XCTAssertTrue(fm.fileExists(atPath: queuedPartURL.path(percentEncoded: false)), "queued .part preserved")
        XCTAssertFalse(fm.fileExists(atPath: orphanAudio.path(percentEncoded: false)), "orphan audio reclaimed")
        XCTAssertFalse(fm.fileExists(atPath: orphanPart.path(percentEncoded: false)), "orphan .part reclaimed")
        XCTAssertFalse(fm.fileExists(atPath: orphanTagging.path(percentEncoded: false)), "orphan .tagging reclaimed")

        gate.open()
        harness.network.send(.wifi)
        await harness.manager.waitUntilIdle()
    }

    // MARK: - Helpers

    nonisolated private static func rangeResponse(
        _ body: Data, headers extra: [String: String] = [:]
    ) -> URLProtocolStub.Responder {
        { request in
            var response = try rangeResponder(body)(request)
            for (k, v) in extra { response.headers[k] = v }
            return response
        }
    }

    /// Real offline playback check: decode from start, seek to middle via `timeRange`, check
    /// `AVAsset.load(.commonMetadata)` + `EmbeddedTags`, and load embedded lyrics offline.
    private func verifyOfflinePlayback(
        file: URL,
        expectedDuration: Double,
        title: String,
        artist: String,
        album: String?,
        plainLyrics: String,
        expectedLyricWords: String
    ) async throws {
        let asset = AVURLAsset(url: file)
        let playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)

        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, expectedDuration, accuracy: 0.35)

        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let audioTrack = try XCTUnwrap(tracks.first)

        // 1. Decode from start.
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(
            track: audioTrack,
            outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM]
        )
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var totalFrames = 0
        var sawNonZeroAudio = false
        while let sample = output.copyNextSampleBuffer() {
            totalFrames += CMSampleBufferGetNumSamples(sample)
            if !sawNonZeroAudio, let block = CMSampleBufferGetDataBuffer(sample) {
                var length = 0
                var pointer: UnsafeMutablePointer<Int8>?
                if CMBlockBufferGetDataPointer(
                    block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length, dataPointerOut: &pointer
                ) == kCMBlockBufferNoErr, let pointer {
                    let bytes = UnsafeRawBufferPointer(start: pointer, count: length)
                    sawNonZeroAudio = bytes.contains { $0 != 0 }
                }
            }
        }
        XCTAssertEqual(reader.status, .completed, "reader failed: \(String(describing: reader.error))")
        XCTAssertGreaterThan(totalFrames, Int(expectedDuration * 44_100 * 0.8))
        XCTAssertTrue(sawNonZeroAudio, "decoded PCM buffer should contain real audio samples")

        // 2. Seek into the middle via timeRange and decode from there.
        let seekStart = CMTime(seconds: expectedDuration / 2, preferredTimescale: 44_100)
        let remaining = CMTimeSubtract(duration, seekStart)
        let seekReader = try AVAssetReader(asset: asset)
        seekReader.timeRange = CMTimeRange(start: seekStart, duration: remaining)
        let seekOutput = AVAssetReaderTrackOutput(
            track: audioTrack,
            outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM]
        )
        seekReader.add(seekOutput)
        XCTAssertTrue(seekReader.startReading())
        var seekFrames = 0
        var firstPTS: CMTime?
        while let sample = seekOutput.copyNextSampleBuffer() {
            if firstPTS == nil { firstPTS = CMSampleBufferGetPresentationTimeStamp(sample) }
            seekFrames += CMSampleBufferGetNumSamples(sample)
        }
        XCTAssertEqual(seekReader.status, .completed, "seek reader failed: \(String(describing: seekReader.error))")
        XCTAssertGreaterThan(seekFrames, 0)
        XCTAssertLessThan(seekFrames, totalFrames)
        let ptsSeconds = try XCTUnwrap(firstPTS?.seconds)
        XCTAssertGreaterThanOrEqual(ptsSeconds, expectedDuration / 2 - 0.25)

        // 3. Embedded metadata via AVAsset.load(.commonMetadata) and EmbeddedTags.
        let common = try await asset.load(.commonMetadata)
        let commonTitle = try await common.first { $0.commonKey == .commonKeyTitle }?.load(.stringValue)
        let commonArtist = try await common.first { $0.commonKey == .commonKeyArtist }?.load(.stringValue)
        XCTAssertEqual(commonTitle, title)
        XCTAssertEqual(commonArtist, artist)
        if let album {
            let commonAlbum = try await common.first { $0.commonKey == .commonKeyAlbumName }?.load(.stringValue)
            XCTAssertEqual(commonAlbum, album)
        }

        let tags = await EmbeddedTags.read(from: file)
        XCTAssertEqual(tags.title, title)
        XCTAssertEqual(tags.artist, artist)
        XCTAssertEqual(tags.album, album)
        XCTAssertEqual(tags.lyrics, plainLyrics)

        // 4. Offline lyrics load with zero network activity.
        #if TEST_DEPENDENCY_LYRICS
            let offlineLines = await EmbeddedLyrics.lyrics(forFileAt: file)
            XCTAssertEqual(offlineLines?.map(\.text), [expectedLyricWords])

            let offlineStub = URLProtocolStub()
            let offlineRepo = LyricsRepository(session: offlineStub.makeSession())
            let lyricsSession = LyricsSession(repository: offlineRepo)
            let lyricsTrack = LyricsTrack(
                videoId: "offline-\(title)",
                title: title,
                artist: artist,
                album: album,
                durationMs: 0,
                localFileURL: file
            )
            lyricsSession.load(
                lyricsTrack,
                preferences: LyricsPreferences(enabledSources: [.lrcLib], sourceOrder: [.lrcLib])
            )
            await waitUntil("offline lyrics session checked") { lyricsSession.isChecked }
            XCTAssertEqual(lyricsSession.lines?.map(\.text), [expectedLyricWords])
            XCTAssertNil(lyricsSession.source)
            XCTAssertTrue(offlineStub.requests.isEmpty, "offline lyrics must not touch network")
        #endif
    }
}

private final class OutOfSpaceTransport: DownloadTransport, @unchecked Sendable {
    private let wrapped: any DownloadTransport
    private let failAfterDownloads: Int
    private let error: Error
    private let lock = NSLock()
    private var count = 0

    init(wrapping wrapped: any DownloadTransport, failAfterDownloads: Int, error: Error) {
        self.wrapped = wrapped
        self.failAfterDownloads = failAfterDownloads
        self.error = error
    }

    func download(
        _ request: URLRequest,
        key: String,
        progress: (@Sendable (Int64, Int64?) -> Void)?
    ) async throws -> TransportResult {
        let current = lock.withLock {
            count += 1
            return count
        }
        if current > failAfterDownloads {
            throw error
        }
        return try await wrapped.download(request, key: key, progress: progress)
    }

    func detachAll() { wrapped.detachAll() }
    func discardResults(keepingPrefixes prefixes: Set<String>) { wrapped.discardResults(keepingPrefixes: prefixes) }
    func handleBackgroundEvents(completion: @escaping @Sendable () -> Void) {
        wrapped.handleBackgroundEvents(completion: completion)
    }
}
