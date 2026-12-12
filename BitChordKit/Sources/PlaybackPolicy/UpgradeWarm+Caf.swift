import BitChordCore
import Foundation

extension UpgradeWarm {

    /// Core Audio Format: the chunks up to `data`, whose body opens with a 4-byte edit count. A
    /// `data` size of -1 runs to the end of the file.
    static func caf(_ bytes: Bytes) -> Scan {
        var offset = 8
        while true {
            guard bytes.has(offset, 12) else { return bytes.more(offset + 12) }
            let size = Int64(bitPattern: bytes.be(offset + 4, 8))
            let body = Int64(offset + 12)
            let fits = size >= 0 && size <= bytes.length - body
            if bytes.ascii(offset, "data") {
                let start = body + 4
                let end = fits ? body + size : bytes.length
                return .found(Layout(headerEnd: start, audio: start..<max(start, end)))
            }
            guard fits else { return .unknown }
            offset = Int(body + size)
        }
    }

    // MARK: Bytes

    struct Box {
        var type: String
        var body: Range<Int>
    }

    struct Bytes {
        let raw: [UInt8]
        /// The whole file's length, of which `raw` is the opening.
        let length: Int64

        func has(_ offset: Int, _ count: Int) -> Bool { offset >= 0 && count >= 0 && offset + count <= raw.count }

        func ascii(_ offset: Int, _ text: String) -> Bool {
            let wanted = Array(text.utf8)
            return has(offset, wanted.count) && Array(raw[offset..<(offset + wanted.count)]) == wanted
        }

        func fourCC(_ offset: Int) -> String {
            guard has(offset, 4) else { return "" }
            return String(repairingUTF8: raw[offset..<(offset + 4)])
        }

        func be(_ offset: Int, _ count: Int) -> UInt64 {
            (0..<count).reduce(UInt64(0)) { $0 << 8 | UInt64(raw[offset + $1]) }
        }

        func le(_ offset: Int, _ count: Int) -> UInt64 {
            (0..<count).reversed().reduce(UInt64(0)) { $0 << 8 | UInt64(raw[offset + $1]) }
        }

        /// Asks for bytes through `end`, unless the whole file is already in hand.
        func more(_ end: Int) -> Scan {
            Int64(raw.count) >= length ? .unknown : .needMore(through: Int64(end))
        }

        /// The boxes wholly inside `range`, stopping at the first that isn't.
        func boxes(in range: Range<Int>) -> [Box] {
            var result: [Box] = []
            var offset = range.lowerBound
            while offset + 8 <= range.upperBound, has(offset, 8) {
                var size = Int(be(offset, 4))
                var headerLength = 8
                if size == 1 {
                    guard has(offset, 16), let large = Int(exactly: be(offset + 8, 8)) else { break }
                    size = large
                    headerLength = 16
                } else if size == 0 {
                    size = range.upperBound - offset
                }
                guard size >= headerLength, size <= range.upperBound - offset else { break }
                result.append(Box(type: fourCC(offset + 4), body: (offset + headerLength)..<(offset + size)))
                offset += size
            }
            return result
        }

        /// Where each entry of a full box's table starts (version and flags, a count, then
        /// `width`-byte entries), as many as fit in the box.
        func entries(of box: Box, width: Int) -> [Int] {
            let start = box.body.lowerBound
            guard has(start, 8), box.body.upperBound >= start + 8 else { return [] }
            let fits = (box.body.upperBound - start - 8) / width
            let count = min(Int(be(start + 4, 4)), fits)
            return (0..<max(0, count)).map { start + 8 + $0 * width }
        }
    }
}
