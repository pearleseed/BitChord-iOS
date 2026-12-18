import Foundation

extension EmbeddedArt {

    // MARK: - MP4/M4A

    static func mp4(_ reader: Reader) async -> Picture? {
        let cursor = Cursor(reader)
        guard let moov = await findBox(cursor, from: 0, until: reader.size, want: ["moov"], depth: 0),
            let udta = await findBox(cursor, from: moov.start, until: moov.end, want: ["udta"], depth: 1),
            let meta = await findBox(cursor, from: udta.start, until: udta.end, want: ["meta"], depth: 2),
            // meta is a full box: 4 version/flags bytes before its children.
            let ilst = await findBox(cursor, from: meta.start + 4, until: meta.end, want: ["ilst"], depth: 3)
        else { return nil }
        return await covrData(cursor, from: ilst.start, until: ilst.end)
    }

    private struct Box {
        var start: Int64
        var end: Int64
    }

    private static func boxHeader(_ cursor: Cursor, at offset: Int64) async -> (
        type: String, start: Int64, end: Int64
    )? {
        cursor.seek(offset)
        let head = await cursor.bytes(8)
        guard head.count >= 8 else { return nil }
        var size = Int64(u32(head, at: 0))
        let type = decode(head, 4..<8)
        var headerLen: Int64 = 8
        if size == 1 {
            let ext = await cursor.bytes(8)
            guard ext.count >= 8 else { return nil }
            size = u64(ext, at: 0)
            headerLen = 16
            guard size >= headerLen else { return nil }
        } else if size == 0 {
            // To the end of the file — bounded like any other walk.
            size = Int64(maxWalkBytes)
        }
        guard size >= headerLen, size <= Int64(maxWalkBytes) * 4 else { return nil }
        return (type, offset + headerLen, offset + size)
    }

    private static func findBox(_ cursor: Cursor, from: Int64, until: Int64, want: Set<String>, depth: Int) async
        -> Box?
    {
        guard depth <= 8, from < until else { return nil }
        var offset = from
        var walked: Int64 = 0
        while offset + 8 <= until, walked < Int64(maxWalkBytes) {
            guard let (type, payloadStart, payloadEnd) = await boxHeader(cursor, at: offset) else { return nil }
            if want.contains(type) { return Box(start: payloadStart, end: payloadEnd) }
            walked += payloadEnd - offset
            offset = payloadEnd
        }
        return nil
    }

    private static func covrData(_ cursor: Cursor, from: Int64, until: Int64) async -> Picture? {
        guard let covr = await findBox(cursor, from: from, until: until, want: ["covr"], depth: 4),
            let data = await findBox(cursor, from: covr.start, until: covr.end, want: ["data"], depth: 5)
        else { return nil }
        cursor.seek(data.start)
        let head = await cursor.bytes(8)
        guard head.count >= 8 else { return nil }
        let kind = u32(head, at: 0)
        let mime: String?
        switch kind {
        case 13: mime = "image/jpeg"
        case 14: mime = "image/png"
        case 27: mime = "image/bmp"
        default: mime = nil
        }
        let length = Int(data.end - data.start - 8)
        guard length > 0, length <= maxPictureBytes else { return nil }
        let bytes = await cursor.bytes(length)
        guard bytes.count == length else { return nil }
        return picture(Data(bytes), mime: mime)
    }

    // MARK: - Ogg Vorbis / Opus

    static func ogg(_ reader: Reader) async -> Picture? {
        let cursor = Cursor(reader)
        var pages = 0
        var packet: [UInt8] = []
        var offset: Int64 = 0
        while pages < 64 {
            pages += 1
            cursor.seek(offset)
            let head = await cursor.bytes(27)
            guard head.count >= 27,
                head[0] == ascii("O"), head[1] == ascii("g"),
                head[2] == ascii("g"), head[3] == ascii("S")
            else { return nil }
            let continued = head[5] & 0x01 != 0
            let segCount = Int(head[26])
            let table = await cursor.bytes(segCount)
            guard table.count >= segCount else { return nil }
            let bodyLen = table.reduce(0) { $0 + Int($1) }
            let body = await cursor.bytes(bodyLen)
            guard body.count >= bodyLen else { return nil }
            packet = continued ? packet + body : body
            offset = cursor.position
            if let last = table.last, last < 255 {
                // Packet ends here: comment packets name themselves up front.
                if packet.count > 7, packet[0] == 0x03,
                    packet[1] == ascii("v"), packet[2] == ascii("o")
                {
                    guard let picture = vorbisPicture(packet, opus: false) else { return nil }
                    return picture
                }
                if packet.count > 8, decode(packet, 0..<8) == "OpusTags" {
                    guard let picture = vorbisPicture(packet, opus: true) else { return nil }
                    return picture
                }
                packet = []
                if pages > 4 { return nil }
            }
            guard cursor.position <= Int64(maxWalkBytes) else { return nil }
        }
        return nil
    }

    private static func vorbisPicture(_ packet: [UInt8], opus: Bool) -> Picture? {
        // [type/vorbis-magic][vendor len + vendor][count][len + field]...
        var pos = opus ? 8 : 7
        func u32le() -> Int64 {
            guard pos + 4 <= packet.count else { return -1 }
            let value =
                Int64(packet[pos]) | (Int64(packet[pos + 1]) << 8)
                | (Int64(packet[pos + 2]) << 16) | (Int64(packet[pos + 3]) << 24)
            pos += 4
            return value
        }
        let vendorLen = u32le()
        guard vendorLen >= 0, Int64(pos) + vendorLen <= Int64(packet.count) else { return nil }
        pos += Int(vendorLen)
        let count = u32le()
        guard count >= 0, count <= 10_000 else { return nil }
        for _ in 0..<Int(count) {
            let len = u32le()
            guard len >= 0, Int64(pos) + len <= Int64(packet.count) else { return nil }
            let field = decode(packet, pos..<(pos + Int(len)))
            pos += Int(len)
            let prefix = "METADATA_BLOCK_PICTURE="
            guard field.uppercased().hasPrefix(prefix) else { continue }
            guard
                let payload = Data(
                    base64Encoded: String(field.dropFirst(prefix.count)),
                    options: .ignoreUnknownCharacters)
            else { continue }
            // A FLAC PICTURE struct without the 4-byte block header.
            return flacPictureBytes([UInt8](payload))
        }
        return nil
    }

    private static func flacPictureBytes(_ payload: [UInt8]) -> Picture? {
        guard payload.count >= 32 else { return nil }
        var pos = 0
        func u32be() -> Int {
            guard pos + 4 <= payload.count else { return -1 }
            defer { pos += 4 }
            return u32(payload, at: pos)
        }
        _ = u32be()
        let mimeLen = u32be()
        guard mimeLen >= 0, pos + mimeLen <= payload.count else { return nil }
        let mime = decode(payload, pos..<(pos + mimeLen))
        pos += mimeLen
        let descLen = u32be()
        guard descLen >= 0, pos + descLen + 20 <= payload.count else { return nil }
        pos += descLen + 16
        let dataLen = u32be()
        guard dataLen > 0, dataLen <= maxPictureBytes, pos + dataLen <= payload.count else { return nil }
        return picture(Data(payload[pos..<(pos + dataLen)]), mime: mime.isEmpty ? nil : mime)
    }

    // MARK: - Small byte readers

    static func syncsafe(_ bytes: [UInt8], at offset: Int) -> Int {
        guard offset + 4 <= bytes.count else { return -1 }
        return (Int(bytes[offset]) & 0x7F) << 21 | (Int(bytes[offset + 1]) & 0x7F) << 14
            | (Int(bytes[offset + 2]) & 0x7F) << 7 | (Int(bytes[offset + 3]) & 0x7F)
    }

    /// Unsigned 32-bit big-endian, saturated: every caller needs an array
    /// index or a length out of it, and a value past 2GB fails every range
    /// check below rather than overflowing into one that passes.
    static func u32(_ bytes: [UInt8], at offset: Int) -> Int {
        guard offset + 4 <= bytes.count else { return -1 }
        let value =
            (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
        return Int(value)
    }

    static func u24(_ bytes: [UInt8], at offset: Int) -> Int {
        guard offset + 3 <= bytes.count else { return -1 }
        return (Int(bytes[offset]) << 16) | (Int(bytes[offset + 1]) << 8) | Int(bytes[offset + 2])
    }

    private static func u64(_ bytes: [UInt8], at offset: Int) -> Int64 {
        guard offset + 8 <= bytes.count else { return -1 }
        var value: Int64 = 0
        for key in 0..<8 { value = (value << 8) | Int64(bytes[offset + key]) }
        return value
    }

    static func decode(_ bytes: [UInt8], _ range: Range<Int>) -> String {
        guard range.lowerBound >= 0, range.upperBound <= bytes.count, range.lowerBound <= range.upperBound else {
            return ""
        }
        return String(bytes: bytes[range.lowerBound..<range.upperBound], encoding: .utf8) ?? ""
    }

    static func picture(_ bytes: Data, mime: String?) -> Picture? {
        guard !bytes.isEmpty, bytes.count <= maxPictureBytes else { return nil }
        return Picture(bytes: bytes, mime: (mime?.isEmpty == false ? mime! : sniffMime(bytes)) ?? "image/jpeg")
    }

    private static func sniffMime(_ bytes: Data) -> String? {
        guard bytes.count >= 4 else { return nil }
        switch (bytes[bytes.startIndex], bytes[bytes.startIndex + 1]) {
        case (0xFF, 0xD8): return "image/jpeg"
        case (0x89, 0x50): return "image/png"
        case (0x47, 0x49): return "image/gif" // "GI"
        case (0x42, 0x4D): return "image/bmp" // "BM"
        default: break
        }
        if bytes.count >= 12, bytes[bytes.startIndex + 8] == 0x57, bytes[bytes.startIndex + 9] == 0x45 {
            return "image/webp" // "WE" in "WEBP"
        }
        return nil
    }
}
