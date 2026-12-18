import BitChordCore
import Foundation
import os

// Ports playback/ChunkedDataSource.kt, PlayerClient.rangeBytesFor and the refusal hand-back to
// StreamResolver.onPlaybackRefused.

/// An HTTP(S) stream as a byte source, fetched as a run of bounded ranges instead of one
/// open-ended read.
///
/// googlevideo paces a continuous response down to roughly playback speed: ask for a whole track in
/// one request and it arrives at about 15 kB/s, barely ahead of the rate it is being consumed at.
/// Ask for the same bytes as bounded ranges and each one is served at line rate — measured on the
/// same track, over the same connection, seconds apart:
///
/// ```
///   GET (unbounded)               15.5 kB/s
///   Range: bytes=0-2097151         5.7 MB/s
/// ```
///
/// That is the difference between a player that can build a buffer and one that can only just keep
/// up. So every request this makes is at most ``defaultChunkBytes`` long, narrowed per client by
/// ``rangeBytes(for:)`` (googlevideo refuses ANDROID_VR and TVHTML5_SIMPLY ranges past 512 KB).
/// Longer asks are split, so no caller can exceed the limit. Hosts other than googlevideo aren't
/// throttled that way and get one request per ask, as Android forwarded them unchanged.
///
/// **Headers.** Every request carries the stream's ``ResolvedStream/headers``: googlevideo compares
/// the client baked into the URL with the request fetching the bytes, and throttles or refuses a
/// mismatch; WebDAV needs its Authorization.
///
/// **Expired and refused URLs.** Resolved URLs expire and get re-minted. Every refused range is
/// reported to `onRefused` with its status — the one piece of evidence a resolver needs to retire
/// the client that minted it (StreamResolver's `onPlaybackRefused(url:statusCode:)` fits as is) —
/// and when the status says the URL itself is dead (403, 404, 410) and a resolver closure was
/// given, the URL is re-minted and the range asked again, once per range. A URL already past its `expire` is
/// re-minted before use. A
/// re-minted URL that names a file of a different length throws
/// ``AudioCacheError/contentChanged(key:expected:actual:)`` rather than splicing two encodings.
///
/// **Lazy resolving.** Built with ``init(session:chunkBytes:onRefused:resolve:)`` the URL is only
/// resolved when bytes are actually missing, so a track the cache already holds never costs a
/// resolve (on Android the cache sat outside the resolving data source for the same reason).
public final class HTTPAudioSource: AudioRangeDataSource, Sendable {

    /// Upper bound per googlevideo range (Android's `STREAM_CHUNK_BYTES`); ``rangeBytes(for:)``
    /// narrows it per client.
    public static let defaultChunkBytes: Int64 = 1_024 * 1_024
    /// Statuses that mean "this URL is no good any more" rather than "try later".
    public static let refusalCodes: Set<Int> = [403, 404, 410]
    /// Enough to ride out a truncated range, not enough to hang on a dead one.
    static let maxEmptyRanges = 3
    /// How much a length/type probe asks for when the resolver didn't say. Kept and served as the
    /// start of the first read, so the probe isn't wasted.
    public static let probeBytes: Int64 = 256 * 1_024

    private static let wideRangeBytes: Int64 = 1_024 * 1_024
    private static let narrowRangeBytes: Int64 = 512 * 1_024

    let session: URLSession
    private let chunkBytes: Int64
    let resolver: Resolver?
    let onRefused: RefusalHandler?

    struct State: Sendable {
        var current: ResolvedStream?
        var resolving: Task<ResolvedStream, Error>?
        var knownLength: Int64?
        /// The length the cache recorded for the entry being filled (``expectContentLength(_:)``).
        var expectedLength: Int64?
        var primed: (start: Int64, data: Data)?
        var rangesUnsupported = false
        /// Every range requested, for tests and the nerd-stats log.
        var requestLog: [Range<Int64>] = []
    }

    let lockedState: OSAllocatedUnfairLock<State>

    /// A stream already resolved. `refresh` re-mints it when refused or expired.
    public init(
        stream: ResolvedStream,
        session: URLSession = BitChordHTTP.session,
        chunkBytes: Int64 = HTTPAudioSource.defaultChunkBytes,
        refresh: Resolver? = nil,
        onRefused: RefusalHandler? = nil
    ) {
        self.session = session
        self.chunkBytes = max(1, chunkBytes)
        self.resolver = refresh
        self.onRefused = onRefused
        self.lockedState = OSAllocatedUnfairLock(
            initialState: State(
                current: stream,
                knownLength: stream.contentLength ?? Self.declaredLength(of: stream.url)
            )
        )
    }

    /// A stream resolved on first use (and again when refused or expired).
    public init(
        session: URLSession = BitChordHTTP.session,
        chunkBytes: Int64 = HTTPAudioSource.defaultChunkBytes,
        onRefused: RefusalHandler? = nil,
        resolve: @escaping Resolver
    ) {
        self.session = session
        self.chunkBytes = max(1, chunkBytes)
        self.resolver = resolve
        self.onRefused = onRefused
        self.lockedState = OSAllocatedUnfairLock(initialState: State())
    }

    static let category = "AudioCache"

}

extension HTTPAudioSource {
    public typealias Resolver = @Sendable () async throws -> ResolvedStream
    public typealias RefusalHandler = @Sendable (_ url: URL, _ statusCode: Int) -> Void

    /// Largest single range googlevideo reliably serves for `url`'s client (the `c` query
    /// parameter); unlimited for other hosts. Mirrors InnerTubeX's `mediaRangeChunkSize`.
    public static func rangeBytes(for url: URL) -> Int64 {
        guard let host = url.host()?.lowercased(), host.hasSuffix("googlevideo.com") else { return .max }
        let client = queryValue("c", in: url)?.uppercased()
        if client == "ANDROID_VR" || client?.hasPrefix("TVHTML5_SIMPLY") == true {
            return narrowRangeBytes
        }
        return wideRangeBytes
    }

    /// A page, not media: what a captive portal sends in place of whatever was asked for.
    public static func isWebPage(_ response: HTTPURLResponse) -> Bool {
        guard let type = response.mimeType?.lowercased() else { return false }
        return type == "text/html" || type == "application/xhtml+xml"
    }

    /// Nothing but spaces so far (fewer than the 64 bytes the opening is judged on).
    static func isBlank(opening data: Data) -> Bool {
        data.count < 64
            && String(repairingUTF8: data)
                .trimmingCharacters(
                    in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
                )
                .isEmpty
    }

    /// The same, from how the body opens, for a portal that doesn't say what it is sending. No
    /// audio stream opens with `<` (an MP4 box size, ID3, an MPEG frame, `fLaC`, `OggS`, `RIFF`),
    /// and every page or XML document does.
    static func isWebPage(opening data: Data) -> Bool {
        String(repairingUTF8: data.prefix(64))
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
            .hasPrefix("<")
    }

    /// googlevideo's `clen`: the total size, carried by every progressive URL, free to read.
    public static func declaredLength(of url: URL) -> Int64? {
        queryValue("clen", in: url).flatMap { Int64($0) }
    }

    /// The stream currently in use, if one has been resolved.
    public var resolvedStream: ResolvedStream? { lockedState.withLock { $0.current } }

    public func expectContentLength(_ length: Int64?) {
        lockedState.withLock { $0.expectedLength = length }
    }

    /// What the stream in hand says, never a response's total: a source still to resolve states nothing.
    public var statedContentLength: Int64? {
        lockedState.withLock { state in
            state.current.flatMap { $0.contentLength ?? Self.declaredLength(of: $0.url) }
        }
    }

    var requestedRanges: [Range<Int64>] { lockedState.withLock { $0.requestLog } }

    // MARK: AudioRangeDataSource

    /// Unlimited: this source bounds its own requests (see the type's documentation), so the cache
    /// can ask for a whole hole and stop reading when it has enough.
    public var maxRangeBytes: Int64 { .max }

    /// True once a YouTube stream is resolved (false before the first resolve, when there is
    /// nothing to judge yet; every use of the flag happens after bytes have started flowing, by
    /// which time the stream is resolved). YouTube's Opus renditions pass through the same flag
    /// and are unaffected: with no `moov` the patch changes nothing.
    public var requiresYouTubeDurationFix: Bool {
        lockedState.withLock { $0.current?.origin == .youtube }
    }

    /// The range size requests are split into for the current URL (`Int64.max`: not split).
    public var requestRangeBytes: Int64 {
        guard let url = lockedState.withLock({ $0.current?.url }) else { return chunkBytes }
        return splitBytes(for: url)
    }

    /// googlevideo is the host that paces unbounded responses, so its URLs are split at
    /// `chunkBytes` narrowed per client. Anything else is asked for in one request, as Android
    /// forwarded it unchanged.
    func splitBytes(for url: URL) -> Int64 {
        let cap = Self.rangeBytes(for: url)
        return cap == .max ? .max : min(chunkBytes, cap)
    }

    public func contentInfo() async throws -> AudioContentInfo {
        let stream = try await currentStream()
        guard !stream.isHLS else { throw AudioCacheError.notProgressive }
        let length = lockedState.withLock { $0.knownLength }
        if let length, let mime = stream.mimeType {
            return AudioContentInfo(
                contentLength: length, mimeType: mime,
                contentType: AudioContentType.uti(mimeType: mime, pathExtension: stream.url.pathExtension))
        }
        // The resolver didn't say how long or what it is: ask for the opening and read both off
        // the response, keeping the bytes for the first read.
        let probeEnd = min(Self.probeBytes, min(chunkBytes, Self.rangeBytes(for: stream.url)), length ?? .max)
        let reader = RangeReader(source: self, range: 0..<probeEnd, usesPrimed: false)
        var data = Data()
        while let piece = try await reader.next() { data.append(piece) }
        lockedState.withLock { [data] in $0.primed = (0, data) }
        guard let total = lockedState.withLock({ $0.knownLength }) else {
            throw AudioCacheError.badResponse("no length for \(stream.url.host() ?? "stream")")
        }
        let mime = stream.mimeType ?? reader.responseMimeType
        let active = try await currentStream()
        return AudioContentInfo(
            contentLength: total, mimeType: mime,
            contentType: AudioContentType.uti(mimeType: mime, pathExtension: active.url.pathExtension))
    }

    public func read(_ range: Range<Int64>) async throws -> Data {
        var data = Data()
        for try await piece in stream(range) { data.append(piece) }
        return data
    }

    /// `range` a bounded request at a time, and pull-driven like `ChunkedDataSource.read`: the
    /// next range is only asked for once the reader wants bytes past the current one. A reader
    /// that stops at a range boundary (the cache reaching the end of what it planned to fetch)
    /// therefore never opens a request it would cancel straight away, and one that stops
    /// mid-range cancels that request.
    public func stream(_ range: Range<Int64>) -> AsyncThrowingStream<Data, Error> {
        let reader = RangeReader(source: self, range: range, usesPrimed: true)
        return AsyncThrowingStream(unfolding: { try await reader.next() })
    }
}
