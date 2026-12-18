import BitChordCore
import BitChordTestSupport
import Foundation
import Testing

@testable import Downloads

@Suite("Format Eligibility Preflight & Cache")
struct FormatEligibilityPreflightTests {
    @Test
    func preflightHandlesLongFragmentedMP4InBoundedReadsAndInvalidatesCacheOnChange() throws {
        let dir = try TemporaryDirectory(prefix: "FormatEligibilityFMP4")
        defer { dir.remove() }

        let initSegment = try FixtureLoader(bundle: .module).data("itag140_init_segment.mp4")

        func box(type: String, payloadCount: Int) -> Data {
            var bytes = Data()
            var size = UInt32(8 + payloadCount).bigEndian
            bytes.append(Data(bytes: &size, count: 4))
            bytes.append(contentsOf: type.utf8)
            bytes.append(Data(repeating: 0x00, count: payloadCount))
            return bytes
        }

        // Build a 500-fragment fMP4 (1,003 top-level boxes: ftyp + moov + sidx + 500*(moof+mdat)).
        var fmp4 = Data(initSegment)
        let moof = box(type: "moof", payloadCount: 16)
        let mdat = box(type: "mdat", payloadCount: 32)
        for _ in 0..<500 {
            fmp4.append(moof)
            fmp4.append(mdat)
        }
        let fmp4URL = dir.url.appending(path: "long_fragmented.m4a")
        try fmp4.write(to: fmp4URL)

        #expect(FormatEligibility.preflightLocalFile(at: fmp4URL) == nil)
        #expect(FormatEligibility.preflightLocalFile(at: fmp4URL) == nil)

        var truncatedFirstMdat = Data(initSegment)
        truncatedFirstMdat.append(moof)
        truncatedFirstMdat.append(mdat.prefix(12))
        let truncatedFragmentURL = dir.url.appending(path: "truncated_fragment.m4a")
        try truncatedFirstMdat.write(to: truncatedFragmentURL)
        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: truncatedFragmentURL) {
            // Expected.
        } else {
            Issue.record("Fragmented MP4 truncated inside its initial mdat box must fail preflight")
        }

        try Data(fmp4.prefix(64)).write(to: fmp4URL)
        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: fmp4URL) {
            // Expected.
        } else {
            Issue.record("Preflight cache must invalidate when a file is modified/truncated on disk")
        }
    }

    @Test
    func preflightFollowsValidSymlinkHandlesBrokenSymlinkAndRejectsDirectorySymlink() throws {
        let dir = try TemporaryDirectory(prefix: "FormatEligibilitySymlink")
        defer { dir.remove() }

        let realM4a = try TestAudio.m4a(seconds: 1.0, at: dir.url.appending(path: "real.m4a"))
        let validLink = dir.url.appending(path: "valid_link.m4a")
        try FileManager.default.createSymbolicLink(at: validLink, withDestinationURL: realM4a)
        #expect(FormatEligibility.preflightLocalFile(at: validLink) == nil)

        let brokenLink = dir.url.appending(path: "broken_link.m4a")
        try FileManager.default.createSymbolicLink(
            at: brokenLink, withDestinationURL: dir.url.appending(path: "does_not_exist.m4a")
        )
        #expect(FormatEligibility.preflightLocalFile(at: brokenLink) == nil)

        let subdir = dir.url.appending(path: "folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
        let dirLink = dir.url.appending(path: "dir_link.m4a")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: subdir)
        #expect(
            FormatEligibility.preflightLocalFile(at: dirLink)
                == .truncatedOrUnreadable(reason: "Path is a directory")
        )
    }

    @Test
    func preflightDoesNotCacheTransientOpenFailure() throws {
        let dir = try TemporaryDirectory(prefix: "FormatEligibilityTransient")
        defer { dir.remove() }

        let fileURL = try TestAudio.m4a(seconds: 1.0, at: dir.url.appending(path: "transient.m4a"))
        let path = fileURL.path(percentEncoded: false)

        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)

        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: fileURL) {
            // Expected.
        } else {
            Issue.record("Expected unreadable file to fail preflight with .truncatedOrUnreadable")
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        #expect(FormatEligibility.preflightLocalFile(at: fileURL) == nil)
    }

    @Test
    func mpegPreflightScansPast64BytesAndAccountsForID3v24Footer() throws {
        let dir = try TemporaryDirectory(prefix: "FormatEligibilityMPEG")
        defer { dir.remove() }

        var paddedMP3 = Data(repeating: 0x00, count: 256)
        paddedMP3.append(contentsOf: [0xFF, 0xFB, 0x90, 0x00])
        paddedMP3.append(Data(repeating: 0x00, count: 128))
        let paddedURL = dir.url.appending(path: "padded.mp3")
        try paddedMP3.write(to: paddedURL)
        #expect(FormatEligibility.preflightLocalFile(at: paddedURL) == nil)

        var truncatedID3v24 = Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x10, 0x00, 0x00, 0x00, 0x10])
        truncatedID3v24.append(Data(repeating: 0x00, count: 16))
        truncatedID3v24.append(Data([0x33, 0x44, 0x49, 0x04, 0x00, 0x10, 0x00, 0x00, 0x00, 0x10]))
        let truncatedID3URL = dir.url.appending(path: "id3v24_truncated.mp3")
        try truncatedID3v24.write(to: truncatedID3URL)
        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: truncatedID3URL) {
            // Expected.
        } else {
            Issue.record("ID3v2.4 file with 0 audio bytes after its 10-byte footer must fail preflight")
        }

        var validID3v24 = truncatedID3v24
        validID3v24.append(contentsOf: [0xFF, 0xFB, 0x90, 0x00])
        let validID3URL = dir.url.appending(path: "id3v24_valid.mp3")
        try validID3v24.write(to: validID3URL)
        #expect(FormatEligibility.preflightLocalFile(at: validID3URL) == nil)
    }
}
