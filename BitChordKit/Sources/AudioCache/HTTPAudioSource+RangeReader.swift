import BitChordCore
import Foundation

extension HTTPAudioSource {

    // MARK: Chunking

    /// Reads one span of the stream as a run of bounded ranges.
    ///
    /// A range that ends early is re-opened for the part that didn't arrive, which is also how the
    /// step to the next range happens. ``maxEmptyRanges`` in a row with nothing in them ends the
    /// read: that is what stops a server that has decided to send nothing from spinning here
    /// forever. Used by one consumer at a time (the unfolding stream calls `next()` serially).
    ///
    /// SAFETY: Driven serially by a single unfolding stream consumer (`next()` is never re-entered concurrently).
    final class RangeReader: @unchecked Sendable {
        private struct Chunk {
            let url: URL
            let start: Int64
            /// Where this request's bytes stop being wanted.
            var end: Int64
            var delivered: Int64 = 0
            /// Bytes to drop off the front: a server that ignored the range sends from byte 0.
            var skip: Int64 = 0
        }

        private let source: HTTPAudioSource
        private let end: Int64
        private let usesPrimed: Bool
        private var position: Int64
        private var chunk: Chunk?
        private var events: AsyncThrowingStream<Event, Error>.Iterator?
        private var emptyInARow = 0
        /// The range start whose refusal was already answered with a re-mint: once per range, not
        /// forever.
        private var reMintedAt: Int64?
        private var done = false
        private(set) var responseMimeType: String?
        /// The file's first bytes, held back while they are only spaces: an opening split across
        /// reads must still be judged whole.
        private var opening = Data()

        init(source: HTTPAudioSource, range: Range<Int64>, usesPrimed: Bool) {
            self.source = source
            self.position = range.lowerBound
            self.end = range.upperBound
            self.usesPrimed = usesPrimed
        }

        func next() async throws -> Data? {
            while !done {
                try Task.checkCancellation()
                if position >= end {
                    break
                }
                guard chunk != nil, var iterator = events else {
                    if usesPrimed, let head = source.takePrimed(at: position, end: end) {
                        position += Int64(head.count)
                        return head
                    }
                    if emptyInARow >= HTTPAudioSource.maxEmptyRanges { break }
                    try await open()
                    continue
                }
                let event = try await iterator.next()
                events = iterator
                guard let event else {
                    // The request ended; a short one is reopened for the rest on the next pass.
                    let delivered = chunk?.delivered ?? 0
                    closeChunk()
                    emptyInARow = delivered == 0 ? emptyInARow + 1 : 0
                    if let total = source.lengthIfKnown, position >= total { break }
                    continue
                }
                switch event {
                case .response(let response):
                    try await handle(response)
                case .data(let raw):
                    var piece = raw
                    if position == 0 {
                        // The file's opening is never markup: a captive portal's page, however it
                        // is labelled and whatever length it states, is refused before it is kept.
                        // No audio opens with spaces, so holding them back delays nothing.
                        opening.append(raw)
                        if HTTPAudioSource.isBlank(opening: opening) { continue }
                        piece = opening
                        opening = Data()
                        if HTTPAudioSource.isWebPage(opening: piece) {
                            let host = chunk?.url.host() ?? "stream"
                            source.forgetRefusedLength()
                            closeChunk()
                            throw AudioCacheError.badResponse("a web page, not audio (a captive portal?) from \(host)")
                        }
                    }
                    if let data = take(piece) { return data }
                }
            }
            done = true
            closeChunk()
            return nil
        }

        private func open() async throws {
            let stream = try await source.currentStream()
            let limit = source.rangesAreIgnored ? Int64.max : source.splitBytes(for: stream.url)
            let chunkEnd = limit >= end - position ? end : position + limit
            var request = URLRequest(url: stream.url)
            for (name, value) in stream.headers { request.setValue(value, forHTTPHeaderField: name) }
            if request.value(forHTTPHeaderField: "Accept-Encoding") == nil {
                // Byte offsets must mean bytes of the file, not of a compressed transfer.
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            }
            let openEnded = chunkEnd == .max
            request.setValue(
                openEnded ? "bytes=\(position)-" : "bytes=\(position)-\(chunkEnd - 1)", forHTTPHeaderField: "Range")
            source.logRequest(position..<chunkEnd)
            chunk = Chunk(url: stream.url, start: position, end: chunkEnd)
            events = HTTPAudioSource.events(for: request, session: source.session).makeAsyncIterator()
        }

        /// Dropping the iterator is what cancels an unfinished request.
        private func closeChunk() {
            chunk = nil
            events = nil
            opening = Data() // held bytes belong to the request they came on
        }

        private func handle(_ response: HTTPURLResponse) async throws {
            guard var current = chunk else { return }
            responseMimeType = response.mimeType
            // A captive portal answers a plain-HTTP stream with its sign-in page. Taken as audio,
            // the page became the whole track on disk, served without asking again.
            if (200..<300).contains(response.statusCode), HTTPAudioSource.isWebPage(response) {
                closeChunk()
                throw AudioCacheError.badResponse(
                    "a web page, not audio (a captive portal?) from \(current.url.host() ?? "stream")")
            }
            switch response.statusCode {
            case 206:
                guard let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
                    let parsed = HTTPAudioSource.parseContentRange(contentRange)
                else {
                    throw AudioCacheError.badResponse("206 without a usable Content-Range")
                }
                guard parsed.start == current.start else {
                    throw AudioCacheError.badResponse("asked for \(current.start), got \(parsed.start)")
                }
                if let total = parsed.total { try source.checkLength(total) }
            case 200:
                // The server ignored the range and is sending the whole file. Take it from where
                // it's wanted, to the end of the whole read rather than of this range, and stop
                // splitting: every further range would be answered from byte zero again.
                source.noteRangesIgnored()
                current.skip = current.start
                current.end = end
                chunk = current
                if response.expectedContentLength > 0 { try source.checkLength(response.expectedContentLength) }
            case 416:
                // Nothing at or past this offset: the resource is shorter than asked.
                done = true
                closeChunk()
            case let code where HTTPAudioSource.refusalCodes.contains(code):
                // Which client minted the URL is the first thing worth knowing when a range is
                // refused, and it isn't recoverable from anywhere else by the time this surfaces
                // as a playback error.
                let url = current.url
                let client =
                    HTTPAudioSource.queryValue("c", in: url) ?? url.host() ?? String(url.absoluteString.prefix(120))
                TrackLog.w(
                    HTTPAudioSource.category,
                    """
                    range \(current.start)-\(current.end == .max ? "" : String(current.end - 1)) refused\
                     (\(code)) for \(client)
                    """
                )
                // This is the only place a refusal of the real fetch is seen. Handed back, it is
                // the one piece of evidence that retiring the client rests on.
                source.onRefused?(url, code)
                closeChunk()
                guard source.canReMint, reMintedAt != current.start else {
                    throw AudioCacheError.httpStatus(code, url: url)
                }
                reMintedAt = current.start
                _ = try await source.refresh(replacing: url)
            default:
                // Logged as Android's ChunkedDataSource logs every refused open (a 429, a 5xx), or the
                // track's log shows a failure with no word of who refused it.
                let url = current.url
                let client =
                    HTTPAudioSource.queryValue("c", in: url) ?? url.host() ?? String(url.absoluteString.prefix(120))
                TrackLog.w(
                    HTTPAudioSource.category,
                    """
                    range \(current.start)-\(current.end == .max ? "" : String(current.end - 1)) refused\
                     (\(response.statusCode)) for \(client)
                    """
                )
                // Handed back as Android's ChunkedDataSource did with every refused status: the
                // resolver is what decides whether a status says anything about the client.
                source.onRefused?(current.url, response.statusCode)
                closeChunk()
                throw AudioCacheError.httpStatus(response.statusCode, url: current.url)
            }
        }

        private func take(_ raw: Data) -> Data? {
            guard var current = chunk else { return nil }
            var piece = raw[...]
            if current.skip > 0 {
                let dropped = min(current.skip, Int64(piece.count))
                current.skip -= dropped
                piece = piece.dropFirst(Int(dropped))
            }
            let room = min(current.end, end) - position
            if Int64(piece.count) > room { piece = piece.prefix(Int(max(0, room))) }
            current.delivered += Int64(piece.count)
            position += Int64(piece.count)
            chunk = current
            if position >= min(current.end, end) {
                // All this request was for; anything else it sends is not wanted.
                closeChunk()
                emptyInARow = 0
            }
            return piece.isEmpty ? nil : Data(piece)
        }
    }

    // MARK: Shared state for readers

    fileprivate var rangesAreIgnored: Bool { lockedState.withLock { $0.rangesUnsupported } }
    fileprivate func noteRangesIgnored() { lockedState.withLock { $0.rangesUnsupported = true } }
    fileprivate var lengthIfKnown: Int64? { lockedState.withLock { $0.knownLength } }
    fileprivate var canReMint: Bool { resolver != nil }
    fileprivate func logRequest(_ range: Range<Int64>) { lockedState.withLock { $0.requestLog.append(range) } }

    /// A response refused as a page stated the page's length, not the track's: back to what the
    /// resolver said, so a later contentInfo asks again instead of answering with it.
    fileprivate func forgetRefusedLength() {
        lockedState.withLock { state in
            state.knownLength = state.current.flatMap { $0.contentLength ?? Self.declaredLength(of: $0.url) }
        }
    }

    fileprivate func checkLength(_ total: Int64) throws {
        let (known, expected): (Int64?, Int64?) = lockedState.withLock { state in
            // A total the entry refuses describes a file this source won't serve it; not recorded.
            if state.knownLength == nil, state.expectedLength == nil || state.expectedLength == total {
                state.knownLength = total
            }
            return (state.knownLength, state.expectedLength)
        }
        if let expected, expected != total {
            throw AudioCacheError.contentChanged(key: nil, expected: expected, actual: total)
        }
        if let known, known != total {
            throw AudioCacheError.contentChanged(key: nil, expected: known, actual: total)
        }
    }

    fileprivate func takePrimed(at position: Int64, end: Int64) -> Data? {
        lockedState.withLock { state in
            guard let primed = state.primed, primed.start == position, !primed.data.isEmpty else { return nil }
            state.primed = nil
            let count = min(Int64(primed.data.count), end - position)
            return primed.data.prefix(Int(count))
        }
    }
}
