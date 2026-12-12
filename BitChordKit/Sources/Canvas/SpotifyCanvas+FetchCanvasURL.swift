import BitChordCore
import Foundation

extension SpotifyCanvas {

    // MARK: - Pathfinder: the `canvas` GraphQL query

    /// The track's canvas, asked for the way the current web player does; the older
    /// `canvaz-cache` endpoint when that query fails outright, or answers with no playable clip
    /// (a video canvas can come back there in a shape this can't play while canvaz-cache still
    /// hands out the plain `.cnvs.mp4`).
    func fetchCanvasURL(trackURI: String, token: String) async -> String? {
        switch await fetchCanvasViaPathfinder(trackURI: trackURI, token: token) {
        case .found(let url, let type):
            canvasLogDebug("SpotifyCanvas: pathfinder canvas (\(type ?? "no type")) for \(trackURI)")
            return url
        case .noCanvas(let detail):
            canvasLogDebug(
                "SpotifyCanvas: pathfinder: no playable canvas for \(trackURI) (\(detail)); trying canvaz-cache")
            return await fetchCanvasViaCanvaz(trackURI: trackURI, token: token)
        case .failed(let reason, _):
            canvasLogWarning("SpotifyCanvas: pathfinder canvas query failed (\(reason)); trying canvaz-cache")
            return await fetchCanvasViaCanvaz(trackURI: trackURI, token: token)
        }
    }

    func fetchCanvasViaPathfinder(
        trackURI: String, token: String, isRetry: Bool = false
    ) async -> SpotifyCanvasQuery.Answer {
        let hash = await queryHashes.canvasHash(forceRefresh: isRetry)
        var headers = await authHeaders(token: token)
        headers["App-platform"] = "WebPlayer"
        headers["Accept"] = "application/json"
        headers["Accept-Language"] = "en"
        headers["Content-Type"] = "application/json"
        let (status, bytes) = await http.post(
            URL(string: SpotifyCanvasQuery.endpoint), headers: headers,
            body: SpotifyCanvasQuery.requestBody(trackURI: trackURI, hash: hash))
        guard let bytes else { return .failed(reason: "http \(status)") }

        let answer = SpotifyCanvasQuery.parse(CanvasHTTP.decode(bytes))
        // A rebuilt web player retires the old hash: look it up again once.
        if case .failed(_, true) = answer, !isRetry {
            return await fetchCanvasViaPathfinder(trackURI: trackURI, token: token, isRetry: true)
        }
        return answer
    }

    // MARK: - canvaz-cache: protobuf request/response (fallback)

    func fetchCanvasViaCanvaz(trackURI: String, token: String) async -> String? {
        let body = Self.encodeCanvasRequest(trackURI: trackURI)
        var headers = await authHeaders(token: token)
        headers["Accept"] = "application/protobuf"
        headers["Accept-Language"] = "en"
        headers["User-Agent"] = Self.appUserAgent
        headers["Content-Type"] = "application/protobuf"

        let (status, bytes) = await http.postBytes(Self.canvasEndpoint, headers: headers, body: body)
        guard let bytes else {
            canvasLogWarning("SpotifyCanvas: canvaz-cache http \(status) for \(trackURI)")
            return nil
        }

        // The structured parse first — it can tell this track's own clip apart from another one
        // Spotify bundled in the same response. The regex is the fallback: it only needs a
        // *.cnvs.mp4 URL to be sitting somewhere in the bytes as a plain string, so it still
        // finds a clip if a field number above turns out to be stale even though the search
        // above already picked the right track.
        let hits = Self.decodeCanvasResponse(bytes)
        if let own = hits.first(where: { $0.trackURI == trackURI }) { return own.url }
        // Clips Spotify bundled for other tracks, none of them this one's: that is a miss, not a
        // clip to borrow (the regex below would find the same wrong URL).
        if hits.contains(where: { $0.trackURI != nil }) {
            canvasLogDebug("SpotifyCanvas: canvaz-cache only had other tracks' clips for \(trackURI)")
            return nil
        }
        if let unattributed = hits.first?.url { return unattributed }

        let fallback = Self.canvasURL(in: bytes)
        if fallback == nil {
            canvasLogDebug("SpotifyCanvas: canvaz-cache had nothing for \(trackURI)")
        } else {
            canvasLogDebug("SpotifyCanvas: canvaz-cache url recovered by regex fallback for \(trackURI)")
        }
        return fallback
    }

    /// `CanvasRequest { repeated Track tracks = 1; Track { string track_uri = 1; } }`
    static func encodeCanvasRequest(trackURI: String) -> Data {
        var track = Data()
        track.append(Self.protobufField(field: 1, wireType: 2))
        track.append(Self.protobufString(trackURI))
        var request = Data()
        request.append(Self.protobufField(field: 1, wireType: 2))
        request.append(Self.protobufBytes(track))
        return request
    }

    /// `CanvasResponse { repeated Canvas canvases = 1; }`, `Canvas { id = 1; canvas_url = 2;
    /// ...; track_uri = 5; ... }` — only the fields this needs are read, everything else is
    /// skipped rather than modelled.
    static func decodeCanvasResponse(_ bytes: Data) -> [CanvasHit] {
        var hits: [CanvasHit] = []
        var reader = CanvasProtoReader(bytes)
        while !reader.isAtEnd {
            guard let (field, wireType) = reader.readTag() else { break }
            if field == 1, wireType == 2, let nested = reader.readBytes() {
                if let hit = decodeCanvas(nested) { hits.append(hit) }
            } else {
                reader.skipField(wireType: wireType)
            }
        }
        return hits
    }

    static func decodeCanvas(_ bytes: Data) -> CanvasHit? {
        var id: String?
        var url: String?
        var trackURI: String?
        var reader = CanvasProtoReader(bytes)
        while !reader.isAtEnd {
            guard let (field, wireType) = reader.readTag() else { break }
            switch (field, wireType) {
            case (1, 2): id = reader.readString()
            case (2, 2): url = reader.readString()
            case (5, 2): trackURI = reader.readString()
            default: reader.skipField(wireType: wireType)
            }
        }
        guard let url else { return nil }
        return CanvasHit(id: id, url: url, trackURI: trackURI)
    }

    /// Any `https://…​.cnvs.mp4` URL sitting in the response bytes as a plain string.
    static func canvasURL(in bytes: Data) -> String? {
        guard let text = String(data: bytes, encoding: .isoLatin1) else { return nil }
        guard let regex = try? NSRegularExpression(pattern: "https://[^\"'\\s\\x00-\\x1F]+\\.cnvs\\.mp4"),
            let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
            let range = Range(match.range, in: text)
        else { return nil }
        return String(text[range])
    }

    // MARK: - Minimal protobuf wire codec

    static func protobufField(field: Int, wireType: Int) -> Data {
        varint(UInt64(field << 3 | wireType))
    }

    static func protobufString(_ value: String) -> Data {
        protobufBytes(Data(value.utf8))
    }

    static func protobufBytes(_ value: Data) -> Data {
        varint(UInt64(value.count)) + value
    }

    static func varint(_ value: UInt64) -> Data {
        var value = value
        var out = Data()
        while value >= 0x80 {
            out.append(UInt8(value & 0x7F | 0x80))
            value >>= 7
        }
        out.append(UInt8(value))
        return out
    }

    static func jsonEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}

/// A minimal protobuf wire reader: tags, varints, length-delimited fields and skipping.
/// Only what the canvaz-cache response needs — no groups, no fixed64 beyond skipping.
struct CanvasProtoReader {
    private let bytes: Data
    var offset: Data.Index

    init(_ bytes: Data) {
        self.bytes = bytes
        offset = bytes.startIndex
    }

    var isAtEnd: Bool { offset >= bytes.endIndex }

    mutating func readTag() -> (field: Int, wireType: Int)? {
        guard let tag = readVarint(), tag != 0 else { return nil }
        return (Int(tag >> 3), Int(tag & 0x7))
    }

    mutating func readVarint() -> UInt64? {
        var result: UInt64 = 0
        var shift = 0
        while offset < bytes.endIndex {
            let byte = bytes[offset]
            offset = bytes.index(after: offset)
            if shift < 64 {
                result |= UInt64(byte & 0x7F) << shift
            }
            if byte & 0x80 == 0 { return result }
            shift += 7
            if shift >= 70 { return nil }
        }
        return nil
    }

    mutating func readBytes() -> Data? {
        guard let count = readVarint(), count <= UInt64(bytes.endIndex - offset) else { return nil }
        let end = bytes.index(offset, offsetBy: Int(count))
        let slice = bytes[offset..<end]
        offset = end
        return Data(slice)
    }

    mutating func readString() -> String? {
        readBytes().flatMap { String(data: $0, encoding: .utf8) }
    }

    mutating func skipField(wireType: Int) {
        switch wireType {
        case 0: _ = readVarint()
        case 1: advance(by: 8)
        case 2: _ = readBytes()
        case 5: advance(by: 4)
        default: offset = bytes.endIndex
        }
    }

    private mutating func advance(by count: Int) {
        offset = bytes.index(offset, offsetBy: count, limitedBy: bytes.endIndex) ?? bytes.endIndex
    }
}

extension String {
    var nilIfBlankForCanvas: String? {
        isBlankForCanvas ? nil : self
    }
}
