import Foundation
import zlib

/// Gzip compression and decompression using Apple SDK's built-in `zlib` (no third-party packages).
///
/// Produces standard RFC 1952 `.gz` streams interchangeable with Android's `GZIPOutputStream` and
/// `GZIPInputStream`.
public enum DriveGzip {
    /// Upper bound for a single decompressed manifest or month file (64 MB) to guard against
    /// corrupt streams or decompression bombs.
    static let maxDecompressedBytes = 64 * 1_024 * 1_024
    private static let chunkSize = 16 * 1_024

    public static func compress(_ input: Data) throws -> Data {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16,
            MAX_MEM_LEVEL,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw DriveAPIError.corruptArchive
        }
        defer { deflateEnd(&stream) }

        var output = Data()
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let status: Int32 = input.withUnsafeBytes { rawInput in
            if let base = rawInput.bindMemory(to: Bytef.self).baseAddress {
                stream.next_in = UnsafeMutablePointer(mutating: base)
            }
            stream.avail_in = uInt(input.count)

            var result: Int32 = Z_OK
            repeat {
                result = buffer.withUnsafeMutableBytes { rawBuffer in
                    stream.next_out = rawBuffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    let code = deflate(&stream, Z_FINISH)
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0, let outBase = rawBuffer.baseAddress {
                        output.append(outBase.assumingMemoryBound(to: UInt8.self), count: produced)
                    }
                    return code
                }
            } while result == Z_OK
            return result
        }

        guard status == Z_STREAM_END else {
            throw DriveAPIError.corruptArchive
        }
        return output
    }

    public static func decompress(_ input: Data) throws -> Data {
        guard input.count >= 18 else {
            // Minimum RFC 1952 gzip archive is 10-byte header + 8-byte trailer.
            throw DriveAPIError.corruptArchive
        }
        var stream = z_stream()
        let initStatus = inflateInit2_(
            &stream,
            MAX_WBITS + 16,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw DriveAPIError.corruptArchive
        }
        defer { inflateEnd(&stream) }

        var output = Data()
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        let status: Int32 = input.withUnsafeBytes { rawInput in
            guard let base = rawInput.bindMemory(to: Bytef.self).baseAddress else {
                return Z_DATA_ERROR
            }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(input.count)

            var result: Int32 = Z_OK
            repeat {
                result = buffer.withUnsafeMutableBytes { rawBuffer in
                    stream.next_out = rawBuffer.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    let code = inflate(&stream, Z_NO_FLUSH)
                    let produced = chunkSize - Int(stream.avail_out)
                    if produced > 0, let outBase = rawBuffer.baseAddress {
                        if output.count + produced > maxDecompressedBytes {
                            return Z_MEM_ERROR
                        }
                        output.append(outBase.assumingMemoryBound(to: UInt8.self), count: produced)
                    }
                    return code
                }
            } while result == Z_OK
            return result
        }

        guard status == Z_STREAM_END else {
            throw DriveAPIError.corruptArchive
        }
        return output
    }
}
