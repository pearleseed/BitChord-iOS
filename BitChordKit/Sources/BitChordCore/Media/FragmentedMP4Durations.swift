import Foundation

/// Canonical handler for YouTube's fragmented MP4 init segments (`ftyp` … `moov` with `mvex`).
///
/// Zeroing the track's declared durations (`mvhd`, `tkhd`, `mdhd`) when `mvex` is present stops
/// AVFoundation from double-counting fragment durations on top of the `moov` declaration, while
/// leaving progressive MP4s untouched.
public enum FragmentedMP4Durations {
    public static let maxInitSegmentBytes = 1_024 * 1_024

    public enum Scan: Equatable, Sendable {
        case needMore
        case notApplicable
        case initSegment(end: Int)
    }

    private static let skippable: Set<String> = ["free", "skip", "wide", "pdin", "uuid"]

    public static func isMP4(_ data: Data) -> Bool {
        data.count >= 8 && data[data.startIndex + 4..<data.startIndex + 8].elementsEqual(Array("ftyp".utf8))
    }

    public static func scan(_ data: Data) -> Scan {
        let count = data.count
        var offset = 0
        var first = true
        while true {
            guard offset + 16 <= count || (offset + 8 <= count && uint32(in: data, at: offset) != 1) else {
                return count >= maxInitSegmentBytes ? .notApplicable : .needMore
            }
            guard let box = header(in: data, at: offset) else { return .notApplicable }
            if first {
                guard box.type == "ftyp" else { return .notApplicable }
                first = false
            } else if box.type == "moov" {
                guard box.end <= maxInitSegmentBytes else { return .notApplicable }
                return box.end <= count ? .initSegment(end: box.end) : .needMore
            } else if !skippable.contains(box.type) {
                return .notApplicable
            }
            guard box.end > offset else { return .notApplicable }
            offset = box.end
        }
    }

    public static func isFragmented(_ data: Data) -> Bool {
        guard case .initSegment(let end) = scan(data) else { return false }
        let slice = data.subdata(in: data.startIndex..<(data.startIndex + end))
        guard let moov = children(in: slice, from: 0, to: end).first(where: { $0.type == "moov" }) else {
            return false
        }
        return children(in: slice, from: moov.bodyStart, to: moov.end).contains(where: { $0.type == "mvex" })
    }

    @discardableResult
    public static func patchYouTubeInitSegment(_ data: inout Data) -> Int {
        guard isFragmented(data) else { return 0 }
        return patchDurations(in: &data)
    }

    /// Zeroes declared durations inside every `moov` containing an `mvex` in `data` (from offset 0).
    @discardableResult
    public static func patchDurations(in data: inout Data) -> Int {
        var patched = 0
        data.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let buffer = UnsafeMutableBufferPointer(start: base, count: raw.count)
            for box in boxes(in: buffer, from: 0, to: buffer.count) where box.type == "moov" {
                guard containsBox(buffer, box, named: "mvex") else { continue }
                patched += patchContainer(buffer, box)
            }
        }
        return patched
    }

    /// Zeroes declared durations in a leading fragmented `ftyp` … `moov` byte array.
    @discardableResult
    public static func patch(_ bytes: inout [UInt8]) -> Int {
        var data = Data(bytes)
        let changed = patchYouTubeInitSegment(&data)
        if changed > 0 {
            bytes = [UInt8](data)
        }
        return changed
    }

    /// Patches a fragmented MP4 file at `url` in place, rewriting only its leading `ftyp` … `moov`.
    @discardableResult
    public static func patchFile(at url: URL) throws -> Int {
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        guard let head = try handle.read(upToCount: maxInitSegmentBytes), !head.isEmpty else { return 0 }
        guard case .initSegment(let end) = scan(head) else { return 0 }
        var segment = Data(head.prefix(end))
        let changed = patchYouTubeInitSegment(&segment)
        guard changed > 0 else { return 0 }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: segment)
        try handle.synchronize()
        return changed
    }

    // MARK: - Box Walking

    private struct Box {
        let type: String
        let start: Int
        let bodyStart: Int
        let end: Int
    }

    private static func uint32(in data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(data[base + $1]) }
    }

    private static func uint64(in data: Data, at offset: Int) -> UInt64 {
        let base = data.startIndex + offset
        return (0..<8).reduce(UInt64(0)) { $0 << 8 | UInt64(data[base + $1]) }
    }

    private static func fourCC(in data: Data, at offset: Int) -> String {
        let base = data.startIndex + offset
        return String(repairingUTF8: (0..<4).map { data[base + $0] })
    }

    private static func header(in data: Data, at offset: Int) -> Box? {
        guard offset + 8 <= data.count else { return nil }
        var size = Int(uint32(in: data, at: offset))
        var headerLength = 8
        if size == 1 {
            guard offset + 16 <= data.count else { return nil }
            let large = uint64(in: data, at: offset + 8)
            guard large <= UInt64(Int32.max) else { return nil }
            size = Int(large)
            headerLength = 16
        } else if size == 0 {
            return nil
        }
        guard size >= headerLength else { return nil }
        return Box(
            type: fourCC(in: data, at: offset + 4),
            start: offset,
            bodyStart: offset + headerLength,
            end: offset + size
        )
    }

    private static func children(in data: Data, from start: Int, to end: Int) -> [Box] {
        var result: [Box] = []
        var offset = start
        while let box = header(in: data, at: offset), box.end <= end {
            result.append(box)
            offset = box.end
        }
        return result
    }

    private static func containsBox(
        _ buffer: UnsafeMutableBufferPointer<UInt8>, _ container: Box, named name: String
    ) -> Bool {
        boxes(in: buffer, from: container.bodyStart, to: container.end).contains { $0.type == name }
    }

    private static func patchContainer(_ buffer: UnsafeMutableBufferPointer<UInt8>, _ container: Box) -> Int {
        var patched = 0
        for box in boxes(in: buffer, from: container.bodyStart, to: container.end) {
            switch box.type {
            case "trak", "mdia":
                patched += patchContainer(buffer, box)
            case "mvhd", "mdhd":
                patched += zeroDuration(buffer, box, v0Offset: 16, v1Offset: 24)
            case "tkhd":
                patched += zeroDuration(buffer, box, v0Offset: 20, v1Offset: 28)
            default:
                break
            }
        }
        return patched
    }

    private static func zeroDuration(
        _ buffer: UnsafeMutableBufferPointer<UInt8>, _ box: Box, v0Offset: Int, v1Offset: Int
    ) -> Int {
        guard box.bodyStart < box.end else { return 0 }
        let version = buffer[box.bodyStart]
        let offset = box.bodyStart + (version == 1 ? v1Offset : v0Offset)
        let width = version == 1 ? 8 : 4
        guard offset + width <= box.end else { return 0 }
        var changed = false
        for index in offset..<offset + width where buffer[index] != 0 {
            buffer[index] = 0
            changed = true
        }
        return changed ? 1 : 0
    }

    private static func boxes(in buffer: UnsafeMutableBufferPointer<UInt8>, from start: Int, to end: Int) -> [Box] {
        var result: [Box] = []
        var offset = start
        while offset + 8 <= end {
            var size = Int(readUInt32(buffer, offset))
            var header = 8
            if size == 1 {
                guard offset + 16 <= end else { break }
                let large = readUInt64(buffer, offset + 8)
                guard large <= UInt64(Int.max) else { break }
                size = Int(large)
                header = 16
            } else if size == 0 {
                size = end - offset
            }
            guard size >= header, size <= end - offset else { break }
            let type = String(repairingUTF8: buffer[offset + 4..<offset + 8])
            result.append(Box(type: type, start: offset, bodyStart: offset + header, end: offset + size))
            offset += size
        }
        return result
    }

    private static func readUInt32(_ buffer: UnsafeMutableBufferPointer<UInt8>, _ offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(buffer[offset + $1]) }
    }

    private static func readUInt64(_ buffer: UnsafeMutableBufferPointer<UInt8>, _ offset: Int) -> UInt64 {
        (0..<8).reduce(UInt64(0)) { $0 << 8 | UInt64(buffer[offset + $1]) }
    }
}
