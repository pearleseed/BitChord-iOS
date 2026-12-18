import BitChordCore
import Foundation

extension Downloader {

    // MARK: Offline packages (HLS / DASH)

    struct PackageInfo: Sendable {
        let segments: [URL]
        let etag: String?
        let lastModified: String?
    }

    private struct TextResponse: Sendable {
        let text: String
        let statusCode: Int
        let etag: String?
        let lastModified: String?
    }

    /// The segment list and manifest validators for a stream, init segment first.
    func packageInfo(
        _ stream: ResolvedStream, dash: Bool, check: @Sendable () throws -> Void = {}
    ) async throws -> PackageInfo {
        if dash {
            let response = try await fetchTextResponse(stream.url, headers: stream.headers, what: "DASH manifest")
            let plan = try OfflineDash.parse(response.text)
            let segments = try ([plan.initialization] + plan.media).map { remote in
                guard let url = URL(string: remote, relativeTo: stream.url)?.absoluteURL else {
                    throw OfflinePackageError("Invalid DASH segment")
                }
                return url
            }
            return PackageInfo(segments: segments, etag: response.etag, lastModified: response.lastModified)
        }
        var playlistURL = stream.url
        // One level of indirection at most: a master playlist names media playlists.
        for _ in 0..<2 {
            try check()
            let response = try await fetchTextResponse(playlistURL, headers: stream.headers, what: "HLS playlist")
            // Segments cut out of one file by byte range: the saver fetches whole URLs, so it
            // would write the same media many times over. Refused rather than saved wrong.
            if response.text.range(of: "BYTERANGE", options: .caseInsensitive) != nil {
                throw OfflinePackageError("Byte-range playlists cannot be saved")
            }
            switch try OfflineHls.parse(response.text, base: playlistURL) {
            case .segments(let urls):
                return PackageInfo(segments: urls, etag: response.etag, lastModified: response.lastModified)
            case .variant(let next):
                playlistURL = next
            }
        }
        throw OfflinePackageError("HLS playlist has no fragments")
    }

    /// The segment list for a manifest, init segment first.
    func packageSegments(
        _ stream: ResolvedStream, dash: Bool, check: @Sendable () throws -> Void = {}
    ) async throws -> [URL] {
        try await packageInfo(stream, dash: dash, check: check).segments
    }

    /// Fetches every segment from `checkpoint.nextSegment` on and appends it to `part`, flattened
    /// into one fragmented MP4 — see ``OfflineDash`` for why iOS saves packages that way.
    func fetchPackage(
        jobKey: String, part: URL, dash: Bool, from checkpoint: TransferCheckpoint, hooks: TransferHooks
    ) async throws {
        var state = checkpoint
        guard let initialSegments = state.segments, !initialSegments.isEmpty else {
            throw OfflinePackageError("HLS playlist has no fragments")
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(state.written))
        var restartedOnMismatch = false

        func applyPackageRefresh(
            stream: ResolvedStream,
            info: PackageInfo,
            existingCount: Int
        ) async throws {
            let matches =
                info.segments.count == existingCount
                && DownloadRestart.validatorsMatch(
                    expectedETag: state.etag,
                    expectedLastModified: state.lastModified,
                    actualETag: info.etag,
                    actualLastModified: info.lastModified
                )
            if matches {
                state.stream = stream
                state.segments = info.segments
                await hooks.checkpoint(state)
            } else {
                guard !restartedOnMismatch else {
                    throw OfflinePackageError("The stream changed mid-download — try again")
                }
                restartedOnMismatch = true
                state.stream = stream
                state.segments = info.segments
                try await Self.resetPartFile(
                    handle, state: &state, hooks: hooks, etag: info.etag, lastModified: info.lastModified)
            }
        }

        // Revalidate resumed packages against expired URLs or changed remote manifests before
        // appending more segments onto partial bytes on disk.
        if state.nextSegment > 0 || state.written > 0 {
            if state.stream.isExpired() {
                let fresh = try await hooks.reresolve()
                let freshInfo = try await packageInfo(fresh, dash: dash) { try hooks.checkStream(fresh) }
                try await applyPackageRefresh(
                    stream: fresh, info: freshInfo, existingCount: (state.segments ?? initialSegments).count)
            } else if state.etag != nil || state.lastModified != nil,
                ["http", "https"].contains(state.stream.url.scheme?.lowercased())
            {
                let what = dash ? "DASH manifest" : "HLS playlist"
                let response = try await rawTextResponse(state.stream.url, headers: state.stream.headers, what: what)
                if Self.refusalCodes.contains(response.statusCode) {
                    await hooks.refused(state.stream.url, response.statusCode)
                    if state.reresolved {
                        throw OfflinePackageError("\(what) failed (HTTP \(response.statusCode))")
                    }
                    state.reresolved = true
                    let fresh = try await hooks.reresolve()
                    let freshInfo = try await packageInfo(fresh, dash: dash) { try hooks.checkStream(fresh) }
                    try await applyPackageRefresh(
                        stream: fresh, info: freshInfo, existingCount: (state.segments ?? initialSegments).count)
                } else if (200..<300).contains(response.statusCode) {
                    let currentInfo = try await packageInfo(state.stream, dash: dash, from: response)
                    try await applyPackageRefresh(
                        stream: state.stream, info: currentInfo,
                        existingCount: (state.segments ?? initialSegments).count)
                } else {
                    throw OfflinePackageError("\(what) failed (HTTP \(response.statusCode))")
                }
            }
        }

        while state.nextSegment < (state.segments ?? []).count {
            try Task.checkCancellation()
            try await hooks.waitForNetwork()
            if state.stream.isExpired() {
                let fresh = try await hooks.reresolve()
                let freshInfo = try await packageInfo(fresh, dash: dash) { try hooks.checkStream(fresh) }
                try await applyPackageRefresh(
                    stream: fresh, info: freshInfo, existingCount: (state.segments ?? initialSegments).count)
                continue
            }
            let segments = state.segments ?? []
            let count = Int64(segments.count)
            let index = state.nextSegment
            var request = URLRequest(url: segments[index])
            for (name, value) in state.stream.headers { request.setValue(value, forHTTPHeaderField: name) }
            let prefix = state.attempt == 0 ? "" : "a\(state.attempt)-"
            let key = "\(jobKey)@\(prefix)seg\(index)"
            let result = try await transfer(
                request, stream: state.stream, key: key, hooks: hooks, progress: nil)
            defer { try? FileManager.default.removeItem(at: result.fileURL) }
            if Self.refusalCodes.contains(result.statusCode) {
                await hooks.refused(segments[index], result.statusCode)
                if state.reresolved {
                    throw OfflinePackageError(
                        dash
                            ? "DASH segment failed (HTTP \(result.statusCode))"
                            : "HLS fragment failed (HTTP \(result.statusCode))")
                }
                state.reresolved = true
                let fresh = try await hooks.reresolve()
                let freshInfo = try await packageInfo(fresh, dash: dash) { try hooks.checkStream(fresh) }
                try await applyPackageRefresh(stream: fresh, info: freshInfo, existingCount: segments.count)
                continue
            }
            guard (200..<300).contains(result.statusCode) else {
                throw OfflinePackageError(
                    dash
                        ? "DASH segment failed (HTTP \(result.statusCode))"
                        : "HLS fragment failed (HTTP \(result.statusCode))")
            }
            let body = try Data(contentsOf: result.fileURL)
            guard !body.isEmpty else { throw OfflinePackageError("Empty segment") }
            let flattened = try Self.flatten(body, isInitialization: index == 0)
            try handle.write(contentsOf: flattened)
            state.written += Int64(flattened.count)
            state.nextSegment = index + 1
            hooks.progress(Int64(state.nextSegment), count)
            await hooks.checkpoint(state)
        }
        try handle.synchronize()
    }

    /// The bytes of one segment that belong in a single fragmented MP4.
    ///
    /// The initialisation segment goes in whole (`ftyp` + `moov`). A media segment contributes only
    /// its `moof`/`mdat` pairs: `styp` and `sidx` describe the segment as a separate file and mean
    /// nothing mid-stream. Sample offsets inside a `moof` are relative to it (CMAF requires
    /// default-base-is-moof), so the pairs are position-independent and concatenate cleanly.
    static func flatten(_ segment: Data, isInitialization: Bool) throws -> Data {
        let bytes = [UInt8](segment)
        if bytes.first == 0x47 {
            // MPEG-TS sync byte: AVPlayer won't open concatenated TS from disk.
            throw OfflinePackageError("This stream's format can't be saved on this device")
        }
        let boxes = Mp4Tagger.parseBoxes(bytes, 0, bytes.count)
        if isInitialization {
            guard boxes.contains(where: { $0.type == "moov" }) else {
                throw OfflinePackageError("This stream's format can't be saved on this device")
            }
            return segment
        }
        var out = Data()
        for box in boxes where box.type == "moof" || box.type == "mdat" {
            out.append(contentsOf: bytes[box.offset..<box.end])
        }
        guard !out.isEmpty else { throw OfflinePackageError("This stream's format can't be saved on this device") }
        return out
    }

    func text(_ url: URL, headers: [String: String], what: String) async throws -> String {
        try await fetchTextResponse(url, headers: headers, what: what).text
    }

    private func packageInfo(
        _ stream: ResolvedStream, dash: Bool, from firstResponse: TextResponse
    ) async throws -> PackageInfo {
        if dash {
            let plan = try OfflineDash.parse(firstResponse.text)
            let segments = try ([plan.initialization] + plan.media).map { remote in
                guard let url = URL(string: remote, relativeTo: stream.url)?.absoluteURL else {
                    throw OfflinePackageError("Invalid DASH segment")
                }
                return url
            }
            return PackageInfo(
                segments: segments, etag: firstResponse.etag, lastModified: firstResponse.lastModified)
        }
        if firstResponse.text.range(of: "BYTERANGE", options: .caseInsensitive) != nil {
            throw OfflinePackageError("Byte-range playlists cannot be saved")
        }
        switch try OfflineHls.parse(firstResponse.text, base: stream.url) {
        case .segments(let urls):
            return PackageInfo(segments: urls, etag: firstResponse.etag, lastModified: firstResponse.lastModified)
        case .variant(let next):
            let nextResponse = try await fetchTextResponse(next, headers: stream.headers, what: "HLS playlist")
            if nextResponse.text.range(of: "BYTERANGE", options: .caseInsensitive) != nil {
                throw OfflinePackageError("Byte-range playlists cannot be saved")
            }
            switch try OfflineHls.parse(nextResponse.text, base: next) {
            case .segments(let urls):
                return PackageInfo(segments: urls, etag: nextResponse.etag, lastModified: nextResponse.lastModified)
            case .variant:
                throw OfflinePackageError("HLS playlist has no fragments")
            }
        }
    }

    private func fetchTextResponse(_ url: URL, headers: [String: String], what: String) async throws -> TextResponse {
        let response = try await rawTextResponse(url, headers: headers, what: what)
        guard (200..<300).contains(response.statusCode) else {
            throw OfflinePackageError("\(what) failed (HTTP \(response.statusCode))")
        }
        guard !response.text.isEmpty else { throw OfflinePackageError("Empty \(what)") }
        return response
    }

    private func rawTextResponse(_ url: URL, headers: [String: String], what: String) async throws -> TextResponse {
        if let local = localPlaylist?(url) {
            return TextResponse(text: local, statusCode: 200, etag: nil, lastModified: nil)
        }
        // Nothing but http(s) can be fetched: said plainly rather than as URLSession's -1002.
        guard ["http", "https"].contains(url.scheme?.lowercased()) else {
            throw OfflinePackageError("This stream's playlist can't be read on this device — try again")
        }
        var request = URLRequest(url: url)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await http.data(for: request)
        let httpResponse = response as? HTTPURLResponse
        let status = httpResponse?.statusCode ?? 0
        let etag = DownloadRestart.normalizedValidator(httpResponse?.value(forHTTPHeaderField: "ETag"))
        let lastModified = DownloadRestart.normalizedValidator(httpResponse?.value(forHTTPHeaderField: "Last-Modified"))
        return TextResponse(
            text: String(repairingUTF8: data), statusCode: status, etag: etag, lastModified: lastModified)
    }

    // MARK: One request, with the waits it deserves

    static func httpFailure(_ status: Int) -> DownloadError {
        if status == 401 { return DownloadError("The audio source requires sign-in (HTTP 401)") }
        return DownloadError("Download failed (HTTP \(status))")
    }

    /// One transfer with bounded retries. A retry pauses while the Wi-Fi-only policy waits for an
    /// allowed connection.
    func transfer(
        _ base: URLRequest,
        stream: ResolvedStream,
        key: String,
        hooks: TransferHooks,
        progress: (@Sendable (Int64, Int64?) -> Void)?
    ) async throws -> TransportResult {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            var request = base
            let metered = await hooks.allowsMeteredNetwork()
            request.allowsExpensiveNetworkAccess = metered
            request.allowsConstrainedNetworkAccess = metered
            try hooks.checkStream(stream)
            do {
                return try await transport.download(request, key: key, progress: progress)
            } catch let error as URLError {
                try Task.checkCancellation()
                let refusedMeteredNetwork = !metered && error.networkUnavailableReason != nil
                guard attempt < retryDelays.count, refusedMeteredNetwork || Self.isTransient(error) else { throw error }
                // The monitor can briefly disagree with a URLSession connectivity decision.
                let delay = refusedMeteredNetwork ? max(1, retryDelays[attempt]) : retryDelays[attempt]
                attempt += 1
                let position = key.split(separator: "@").last ?? ""
                TrackLog.d(
                    "Downloads",
                    "retrying transfer \(position) in \(delay)s after NSURLErrorDomain \(error.code.rawValue)")
                try await Task.sleep(for: .seconds(delay))
                try await hooks.waitForNetwork()
            }
        }
    }

    static func isTransient(_ error: URLError) -> Bool {
        switch error.code {
        // URLSession sometimes reports an interrupted transfer with only the generic code.
        // The same byte range can be tried again within the request's retry budget.
        case .unknown, .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
            .cannotFindHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed,
            .secureConnectionFailed, .backgroundSessionWasDisconnected:
            return true
        default:
            return false
        }
    }

    /// Appends up to `limit` bytes of `file` to `handle`, in 64 kB reads.
    static func append(_ file: URL, to handle: FileHandle, limit: Int64) throws -> Int64 {
        let source = try FileHandle(forReadingFrom: file)
        defer { try? source.close() }
        var copied: Int64 = 0
        while copied < limit {
            let wanted = Int(min(Int64(64 * 1024), limit - copied))
            guard let chunk = try source.read(upToCount: wanted), !chunk.isEmpty else { break }
            try handle.write(contentsOf: chunk)
            copied += Int64(chunk.count)
        }
        return copied
    }
}
