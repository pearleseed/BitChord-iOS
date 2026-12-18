import Foundation

// Ports data/remote/EmbeddedArt.kt: cover pictures embedded in audio files,
// read through bounded ranged access instead of downloading whole tracks.
//
// Only the tag regions are ever touched: an ID3v2 tag, a FLAC metadata chain,
// an MP4 box walk or the first Ogg pages. Anything unparseable — exotic
// flags, encryption, a picture bigger than maxPictureBytes — reads as absent
// rather than as an error, because a missing cover must never fail whatever
// asked for one. WAV is deliberately unsupported: its metadata lives in RIFF
// chunks a good number of players ignore outright.

/// Cover pictures embedded in audio files.
public enum EmbeddedArt {

    /// Largest single picture kept — phone screens don't need more.
    public static let maxPictureBytes = 8 * 1024 * 1024

    /// Largest tag region walked before giving up on a file.
    static let maxWalkBytes = 16 * 1024 * 1024

}

extension EmbeddedArt {
    /// An extracted picture and the MIME type it declared (or sniffed).
    public struct Picture: Hashable, Sendable {
        public var bytes: Data
        public var mime: String

        public init(bytes: Data, mime: String) {
            self.bytes = bytes
            self.mime = mime
        }
    }

    /// Random access into the file. Backends serve HTTP ranges or share
    /// offsets; both are just (offset, length) reads here.
    public protocol Reader: Sendable {
        var size: Int64 { get }
        func read(offset: Int64, length: Int) async -> Data
        func close() async
    }

    /// The embedded picture in the file behind `reader`, or nil when there is
    /// none (or the file is not a tagged format this reader knows).
    public static func extract(_ reader: Reader) async -> Picture? {
        let magic = [UInt8](await reader.read(offset: 0, length: 12))
        guard magic.count >= 12 else { return nil }
        if magic[0] == ascii("I"), magic[1] == ascii("D"), magic[2] == ascii("3") {
            return await id3(reader, magic: magic)
        }
        if magic[0] == ascii("f"), magic[1] == ascii("L"), magic[2] == ascii("a"), magic[3] == ascii("C") {
            return await flac(reader)
        }
        if magic[4] == ascii("f"), magic[5] == ascii("t"), magic[6] == ascii("y"), magic[7] == ascii("p") {
            return await mp4(reader)
        }
        if magic[0] == ascii("O"), magic[1] == ascii("g"), magic[2] == ascii("g"), magic[3] == ascii("S") {
            return await ogg(reader)
        }
        return nil
    }

    static func ascii(_ character: Character) -> UInt8 {
        character.asciiValue ?? 0
    }

    // MARK: - Buffered cursor

    final class Cursor {
        private let reader: Reader
        private var windowStart: Int64 = 0
        private var window: [UInt8] = []
        private(set) var position: Int64 = 0

        init(_ reader: Reader) { self.reader = reader }

        func seek(_ offset: Int64) { position = offset }

        func bytes(_ length: Int) async -> [UInt8] {
            precondition(length >= 0)
            if position < windowStart || position + Int64(length) > windowStart + Int64(window.count) {
                let remaining = max(reader.size - position, 0)
                let fetch = min(max(Int64(length), 64 * 1024), remaining)
                windowStart = position
                window = fetch > 0 ? [UInt8](await reader.read(offset: position, length: Int(fetch))) : []
            }
            let from = Int(position - windowStart)
            let endOffset = min(from + length, window.count)
            guard from >= 0, endOffset >= from else {
                position = windowStart + Int64(window.count)
                return []
            }
            position += Int64(endOffset - from)
            return Array(window[from..<endOffset])
        }

        func skip(_ length: Int64) { position += length }
    }

    // MARK: - ID3v2 (MP3)

    private static func id3(_ reader: Reader, magic: [UInt8]) async -> Picture? {
        let version = Int(magic[3])
        guard (2...4).contains(version) else { return nil }
        let unsync = magic[5] & 0x80 != 0
        let tagSize = syncsafe(magic, at: 6)
        guard tagSize > 0, tagSize <= maxWalkBytes else { return nil }
        let tag = [UInt8](await reader.read(offset: 10, length: tagSize))
        guard tag.count >= tagSize else { return nil }
        var pos = 0
        // Extended header: the declared size counts itself on v2.4 and not on
        // v2.3, and both conventions ship in the wild. Try the spec's offset
        // first, then the other convention and the two fixed sizes. Zeros there
        // are the header's own padding fields, never a frame to start from.
        if magic[5] & 0x40 != 0, tag.count >= 4 {
            let declared = version == 4 ? syncsafe(tag, at: 0) : u32(tag, at: 0)
            let spec = version == 4 ? declared : declared + 4
            guard
                let start = [spec, version == 4 ? declared + 4 : declared, declared - 4, 6, 10].first(where: { offset in
                    offset >= 0 && offset <= tag.count
                        && !tag[offset..<min(offset + 4, tag.count)].allSatisfy { $0 == 0 }
                        && framesStart(tag, at: offset, version: version)
                })
            else { return nil }
            pos = start
        }
        while pos + 10 <= tag.count {
            let idLen = version == 2 ? 3 : 4
            guard pos + idLen + 3 <= tag.count else { break }
            let id = decode(tag, pos..<(pos + idLen))
            if id.allSatisfy({ $0 == "\0" }) { break }
            let isPicture = (version == 2 && id == "PIC") || (version != 2 && id == "APIC")
            let size: Int
            if version == 2 {
                size = u24(tag, at: pos + 3)
            } else if version == 4 {
                size = syncsafe(tag, at: pos + 4)
            } else {
                size = u32(tag, at: pos + 4)
            }
            let headLen = version == 2 ? 6 : 10
            if size <= 0 || pos + headLen + size > tag.count + 1 || !id.allSatisfy({ $0.isLetter || $0.isNumber }) {
                // Padding, or a frame this walk can't trust — either way the
                // tag has nothing more to say from here.
                if !isPicture { break }
            }
            if isPicture, size > 0, pos + headLen + size <= tag.count {
                let raw = Array(tag[(pos + headLen)..<(pos + headLen + size)])
                // Sizes count stored bytes, so frame boundaries stay exact and
                // only the payload is de-unsynchronised — the other order
                // drifts every frame after the first stuffed byte.
                let payload = unsync ? deunsync(raw) : raw
                if let picture = pictureFromApic(payload, version: version) { return picture }
                return nil
            }
            pos += headLen + size
        }
        return nil
    }

    private static func framesStart(_ tag: [UInt8], at offset: Int, version: Int) -> Bool {
        guard offset + 4 <= tag.count else { return false }
        if tag[offset..<min(offset + 4, tag.count)].allSatisfy({ $0 == 0 }) { return true }
        let idLen = version == 2 ? 3 : 4
        guard offset + idLen <= tag.count else { return false }
        return decode(tag, offset..<(offset + idLen)).allSatisfy { $0.isLetter || $0.isNumber }
    }

    private static func deunsync(_ tag: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(tag.count)
        var index = 0
        while index < tag.count {
            out.append(tag[index])
            if tag[index] == 0xFF, index + 1 < tag.count, tag[index + 1] == 0x00 { index += 1 }
            index += 1
        }
        return out
    }

    private static func pictureFromApic(_ payload: [UInt8], version: Int) -> Picture? {
        guard !payload.isEmpty else { return nil }
        if version == 2 {
            // encoding(1) + format(3) + type(1) + description + data
            guard payload.count >= 6 else { return nil }
            let format = decode(payload, 1..<4).uppercased()
            let mime = format == "PNG" ? "image/png" : "image/jpeg"
            var offset = 5
            guard let next = skipNull(payload, at: offset, width: 1) else { return nil }
            offset = next
            return picture(Data(payload[offset...]), mime: mime)
        }
        var offset = 1
        var mimeEnd = -1
        for index in offset..<payload.count where payload[index] == 0 {
            mimeEnd = index
            break
        }
        guard mimeEnd >= 0 else { return nil }
        let mime = decode(payload, offset..<mimeEnd)
        offset = mimeEnd + 1
        guard offset < payload.count else { return nil }
        offset += 1 // picture type
        let encoding = Int(payload[0])
        guard let next = skipNull(payload, at: offset, width: (encoding == 1 || encoding == 2) ? 2 : 1) else {
            return nil
        }
        offset = next
        return picture(Data(payload[offset...]), mime: mime.isEmpty ? nil : mime)
    }

    private static func skipNull(_ payload: [UInt8], at offset: Int, width: Int) -> Int? {
        var index = offset
        while index + width <= payload.count {
            var zero = true
            for key in 0..<width where payload[index + key] != 0 {
                zero = false
                break
            }
            if zero { return index + width }
            index += (width == 2 && payload[index] != 0) ? 2 : 1
        }
        return nil
    }

    // MARK: - FLAC

    private static func flac(_ reader: Reader) async -> Picture? {
        let cursor = Cursor(reader)
        cursor.seek(4)
        var walked: Int64 = 0
        while true {
            let head = await cursor.bytes(4)
            guard head.count >= 4 else { return nil }
            let last = head[0] & 0x80 != 0
            let type = head[0] & 0x7F
            let length = Int64(u24(head, at: 1))
            guard length >= 0, length <= Int64(maxPictureBytes) + 1024 else { return nil }
            walked += 4
            guard walked <= Int64(maxWalkBytes) else { return nil }
            if type == 6 {
                return await flacPicture(reader, at: cursor.position, length: Int(length))
            }
            cursor.skip(length)
            if last { return nil }
        }
    }

    /// A PICTURE block body: metadata, then the image at a known extent.
    static func flacPicture(_ reader: Reader, at localOffset: Int64, length: Int) async -> Picture? {
        let head = [UInt8](await reader.read(offset: localOffset, length: min(length, 64)))
        guard head.count >= 8 else { return nil }
        var pos = 0
        func u32at() -> Int {
            guard pos + 4 <= head.count else { return -1 }
            defer { pos += 4 }
            return u32(head, at: pos)
        }
        _ = u32at() // picture type
        let mimeLen = u32at()
        guard mimeLen >= 0, pos + mimeLen <= head.count else { return nil }
        let mime = decode(head, pos..<(pos + mimeLen))
        pos += mimeLen
        let descLen = u32at()
        guard descLen >= 0, pos + descLen + 20 <= head.count else { return nil }
        pos += descLen + 16 // description, width, height, depth, colors
        let dataLen = u32at()
        guard dataLen > 0, dataLen <= maxPictureBytes else { return nil }
        let data = await reader.read(offset: localOffset + Int64(pos), length: dataLen)
        guard data.count == dataLen else { return nil }
        return picture(data, mime: mime.isEmpty ? nil : mime)
    }
}
