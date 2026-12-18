import AVFoundation
import BitChordCore
import Foundation
import os

// Evaluates additional audio formats (Android's playback/dsd/{DsdExtractor,DsdDecoders}.kt and
// download/WebmTagger.kt) against Apple's native AVFoundation runtime before widening any import,
// tagging, or playback filters.

/// Policy, empirical probe, conversion labeling, and preflight validation for additional local
/// audio formats (DSF, DFF/DSDIFF, WebM/Opus) and truncated files.
public enum FormatEligibility {
    /// Additional upstream formats evaluated against Apple's native AVFoundation stack.
    public enum AdditionalFormat: String, CaseIterable, Hashable, Sendable {
        case dsf
        case dff
        case webmOpus

        public var displayName: String {
            switch self {
            case .dsf: return "DSF"
            case .dff: return "DFF (DSDIFF)"
            case .webmOpus: return "WebM/Opus"
            }
        }

        public var fileExtensions: Set<String> {
            switch self {
            case .dsf: return ["dsf"]
            case .dff: return ["dff"]
            case .webmOpus: return ["webm", "weba", "opus"]
            }
        }

        /// Accurate pipeline label if this format is ever decoded via software conversion to PCM
        /// rather than played natively (never mislabeled as native bit-perfect DSD).
        public var conversionLabel: String {
            switch self {
            case .dsf, .dff: return "DSD → PCM"
            case .webmOpus: return "Opus → PCM"
            }
        }
    }

    /// Recorded native capability inventory for an evaluated format.
    public struct FormatCapability: Hashable, Sendable {
        public let format: AdditionalFormat
        public let decodes: Bool
        public let seeks: Bool
        public let readsTags: Bool
        /// Label to display whenever software conversion to PCM is used; nil if native passthrough.
        public let conversionLabel: String?
        /// Why the format is kept out of native import/tagging/playback filters, or nil if supported.
        public let rejectionReason: String?

        public var isSupported: Bool {
            FormatEligibility.supported(decodes: decodes, seeks: seeks, readsTags: readsTags)
        }

        public init(
            format: AdditionalFormat,
            decodes: Bool,
            seeks: Bool,
            readsTags: Bool,
            conversionLabel: String? = nil,
            rejectionReason: String? = nil
        ) {
            self.format = format
            self.decodes = decodes
            self.seeks = seeks
            self.readsTags = readsTags
            self.conversionLabel = conversionLabel
            self.rejectionReason = rejectionReason
        }
    }

    /// Runtime probe outcome measured directly against Apple's `AVURLAsset` / `AVAssetReader` /
    /// ``EmbeddedTags`` stack on the current platform.
    public struct ProbeResult: Hashable, Sendable {
        public let decodes: Bool
        public let seeks: Bool
        public let readsTags: Bool
        public let isPlayable: Bool
        public let durationSeconds: Double?
        public let decodedFrames: Int
        public let seekDecodedFrames: Int
        public let tags: EmbeddedTags

        public var isSupported: Bool {
            FormatEligibility.supported(decodes: decodes, seeks: seeks, readsTags: readsTags)
        }
    }

    /// Why a local file was rejected before import or playback queueing.
    public enum Rejection: Hashable, Sendable {
        case unsupportedFormat(fileExtension: String, reason: String)
        case emptyFile
        case truncatedOrUnreadable(reason: String)

        public var userMessage: String {
            switch self {
            case .unsupportedFormat: return "Can't be played on this device"
            case .emptyFile: return "The file is empty"
            case .truncatedOrUnreadable: return "Can't be played on this device"
            }
        }
    }

    /// A format widens import/tagging/playback filters only when native decoding, seeking, and
    /// metadata tag reading all succeed end-to-end.
    public static func supported(decodes: Bool, seeks: Bool, readsTags: Bool) -> Bool {
        decodes && seeks && readsTags
    }

    /// Empirical native AVFoundation capability inventory on Apple platforms (macOS and iOS).
    ///
    /// None of DSF, DFF (DSDIFF), or WebM/Opus pass native decode + seek + tags on AVFoundation
    /// without adding unapproved third-party decoders, so ``LocalMediaFilter/musicExtensions``,
    /// ``LocalMediaFilter/playableExtensions``, and ``MediaTagger/taggable`` remain closed to them.
    public static let evaluatedInventory: [FormatCapability] = [
        FormatCapability(
            format: .dsf,
            decodes: false,
            seeks: false,
            readsTags: false,
            conversionLabel: AdditionalFormat.dsf.conversionLabel,
            rejectionReason: "AVFoundation does not decode DSF (DSD Stream File) natively"
        ),
        FormatCapability(
            format: .dff,
            decodes: false,
            seeks: false,
            readsTags: false,
            conversionLabel: AdditionalFormat.dff.conversionLabel,
            rejectionReason: "AVFoundation does not decode DFF (DSDIFF) natively"
        ),
        FormatCapability(
            format: .webmOpus,
            decodes: false,
            seeks: false,
            readsTags: false,
            conversionLabel: AdditionalFormat.webmOpus.conversionLabel,
            rejectionReason: "AVFoundation does not decode or seek WebM/Opus containers natively"
        )
    ]

    /// Capability record for a file extension, if it belongs to one of the evaluated formats.
    public static func capability(forExtension ext: String) -> FormatCapability? {
        let lower = ext.lowercased()
        return evaluatedInventory.first { $0.format.fileExtensions.contains(lower) }
    }

    /// Returns an accurate conversion label whenever audio is software-converted to PCM, or nil
    /// when played in its native format. Ensures converted DSD is labeled `"DSD → PCM"` rather
    /// than native DSD.
    public static func conversionLabel(forCodec codec: String, convertedToPCM: Bool) -> String? {
        guard convertedToPCM else { return nil }
        let lower = codec.lowercased().trimmingCharacters(in: .whitespaces)
        switch lower {
        case "dsf", "dff", "dsd", "dsd64", "dsd128", "dsd256":
            return "DSD → PCM"
        case "opus", "webm", "weba":
            return "Opus → PCM"
        default:
            return lower.isEmpty ? "PCM (converted)" : "\(lower.uppercased()) → PCM"
        }
    }

    // MARK: - Runtime Probe

    /// Separately measures native decode, seek, and metadata tag reading for a local file on the
    /// current Apple runtime (`AVURLAsset`, `AVAssetReader`, and ``EmbeddedTags``).
    public static func probe(url: URL) async -> ProbeResult {
        let tags = await EmbeddedTags.read(from: url)
        let readsTags = tags.title != nil || tags.artist != nil || tags.album != nil

        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let isPlayable = (try? await asset.load(.isPlayable)) ?? false
        let loadedDuration = try? await asset.load(.duration)
        let durationSeconds: Double? =
            loadedDuration.flatMap { $0.isNumeric && $0.seconds > 0 ? $0.seconds : nil } ?? tags.durationSeconds

        guard isPlayable, let duration = durationSeconds, duration > 0,
            let track = try? await asset.loadTracks(withMediaType: .audio).first
        else {
            return ProbeResult(
                decodes: false, seeks: false, readsTags: readsTags, isPlayable: isPlayable,
                durationSeconds: durationSeconds, decodedFrames: 0, seekDecodedFrames: 0, tags: tags)
        }

        let initial = decodeFrames(asset: asset, track: track, startSeconds: 0, maxFrames: 65_536)
        let decodes = initial.succeeded && initial.frames > 0

        let seekDecodedFrames: Int
        let seeks: Bool
        if decodes {
            let seekTarget = min(max(duration * 0.25, 0.01), max(duration * 0.5, 0.005))
            if seekTarget > 0, seekTarget < duration {
                let seekRead = decodeFrames(asset: asset, track: track, startSeconds: seekTarget, maxFrames: 32_768)
                seekDecodedFrames = seekRead.frames
                seeks = seekRead.succeeded && seekRead.frames > 0
            } else {
                seekDecodedFrames = 0
                seeks = false
            }
        } else {
            seekDecodedFrames = 0
            seeks = false
        }

        return ProbeResult(
            decodes: decodes,
            seeks: seeks,
            readsTags: readsTags,
            isPlayable: isPlayable,
            durationSeconds: duration,
            decodedFrames: initial.frames,
            seekDecodedFrames: seekDecodedFrames,
            tags: tags
        )
    }

    private static func decodeFrames(
        asset: AVURLAsset, track: AVAssetTrack, startSeconds: Double, maxFrames: Int
    ) -> (succeeded: Bool, frames: Int) {
        guard let reader = try? AVAssetReader(asset: asset) else { return (false, 0) }
        if startSeconds > 0 {
            reader.timeRange = CMTimeRange(
                start: CMTime(seconds: startSeconds, preferredTimescale: 600),
                duration: .positiveInfinity)
        }
        let output = AVAssetReaderTrackOutput(
            track: track,
            outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false
            ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return (false, 0) }
        reader.add(output)
        guard reader.startReading() else { return (false, 0) }

        var totalFrames = 0
        while let sample = output.copyNextSampleBuffer() {
            totalFrames += CMSampleBufferGetNumSamples(sample)
            if totalFrames >= maxFrames {
                reader.cancelReading()
                return (true, totalFrames)
            }
        }
        return (reader.status == .completed && totalFrames > 0, totalFrames)
    }

    // MARK: - Pre-Queue & Pre-Import Validation

    private struct PreflightCacheKey: Hashable, Sendable {
        let path: String
        let size: Int64
        let modificationTime: TimeInterval?
        let fileNumber: UInt64?
    }

    private final class PreflightCache: Sendable {
        private let entries = OSAllocatedUnfairLock(initialState: [PreflightCacheKey: Rejection?]())
        private static let capacity = 512

        func value(for key: PreflightCacheKey) -> Rejection?? {
            entries.withLock { $0[key] }
        }

        func store(_ value: Rejection?, for key: PreflightCacheKey) {
            entries.withLock { state in
                if state.count >= Self.capacity { state.removeAll(keepingCapacity: true) }
                state[key] = value
            }
        }
    }

    private static let preflightCache = PreflightCache()

    /// Sniffs leading magic bytes for unsupported container formats (DSF, DFF, WebM/EBML, Ogg)
    /// so disguised files are caught even if given a playable extension.
    public static func detectUnsupportedContainer(in header: Data) -> String? {
        let bytes = [UInt8](header.prefix(16))
        if bytes.count >= 4, bytes[0] == 0x44, bytes[1] == 0x53, bytes[2] == 0x44, bytes[3] == 0x20 {
            return "DSF"
        }
        if bytes.count >= 16,
            bytes[0] == 0x46, bytes[1] == 0x52, bytes[2] == 0x4D, bytes[3] == 0x38,
            bytes[12] == 0x44, bytes[13] == 0x53, bytes[14] == 0x44, bytes[15] == 0x20
        {
            return "DFF"
        }
        if bytes.count >= 4, bytes[0] == 0x1A, bytes[1] == 0x45, bytes[2] == 0xDF, bytes[3] == 0xA3 {
            return "WebM/Matroska"
        }
        if bytes.count >= 4, bytes[0] == 0x4F, bytes[1] == 0x67, bytes[2] == 0x67, bytes[3] == 0x53 {
            return "Ogg/Opus"
        }
        return nil
    }

    /// Fast, synchronous preflight check safe to run on the main actor before a local file enters
    /// the playback queue.
    ///
    /// Rejects unsupported extensions (DSF, DFF, WebM, Opus, Ogg, non-audio), disguised unsupported
    /// containers by magic bytes, empty files, and structurally truncated containers using O(1)
    /// bounded header reads cached by `(path, size, mtime, inode)`. Returns `nil` when the file
    /// passes preflight (or when a file with a playable extension is missing on disk, leaving
    /// missing-file recovery to the playback engine).
    public static func preflightLocalFile(at url: URL) -> Rejection? {
        let ext = url.pathExtension.lowercased()
        if !LocalMediaFilter.isPlayableAudioFileName(url.lastPathComponent) {
            let reason = capability(forExtension: ext)?.rejectionReason ?? "Unsupported audio format (.\(ext))"
            return .unsupportedFormat(fileExtension: ext, reason: reason)
        }

        let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
        let path = resolvedURL.path(percentEncoded: false)
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: path)
        } catch {
            return nil
        }
        let fileType = attributes[.type] as? FileAttributeType
        if fileType == .typeSymbolicLink {
            // `resolvingSymlinksInPath()` leaves broken symlinks unresolved; let missing-file recovery handle them.
            return nil
        }
        if fileType == .typeDirectory {
            return .truncatedOrUnreadable(reason: "Path is a directory")
        }

        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        guard size > 0 else { return .emptyFile }

        let cacheKey = PreflightCacheKey(
            path: path,
            size: size,
            modificationTime: (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate,
            fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value
        )
        if let cached = preflightCache.value(for: cacheKey) {
            return cached
        }

        let inspection = inspectLocalFileHeader(url: resolvedURL, ext: ext, fileSize: size)
        if inspection.cacheable {
            preflightCache.store(inspection.rejection, for: cacheKey)
        }
        return inspection.rejection
    }

    private static func inspectLocalFileHeader(
        url: URL, ext: String, fileSize: Int64
    ) -> (rejection: Rejection?, cacheable: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return (.truncatedOrUnreadable(reason: "File could not be opened"), false)
        }
        defer { try? handle.close() }

        guard let header = try? handle.read(upToCount: 64), !header.isEmpty else {
            return (.truncatedOrUnreadable(reason: "File header could not be read"), false)
        }
        if let unsupported = detectUnsupportedContainer(in: header) {
            return (
                .unsupportedFormat(
                    fileExtension: ext,
                    reason: "\(unsupported) container is not natively supported by AVFoundation"),
                true
            )
        }

        if let structuralReason = checkContainerIntegrity(
            ext: ext, header: header, fileSize: fileSize, handle: handle)
        {
            return (.truncatedOrUnreadable(reason: structuralReason), true)
        }
        return (nil, true)
    }

    /// Full async validation for importing local files: runs ``preflightLocalFile(at:)`` plus a
    /// live AVFoundation decode and seek probe so truncated or undecodable files never enter the
    /// library.
    public static func validateLocalFile(at url: URL) async -> Rejection? {
        if let fastRejection = preflightLocalFile(at: url) {
            return fastRejection
        }
        let result = await probe(url: url)
        guard result.decodes, result.seeks else {
            return .truncatedOrUnreadable(reason: "AVFoundation could not decode and seek the audio file")
        }
        return nil
    }

    // MARK: - Container Structural Checks

    private static func checkContainerIntegrity(
        ext: String, header: Data, fileSize: Int64, handle: FileHandle
    ) -> String? {
        let bytes = [UInt8](header)
        switch ext {
        case "m4a", "m4b", "mp4":
            return checkMP4Integrity(fileSize: fileSize, handle: handle)
        case "wav":
            return checkRIFFIntegrity(bytes: bytes, fileSize: fileSize, handle: handle)
        case "aif", "aiff", "aifc":
            return checkAIFFIntegrity(bytes: bytes, fileSize: fileSize)
        case "flac":
            return checkFLACIntegrity(bytes: bytes, fileSize: fileSize, handle: handle)
        case "caf":
            guard bytes.count >= 4, bytes[0] == 0x63, bytes[1] == 0x61, bytes[2] == 0x66, bytes[3] == 0x66,
                fileSize >= 32
            else {
                return "Truncated or invalid CAF header"
            }
            return nil
        case "mp3", "aac":
            return checkMPEGHeader(bytes: bytes, fileSize: fileSize, handle: handle)
        default:
            return nil
        }
    }

    /// O(1) bounded top-level MP4 box check: validates `ftyp`, `moov`, and the initial media box
    /// without walking every `moof`/`mdat` pair in long fragmented MP4 downloads.
    private static func checkMP4Integrity(fileSize: Int64, handle: FileHandle) -> String? {
        guard fileSize >= 16 else { return "Truncated MP4 container" }
        var offset: UInt64 = 0
        var sawFtyp = false
        var sawMoov = false
        var sawMedia = false
        let limit = UInt64(fileSize)

        for _ in 0..<16 where offset < limit {
            guard offset + 8 <= limit else { return "Truncated MP4 box header" }
            do {
                try handle.seek(toOffset: offset)
                guard let boxHeader = try handle.read(upToCount: 16), boxHeader.count >= 8 else {
                    return "Truncated MP4 box header"
                }
                let raw = [UInt8](boxHeader)
                let size32 = UInt64(readBE32(raw, 0))
                let type = String(bytes: raw[4..<8], encoding: .isoLatin1) ?? ""
                let boxSize: UInt64
                if size32 == 0 {
                    boxSize = limit - offset
                } else if size32 == 1 {
                    guard raw.count >= 16 else { return "Truncated MP4 64-bit box header" }
                    boxSize = readBE64(raw, 8)
                    guard boxSize >= 16 else { return "Invalid MP4 64-bit box size" }
                } else {
                    guard size32 >= 8 else { return "Invalid MP4 box size" }
                    boxSize = size32
                }
                guard boxSize <= limit - offset else { return "Truncated MP4 \(type) box" }
                if type == "ftyp" { sawFtyp = true }
                if type == "moov" { sawMoov = true }
                if type == "mdat" { sawMedia = true }
                offset += boxSize
                if sawFtyp && sawMoov && sawMedia { break }
            } catch {
                return "Unreadable MP4 container"
            }
        }
        guard sawFtyp, sawMoov else { return "Incomplete MP4 container (missing moov atom)" }
        return nil
    }

    private static func checkRIFFIntegrity(bytes: [UInt8], fileSize: Int64, handle: FileHandle) -> String? {
        guard bytes.count >= 12,
            bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46, // RIFF
            bytes[8] == 0x57, bytes[9] == 0x41, bytes[10] == 0x56, bytes[11] == 0x45 // WAVE
        else {
            return "Invalid WAV RIFF header"
        }
        let declaredRiffSize = Int64(readLE32(bytes, 4))
        guard declaredRiffSize >= 36, 8 + declaredRiffSize <= fileSize else {
            return "Truncated WAV RIFF payload"
        }
        var offset: UInt64 = 12
        let limit = UInt64(fileSize)
        var sawData = false
        for _ in 0..<64 where offset + 8 <= limit {
            do {
                try handle.seek(toOffset: offset)
                guard let chunk = try handle.read(upToCount: 8), chunk.count == 8 else {
                    return "Truncated WAV chunk header"
                }
                let raw = [UInt8](chunk)
                let size = UInt64(readLE32(raw, 4))
                guard size <= limit - (offset + 8) else { return "Truncated WAV chunk" }
                if raw[0] == 0x64, raw[1] == 0x61, raw[2] == 0x74, raw[3] == 0x61, size > 0 {
                    sawData = true
                    break
                }
                let padded = size + (size & 1)
                offset += 8 + padded
            } catch {
                return "Unreadable WAV container"
            }
        }
        return sawData ? nil : "WAV file has no complete audio data chunk"
    }

    private static func checkAIFFIntegrity(bytes: [UInt8], fileSize: Int64) -> String? {
        guard bytes.count >= 12,
            bytes[0] == 0x46, bytes[1] == 0x4F, bytes[2] == 0x52, bytes[3] == 0x4D, // FORM
            bytes[8] == 0x41, bytes[9] == 0x49, bytes[10] == 0x46,
            bytes[11] == 0x46 || bytes[11] == 0x43 // AIFF or AIFC
        else {
            return "Invalid AIFF header"
        }
        let declaredSize = Int64(readBE32(bytes, 4))
        guard declaredSize >= 12, 8 + declaredSize <= fileSize else {
            return "Truncated AIFF payload"
        }
        return nil
    }

    private static func checkFLACIntegrity(bytes: [UInt8], fileSize: Int64, handle: FileHandle) -> String? {
        guard bytes.count >= 4,
            bytes[0] == 0x66, bytes[1] == 0x4C, bytes[2] == 0x61, bytes[3] == 0x43 // fLaC
        else {
            return "Invalid FLAC stream marker"
        }
        var offset: UInt64 = 4
        let limit = UInt64(fileSize)
        var foundLastMetadata = false
        for _ in 0..<128 where offset + 4 <= limit {
            do {
                try handle.seek(toOffset: offset)
                guard let header = try handle.read(upToCount: 4), header.count == 4 else {
                    return "Truncated FLAC metadata header"
                }
                let raw = [UInt8](header)
                let isLast = (raw[0] & 0x80) != 0
                let length = (UInt64(raw[1]) << 16) | (UInt64(raw[2]) << 8) | UInt64(raw[3])
                guard length <= limit - (offset + 4) else { return "Truncated FLAC metadata block" }
                offset += 4 + length
                if isLast {
                    foundLastMetadata = true
                    break
                }
            } catch {
                return "Unreadable FLAC container"
            }
        }
        guard foundLastMetadata, offset < limit else {
            return "Truncated FLAC file (missing audio frames)"
        }
        return nil
    }

    private static func checkMPEGHeader(bytes: [UInt8], fileSize: Int64, handle: FileHandle) -> String? {
        guard bytes.count >= 10 else { return "Truncated MPEG audio file" }
        // ID3v2 header: "ID3" + version(2) + flags(1) + syncsafe size(4).
        if bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            let tagSize =
                (Int64(bytes[6] & 0x7F) << 21) | (Int64(bytes[7] & 0x7F) << 14)
                | (Int64(bytes[8] & 0x7F) << 7) | Int64(bytes[9] & 0x7F)
            let footerSize: Int64 = (bytes[3] >= 4 && (bytes[5] & 0x10) != 0) ? 10 : 0
            guard 10 + tagSize + footerSize < fileSize else { return "Truncated ID3-tagged audio file" }
            return nil
        }
        // Raw MPEG/ADTS frame sync (11 set bits) within the first 4096 bytes.
        var scanBytes = bytes
        if fileSize > Int64(bytes.count), bytes.count < 4096 {
            let remaining = min(4096 - bytes.count, Int(min(fileSize - Int64(bytes.count), 4096)))
            if remaining > 0, let extra = try? handle.read(upToCount: remaining), !extra.isEmpty {
                scanBytes.append(contentsOf: extra)
            }
        }
        for index in 0..<(scanBytes.count - 1)
        where scanBytes[index] == 0xFF && (scanBytes[index + 1] & 0xE0) == 0xE0 {
            return nil
        }
        return "Missing MPEG/ADTS audio frame sync"
    }

    private static func readBE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    private static func readBE64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        (UInt64(readBE32(bytes, offset)) << 32) | UInt64(readBE32(bytes, offset + 4))
    }

    private static func readLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
    }
}
