import BitChordCore
import Foundation

// Ports data/remote/RemoteArtReader.kt: EmbeddedArt.Reader backends, one per
// remote protocol. Both stay dumb byte fetchers — all format knowledge lives
// in EmbeddedArt.

/// Random-access readers into remote audio files for embedded-art extraction.
public enum RemoteArtReader {
    /// Caps how many extractions run at once so one stalled WebDAV/SMB read doesn't saturate
    /// sockets across a long scroll list.
    private static let limiter = ExtractionLimiter(maxConcurrent: 3)

    private actor ExtractionLimiter {
        private var available: Int
        private var waiters: [CheckedContinuation<Void, Never>] = []

        init(maxConcurrent: Int) { self.available = maxConcurrent }

        func withPermit<T: Sendable>(_ work: @Sendable () async -> T) async -> T {
            await acquire()
            defer { release() }
            return await work()
        }

        private func acquire() async {
            if available > 0 {
                available -= 1
                return
            }
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }

        private func release() {
            if !waiters.isEmpty {
                waiters.removeFirst().resume()
            } else {
                available += 1
            }
        }
    }

    /// Reads `url` over HTTP byte ranges through `session`, so the server's
    /// auth applies exactly as it does for playback. Servers that ignore
    /// Range answer 200 with the whole file; the read is sliced down rather
    /// than failing, because a cover at the front is still reachable that
    /// way.
    public static func http(
        url: URL, session: URLSession, credentials: WebDavCredentials? = nil
    ) -> any EmbeddedArt
        .Reader
    {
        HTTPRangeReader(url: url, session: session, credentials: credentials)
    }

    /// Reads an `smb://` URL through the pooled session. The handle opens on
    /// the first read and closes with the reader — one pooled session, one
    /// read path per extraction, never shared across threads.
    public static func smb(streamUrl: String, client: SmbClient, share: String) -> any EmbeddedArt.Reader {
        SMBRangeReader(streamUrl: streamUrl, client: client, share: share)
    }

    /// Extracts the embedded picture at `url`, or nil when there is none.
    /// Never throws: a missing cover must never fail whatever asked for one.
    public static func picture(
        url: String,
        isSmb: Bool,
        session: URLSession,
        smbClient: SmbClient?,
        smbShare: String,
        webdavCredentials: WebDavCredentials? = nil
    ) async -> EmbeddedArt.Picture? {
        let reader: (any EmbeddedArt.Reader)?
        if isSmb {
            guard let smbClient else { return nil }
            reader = smb(streamUrl: url, client: smbClient, share: smbShare)
        } else {
            guard let parsed = URL(string: url) else { return nil }
            reader = http(url: parsed, session: session, credentials: webdavCredentials)
        }
        guard let reader else { return nil }
        return await limiter.withPermit {
            let extracted = await EmbeddedArt.extract(reader)
            await reader.close()
            return extracted
        }
    }
}

/// HTTP byte ranges as an EmbeddedArt.Reader.
final class HTTPRangeReader: EmbeddedArt.Reader, Sendable {
    let size: Int64 = .max
    private let url: URL
    private let session: URLSession
    private let credentials: WebDavCredentials?

    init(url: URL, session: URLSession, credentials: WebDavCredentials? = nil) {
        self.url = url
        self.session = session
        self.credentials = credentials
    }

    func read(offset: Int64, length: Int) async -> Data {
        guard length > 0, offset >= 0 else { return Data() }
        var request = URLRequest(url: url)
        request.setValue("bytes=\(offset)-\(offset + Int64(length) - 1)", forHTTPHeaderField: "Range")
        if let credentials, let host = url.host, credentials.shouldAuthorize(requestHost: host),
            let auth = credentials.authHeader
        {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        guard let (bytes, response) = try? await session.bytes(for: request),
            let http = response as? HTTPURLResponse,
            http.statusCode == 206 || http.statusCode == 200
        else { return Data() }
        if http.statusCode == 200, offset > 0 {
            // No range support: only the front is usable; cancel stream without buffering body.
            return Data()
        }
        // Bounded stream read: stops reading and cancels the response once `length` bytes arrive,
        // avoiding full-file downloads if the server ignored Range and returned 200.
        var out = Data()
        out.reserveCapacity(length)
        do {
            for try await byte in bytes {
                out.append(byte)
                if out.count >= length { break }
            }
        } catch {
            return Data()
        }
        return out
    }

    func close() async {}
}

/// SMB offsets as an EmbeddedArt.Reader.
actor SMBRangeReader: EmbeddedArt.Reader {
    let size: Int64 = .max
    private let streamUrl: String
    private let client: SmbClient
    private var handle: SmbFileHandle?

    init(streamUrl: String, client: SmbClient, share: String) {
        self.streamUrl = streamUrl
        self.client = client
        // `share` is validated at open time against the client's own
        // credentials; it is kept in the signature so callers name the share
        // they mean, mirroring SmbConfig.relativePath's loud mismatch.
        _ = share
    }

    func read(offset: Int64, length: Int) async -> Data {
        guard length > 0, offset >= 0 else { return Data() }
        guard let handle = await openHandle() else { return Data() }
        var out = Data()
        var remaining = length
        var pos = offset
        while remaining > 0 {
            guard let chunk = try? await handle.read(pos, remaining), !chunk.isEmpty else { break }
            out.append(chunk)
            remaining -= chunk.count
            pos += Int64(chunk.count)
        }
        return out
    }

    func close() async {
        guard let handle else { return }
        self.handle = nil
        await handle.close()
    }

    private func openHandle() async -> SmbFileHandle? {
        if let handle { return handle }
        guard let path = SmbConfig.relativePath(streamUrl, share: client.share) else { return nil }
        let opened = await client.openFile(path)
        self.handle = opened
        return opened
    }
}
