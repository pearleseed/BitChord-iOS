import BitChordCore
import Foundation

// Ports download/Downloader.kt, plus the fetching half of OfflineHls.kt / OfflineDash.kt.

/// What a transfer reports back to the queue while it runs. Everything here is called from the
/// transfer's own task and must not block.
struct TransferHooks: Sendable {
    /// Revalidate the actual rendition, including replacements after expiry or refusal.
    let checkStream: @Sendable (ResolvedStream) throws -> Void
    /// Holds until the Wi-Fi-only policy allows the current connection (returns at once otherwise).
    let waitForNetwork: @Sendable () async throws -> Void
    /// Whether requests may use expensive/constrained networks right now (false under Wi-Fi only).
    let allowsMeteredNetwork: @Sendable () async -> Bool
    /// Bytes (or segments) done so far, and the total.
    let progress: @Sendable (_ done: Int64, _ total: Int64) -> Void
    /// A durable point to resume from after a relaunch; persisted by the queue.
    let checkpoint: @Sendable (TransferCheckpoint) async -> Void
    /// Resolves the track again, at the same request as the first time.
    let reresolve: @Sendable () async throws -> ResolvedStream
    /// Tells the resolver a URL it handed over has been refused mid-download.
    var refused: @Sendable (_ url: URL, _ statusCode: Int) async -> Void = { _, _ in }
}

/// Where a transfer had got to, as much as a relaunch needs to carry on from there.
struct TransferCheckpoint: Codable, Hashable, Sendable {
    /// Bytes in the part file that are known good.
    var written: Int64
    /// The stream currently being read (it changes after a re-resolve).
    var stream: ResolvedStream
    /// Whether the one re-resolve a refusal is allowed has been spent.
    var reresolved: Bool
    /// Packages: the next segment to fetch, and every segment URL (init first).
    var nextSegment: Int = 0
    var segments: [URL]?
    /// HTTP entity validators persisted across launches so changed entities never inherit old bytes.
    var etag: String?
    var lastModified: String?
    /// Updated total byte count when a restarted download detects a changed entity length.
    var expectedLength: Int64?
    /// Incremented on validator reset so restarted transfers never collide with prior staged keys.
    var attempt: Int = 0

    init(
        written: Int64,
        stream: ResolvedStream,
        reresolved: Bool,
        nextSegment: Int = 0,
        segments: [URL]? = nil,
        etag: String? = nil,
        lastModified: String? = nil,
        expectedLength: Int64? = nil,
        attempt: Int = 0
    ) {
        self.written = written
        self.stream = stream
        self.reresolved = reresolved
        self.nextSegment = nextSegment
        self.segments = segments
        self.etag = etag
        self.lastModified = lastModified
        self.expectedLength = expectedLength
        self.attempt = attempt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        written = try container.decode(Int64.self, forKey: .written)
        stream = try container.decode(ResolvedStream.self, forKey: .stream)
        reresolved = try container.decode(Bool.self, forKey: .reresolved)
        nextSegment = try container.decodeIfPresent(Int.self, forKey: .nextSegment) ?? 0
        segments = try container.decodeIfPresent([URL].self, forKey: .segments)
        etag = try container.decodeIfPresent(String.self, forKey: .etag)
        lastModified = try container.decodeIfPresent(String.self, forKey: .lastModified)
        expectedLength = try container.decodeIfPresent(Int64.self, forKey: .expectedLength)
        attempt = try container.decodeIfPresent(Int.self, forKey: .attempt) ?? 0
    }
}

/// What a probe of a source URL found at the front of the file (Android `isDirectAudioFile`).
enum ProbedContainer: Equatable {
    case hlsPlaylist
    case dashManifest
    case flac
    case mp4
    case mp3
    case wav
    /// Bytes arrived but nothing here recognises them.
    case unknown
    /// The server refused the probe.
    case refused(status: Int)
}

/// Pulls a resolved stream onto disk.
///
/// Two things are not obvious and both are load-bearing (from the Android original):
///
/// - **Bounded ranges, not one long GET, for googlevideo.** googlevideo paces a continuous response
///   down to roughly playback speed — about 15 kB/s against 5.7 MB/s for the same bytes asked for
///   as ranges. So YouTube audio is fetched as a run of ranged requests, each one its own download
///   task (which also makes each a resumable unit: a relaunch picks up at the last whole range).
/// - **The client's own headers.** googlevideo compares the identity baked into a URL (`c=`,
///   `cver=`) against the request that comes back for the bytes, and anything else is a 403. The
///   resolver hands those headers over as ``ResolvedStream/headers``; every request carries them.
///
/// Sequential rather than parallel within a track: ranges are served at line rate and splitting a
/// four-megabyte track across connections buys nothing a user could perceive.
///
/// None of that is true of a stream from a configured source, which is what ``fetchDirect`` is for.
struct Downloader: Sendable {
    let transport: any DownloadTransport
    /// For the small requests — length probes, container sniffing, manifests — that aren't worth a
    /// background task.
    let http: URLSession
    /// The largest range asked for at once; matches the read-ahead size. Large enough to amortise,
    /// small enough to cancel promptly.
    let chunkBytes: Int64
    /// Waits between attempts at one request after a transient network failure.
    let retryDelays: [Double]
    /// The text of a playlist that lives on this device rather than on a server: a source's DASH
    /// manifest is converted to an HLS playlist under an app-private scheme for the player, and
    /// URLSession can't fetch that scheme ("unsupported URL", -1002). Nil for any other URL.
    var localPlaylist: (@Sendable (URL) -> String?)?

    static let refusalCodes: Set<Int> = [403, 404, 410]

}

extension Downloader {

    // MARK: Progressive, ranged (googlevideo)

    /// Fetches `stream` into `part` from `checkpoint.written` onwards, as bounded ranges.
    ///
    /// - Parameter initialTotal: how many bytes the whole track is; see ``contentLength(of:)``.
    /// - Returns: how many bytes the part file holds when done.
    func fetchRanged(
        jobKey: String,
        part: URL,
        total initialTotal: Int64,
        from checkpoint: TransferCheckpoint,
        hooks: TransferHooks
    ) async throws -> Int64 {
        var state = checkpoint
        var total = state.expectedLength ?? initialTotal
        var restartedOnMismatch = false
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(state.written))

        while state.written < total {
            try Task.checkCancellation()
            try await hooks.waitForNetwork()

            // A URL that sat out a long Wi-Fi wait, or a relaunch days later, has expired: resolve
            // again before asking, and validate against the persisted entity before continuing.
            if state.stream.isExpired() {
                let fresh = try await hooks.reresolve()
                if try await applyStreamRefresh(
                    fresh, handle: handle, state: &state, total: &total,
                    restartedOnMismatch: &restartedOnMismatch, hooks: hooks,
                    failOnLengthMoveWithoutValidators: false)
                {
                    continue
                }
            }

            let url = state.stream.url
            let length = min(chunkBytes, Self.rangeBytes(for: url), total - state.written)
            var request = URLRequest(url: url)
            for (name, value) in state.stream.headers { request.setValue(value, forHTTPHeaderField: name) }
            request.setValue("bytes=\(state.written)-\(state.written + length - 1)", forHTTPHeaderField: "Range")
            let base = state.written
            let expectedTotal = total
            let prefix = state.attempt == 0 ? "" : "a\(state.attempt)-"
            let key = "\(jobKey)@\(prefix)\(state.written)"
            let result = try await transfer(
                request, stream: state.stream, key: key, hooks: hooks
            ) { received, _ in
                hooks.progress(base + min(received, length), expectedTotal)
            }
            defer { try? FileManager.default.removeItem(at: result.fileURL) }
            // The range's own status in the shareable log (what was *requested*; a stopped-short
            // range is asked for again from where it truly stopped): a paste then shows where
            // the transfer got to and what the server said, not just the row's one-line verdict.
            TrackLog.d("Downloads", "range \(base)+\(length) requested: HTTP \(result.statusCode)")

            // A URL that served its opening and then refuses is the one failure worth a second
            // attempt: the identity behind it was stood down mid-download, not the track gone.
            if Self.refusalCodes.contains(result.statusCode) {
                // Told first, whether or not a retry is left: it is what stops the next track, or
                // this one's second attempt, being handed the same identity.
                await hooks.refused(url, result.statusCode)
                if state.reresolved {
                    throw DownloadError("Download refused after \(state.written)B (HTTP \(result.statusCode))")
                }
                state.reresolved = true
                TrackLog.w("Downloads", "re-resolving \(jobKey) after HTTP \(result.statusCode) at \(state.written)")
                let fresh = try await hooks.reresolve()
                _ = try await applyStreamRefresh(
                    fresh, handle: handle, state: &state, total: &total,
                    restartedOnMismatch: &restartedOnMismatch, hooks: hooks,
                    failOnLengthMoveWithoutValidators: true)
                continue
            }
            if result.statusCode == 416, state.written > 0 {
                guard !restartedOnMismatch else { throw Self.httpFailure(416) }
                restartedOnMismatch = true
                var probed = StreamProbeInfo(
                    length: Self.totalLength(fromContentRange: result.header("Content-Range")),
                    etag: nil,
                    lastModified: nil
                )
                if probed.length == nil {
                    probed = try await probeStreamInfo(of: state.stream, ignoringDeclaredLength: true)
                }
                if let measured = probed.length, measured > 0 {
                    total = measured
                }
                try await Self.resetPartFile(handle, state: &state, hooks: hooks, expectedLength: total)
                continue
            }
            guard (200..<300).contains(result.statusCode) else {
                throw Self.httpFailure(result.statusCode)
            }
            let responseETag = DownloadRestart.normalizedValidator(result.header("ETag"))
            let responseLastModified = DownloadRestart.normalizedValidator(result.header("Last-Modified"))
            let responseTotal: Int64? =
                if result.statusCode == 206, let header = result.header("Content-Range"),
                    let range = BitChordHTTP.parseContentRange(header), range.start == base
                {
                    range.total
                } else if result.statusCode == 200 {
                    result.byteCount
                } else {
                    nil
                }
            if state.written == 0 {
                if restartedOnMismatch, let responseTotal, responseTotal > 0, responseTotal != total {
                    total = responseTotal
                }
                state.etag = state.etag ?? responseETag
                state.lastModified = state.lastModified ?? responseLastModified
                state.expectedLength = total
            } else {
                let matches = DownloadRestart.entityMatches(
                    expectedETag: state.etag,
                    expectedLastModified: state.lastModified,
                    expectedLength: total,
                    actualETag: responseETag,
                    actualLastModified: responseLastModified,
                    actualLength: responseTotal
                )
                if !matches {
                    guard !restartedOnMismatch else {
                        throw DownloadError("The stream changed mid-download — try again")
                    }
                    restartedOnMismatch = true
                    if let responseTotal, responseTotal > 0 { total = responseTotal }
                    try await Self.resetPartFile(handle, state: &state, hooks: hooks, expectedLength: total)
                    continue
                }
                state.etag = state.etag ?? responseETag
                state.lastModified = state.lastModified ?? responseLastModified
            }
            // A server that ignores Range answers 200 with the whole file. From the start that is
            // simply the file; anywhere else it would splice the opening into the middle.
            let limit = try Self.validatedLength(of: result, base: base, length: length, total: total)
            let appended = try Self.append(result.fileURL, to: handle, limit: limit)
            // A range that stops short is not fatal — the next pass asks for what is left — but one
            // that yields nothing at all would loop here forever.
            guard appended > 0 else { throw DownloadError("Download stalled at \(state.written)B") }
            state.written += appended
            hooks.progress(state.written, total)
            await hooks.checkpoint(state)
        }
        try handle.synchronize()
        return state.written
    }

    /// Validate the actual file before touching the checkpoint. A shorter, correctly
    /// labelled slice is usable, but a duplicate slice can silently corrupt the track.
    private static func validatedLength(
        of result: TransportResult, base: Int64, length: Int64, total: Int64
    ) throws -> Int64 {
        let size = result.byteCount
        let unexpected = DownloadError("The server returned an unexpected byte range — try again")
        if result.statusCode == 200 {
            guard base == 0 else { throw DownloadError("The server ignored the requested range — try again") }
            guard size == total else { throw unexpected }
            return total
        }
        guard result.statusCode == 206, let header = result.header("Content-Range"),
            let range = BitChordHTTP.parseContentRange(header), range.start == base,
            range.end < base + length, range.total == nil || range.total == total,
            size == range.end - base + 1
        else { throw unexpected }
        return range.end - base + 1
    }

    private func applyStreamRefresh(
        _ fresh: ResolvedStream,
        handle: FileHandle,
        state: inout TransferCheckpoint,
        total: inout Int64,
        restartedOnMismatch: inout Bool,
        hooks: TransferHooks,
        failOnLengthMoveWithoutValidators: Bool
    ) async throws -> Bool {
        let probe = try await probeStreamInfo(of: fresh)
        let hasValidators =
            state.etag != nil || state.lastModified != nil || probe.etag != nil || probe.lastModified != nil
        if failOnLengthMoveWithoutValidators, !hasValidators {
            // Resolving again without validators can land on another format; splicing it onto the
            // first produces a file of the right length that doesn't play.
            guard probe.length == total else {
                throw DownloadError("The stream changed mid-download — try again")
            }
            state.stream = fresh
            await hooks.checkpoint(state)
            return false
        }
        guard let freshLength = probe.length else {
            throw DownloadError("The stream changed mid-download — try again")
        }
        let matches = DownloadRestart.entityMatches(
            expectedETag: state.etag,
            expectedLastModified: state.lastModified,
            expectedLength: total,
            actualETag: probe.etag,
            actualLastModified: probe.lastModified,
            actualLength: freshLength
        )
        if !matches {
            if state.written > 0 {
                guard !restartedOnMismatch else {
                    throw DownloadError("The stream changed mid-download — try again")
                }
                restartedOnMismatch = true
                state.stream = fresh
                total = freshLength
                try await Self.resetPartFile(
                    handle, state: &state, hooks: hooks, etag: probe.etag, lastModified: probe.lastModified,
                    expectedLength: freshLength)
                return true
            }
            total = freshLength
            state.expectedLength = freshLength
            state.etag = probe.etag
            state.lastModified = probe.lastModified
        }
        state.stream = fresh
        await hooks.checkpoint(state)
        return false
    }

    struct StreamProbeInfo: Sendable {
        let length: Int64?
        let etag: String?
        let lastModified: String?
    }

    func probeStreamInfo(of stream: ResolvedStream, ignoringDeclaredLength: Bool = false) async throws
        -> StreamProbeInfo
    {
        if !ignoringDeclaredLength {
            if let clen = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "clen" })?.value.flatMap({ Int64($0) }), clen > 0
            {
                return StreamProbeInfo(length: clen, etag: nil, lastModified: nil)
            }
            if let stated = stream.contentLength, stated > 0 {
                return StreamProbeInfo(length: stated, etag: nil, lastModified: nil)
            }
        }
        var request = URLRequest(url: stream.url)
        for (name, value) in stream.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        do {
            let (_, response) = try await http.data(for: request)
            let httpResponse = response as? HTTPURLResponse
            let range = httpResponse?.value(forHTTPHeaderField: "Content-Range")
            let total = Self.totalLength(fromContentRange: range)
            let etag = DownloadRestart.normalizedValidator(httpResponse?.value(forHTTPHeaderField: "ETag"))
            let lastModified = DownloadRestart.normalizedValidator(
                httpResponse?.value(forHTTPHeaderField: "Last-Modified"))
            return StreamProbeInfo(length: total, etag: etag, lastModified: lastModified)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            DebugLog.w("Downloads", "could not measure the track", error: error)
            return StreamProbeInfo(length: nil, etag: nil, lastModified: nil)
        }
    }

    static func totalLength(fromContentRange header: String?) -> Int64? {
        guard let total = header?.split(separator: "/").last.flatMap({ Int64($0) }), total > 0 else { return nil }
        return total
    }

    static func resetPartFile(
        _ handle: FileHandle,
        state: inout TransferCheckpoint,
        hooks: TransferHooks,
        etag: String? = nil,
        lastModified: String? = nil,
        expectedLength: Int64? = nil
    ) async throws {
        state.written = Int64(DownloadRestart.resumeOffset(written: Int(state.written), validatorMatches: false))
        state.nextSegment = 0
        state.attempt += 1
        state.etag = etag
        state.lastModified = lastModified
        if let expectedLength { state.expectedLength = expectedLength }
        try handle.truncate(atOffset: 0)
        try handle.seek(toOffset: 0)
        try handle.synchronize()
        await hooks.checkpoint(state)
    }

    /// How many bytes the whole track is.
    ///
    /// Every progressive googlevideo URL carries it as `clen`, which costs no request at all; a
    /// resolver may state it too. The `bytes=0-0` probe behind those is for the URLs that don't, and
    /// reads the total out of the `Content-Range` header of a one-byte response.
    func contentLength(of stream: ResolvedStream) async throws -> Int64? {
        try await probeStreamInfo(of: stream).length
    }

    /// The largest single range googlevideo reliably serves for `url`'s client (Android
    /// `PlayerClient.rangeBytesFor`): half a megabyte for ANDROID_VR and TVHTML5_SIMPLY URLs, a
    /// megabyte for the rest, and no limit off googlevideo.
    static func rangeBytes(for url: URL) -> Int64 {
        guard isGoogleVideo(url) else { return .max }
        let client = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "c" })?.value?.uppercased()
        if client == "ANDROID_VR" || client?.hasPrefix("TVHTML5_SIMPLY") == true { return 512 * 1024 }
        return 1024 * 1024
    }

    static func isGoogleVideo(_ url: URL) -> Bool {
        url.host()?.lowercased().hasSuffix("googlevideo.com") == true
    }

    // MARK: Progressive, one GET (sources)

    /// Fetches `url` into `part` in one GET, for a stream that isn't googlevideo's.
    ///
    /// Deliberately not a parameterised ``fetchRanged``: the chunk loop exists to defeat googlevideo's
    /// pacing and nothing else paces bytes that way, while a server that ignores `Range` would have
    /// that loop write the opening of the file into the middle. There is no re-resolve on a refusal
    /// either: a source's URL that stops working has a server behind it with its own reasons.
    ///
    /// - Returns: how many bytes were written.
    func fetchDirect(jobKey: String, stream: ResolvedStream, part: URL, hooks: TransferHooks) async throws -> Int64 {
        try await hooks.waitForNetwork()
        var activeStream = stream
        if activeStream.isExpired() {
            activeStream = try await hooks.reresolve()
            try hooks.checkStream(activeStream)
        }
        var request = URLRequest(url: activeStream.url)
        for (name, value) in activeStream.headers { request.setValue(value, forHTTPHeaderField: name) }
        let result = try await transfer(request, stream: activeStream, key: "\(jobKey)@direct", hooks: hooks) {
            received, expected in
            // Only with a stated length to measure against: an unstated one leaves the progress
            // indeterminate rather than dividing by zero.
            if let expected { hooks.progress(received, expected) }
        }
        defer { try? FileManager.default.removeItem(at: result.fileURL) }
        guard (200..<300).contains(result.statusCode) else {
            throw Self.httpFailure(result.statusCode)
        }
        // A captive portal answers a plain-HTTP source with its sign-in page, a 200 that passes
        // every other check here. Saved, it became a finished track that can't play.
        if Self.isWebPage(contentType: result.header("Content-Type"), file: result.fileURL) {
            throw DownloadError("The network sent a web page, not the song. Sign in to the Wi-Fi, then try again")
        }
        let total = result.header("Content-Length").flatMap { Int64($0) }.flatMap { $0 > 0 ? $0 : nil }
        let written = result.byteCount
        // A stated length that didn't all arrive: nothing threw, so committing would publish a file
        // that looks whole and stops halfway through the song.
        if let total, written < total {
            throw DownloadError("Download stopped at \(written)B of \(total) — try again")
        }
        guard written > 0 else { throw DownloadError("Download failed: nothing was sent") }
        try? FileManager.default.removeItem(at: part)
        try FileManager.default.moveItem(at: result.fileURL, to: part)
        hooks.progress(written, written)
        return written
    }

    /// Whether a downloaded body is a web page (a captive portal's) rather than media: by its type,
    /// or, when that is missing or wrong, by its first byte. No audio file opens with `<` (ID3,
    /// an MPEG frame, `fLaC`, `RIFF`, an MP4 box size), and every page or XML document does.
    static func isWebPage(contentType: String?, file: URL) -> Bool {
        let type = contentType?.lowercased() ?? ""
        if type.hasPrefix("text/html") || type.hasPrefix("application/xhtml") { return true }
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        let head = String(repairingUTF8: (try? handle.read(upToCount: 64)) ?? Data())
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        return head.hasPrefix("<")
    }

    /// Looks at the first bytes of a source URL before it is allowed to become a download route.
    ///
    /// Some module backends label an HLS master playlist as FLAC; downloading that text faithfully
    /// produces a tiny `.flac` no player can open. On Android a mismatch sent the download to YouTube
    /// instead; on iOS the resolver has already made that choice, so the probe decides how to save
    /// what the URL really is (``DownloadManager`` routes a sniffed playlist to the package saver).
    func probe(_ stream: ResolvedStream) async throws -> ProbedContainer {
        var request = URLRequest(url: stream.url)
        for (name, value) in stream.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("bytes=0-31", forHTTPHeaderField: "Range")
        // Streamed, not `data(for:)`: a server that ignores the Range sends the whole track, and
        // only the first 32 bytes are wanted.
        let (bytes, response) = try await http.bytes(for: request)
        defer { bytes.task.cancel() }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { return .refused(status: status) }
        let type = ((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if type.contains("mpegurl") { return .hlsPlaylist }
        if type.contains("dash+xml") { return .dashManifest }
        var head = Data()
        for try await byte in bytes {
            head.append(byte)
            if head.count == 32 { break }
        }
        return Self.sniff(head)
    }

    static func sniff(_ head: Data) -> ProbedContainer {
        let bytes = [UInt8](head)
        func starts(_ text: String) -> Bool { bytes.starts(with: Array(text.utf8)) }
        let trimmed = Array(
            bytes.drop {
                $0 == 0xEF || $0 == 0xBB || $0 == 0xBF || $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09
            })
        if starts("#EXTM3U") { return .hlsPlaylist }
        if trimmed.starts(with: Array("<?xml".utf8)) || trimmed.starts(with: Array("<MPD".utf8)) {
            return .dashManifest
        }
        if starts("fLaC") { return .flac }
        if bytes.count >= 8, Array(bytes[4..<8]) == Array("ftyp".utf8) { return .mp4 }
        if starts("RIFF") { return .wav }
        if starts("ID3") || (bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] & 0xE0 == 0xE0) { return .mp3 }
        return bytes.isEmpty ? .refused(status: 0) : .unknown
    }
}
