import BitChordCore
import BitChordTestSupport
import Foundation
import XCTest

@testable import Downloads

final class FormatEligibilityTests: XCTestCase {
    private func fixtureURL(_ name: String) throws -> URL {
        let data = try FixtureLoader(bundle: .module).data(name)
        let dir = try makeTemporaryDirectory()
        let url = dir.appending(path: name)
        try data.write(to: url)
        return url
    }

    func testUnseekableSample() {
        XCTAssertEqual(FormatEligibility.supported(decodes: true, seeks: false, readsTags: true), false)
    }

    func testSupportedRequiresDecodeSeekAndTags() {
        XCTAssertTrue(FormatEligibility.supported(decodes: true, seeks: true, readsTags: true))
        XCTAssertFalse(FormatEligibility.supported(decodes: false, seeks: true, readsTags: true))
        XCTAssertFalse(FormatEligibility.supported(decodes: true, seeks: false, readsTags: true))
        XCTAssertFalse(FormatEligibility.supported(decodes: true, seeks: true, readsTags: false))
        XCTAssertFalse(FormatEligibility.supported(decodes: false, seeks: false, readsTags: false))
    }

    /// Control check: proves the empirical probe detects decode, seek, and tags on natively
    /// supported containers (tagged M4A and FLAC) so negative results on DSF/DFF/WebM are real.
    func testProbeControlPassesForTaggedM4aAndFlac() async throws {
        let dir = try makeTemporaryDirectory()

        let m4aURL = try TestAudio.m4a(seconds: 1.5, at: dir.appending(path: "control.m4a"))
        let taggedM4a = try XCTUnwrap(
            Mp4Tagger.tag(
                try Data(contentsOf: m4aURL), title: "Control M4A", artist: "BitChord", album: "Probe",
                lyrics: nil, cover: nil, coverIsPng: false))
        try taggedM4a.write(to: m4aURL)

        let m4aProbe = await FormatEligibility.probe(url: m4aURL)
        XCTAssertTrue(m4aProbe.decodes, "native M4A must decode")
        XCTAssertTrue(m4aProbe.seeks, "native M4A must seek")
        XCTAssertTrue(m4aProbe.readsTags, "native M4A must read tags")
        XCTAssertEqual(m4aProbe.tags.title, "Control M4A")
        XCTAssertTrue(m4aProbe.isSupported)
        XCTAssertNil(FormatEligibility.preflightLocalFile(at: m4aURL))
        let m4aValidation = await FormatEligibility.validateLocalFile(at: m4aURL)
        XCTAssertNil(m4aValidation)

        let flacURL = try TestAudio.flac(seconds: 1.5, at: dir.appending(path: "control.flac"))
        let taggedFlac = try XCTUnwrap(
            FlacTagger.tag(
                try Data(contentsOf: flacURL), title: "Control FLAC", artist: "BitChord", album: "Probe",
                lyrics: nil, cover: nil, coverMime: "image/jpeg"))
        try taggedFlac.write(to: flacURL)

        let flacProbe = await FormatEligibility.probe(url: flacURL)
        XCTAssertTrue(flacProbe.decodes, "native FLAC must decode")
        XCTAssertTrue(flacProbe.seeks, "native FLAC must seek")
        XCTAssertTrue(flacProbe.readsTags, "native FLAC must read tags")
        XCTAssertEqual(flacProbe.tags.title, "Control FLAC")
        XCTAssertTrue(flacProbe.isSupported)
        XCTAssertNil(FormatEligibility.preflightLocalFile(at: flacURL))
        let flacValidation = await FormatEligibility.validateLocalFile(at: flacURL)
        XCTAssertNil(flacValidation)
    }

    /// Empirical probe against Apple's AVFoundation runtime for spec-valid DSF, DFF, and WebM/Opus
    /// fixtures. Records decode, seek, and metadata results separately and verifies they match the
    /// declared native capability inventory.
    func testEmpiricalProbeOfDSFDFFAndWebMOpusFixtures() async throws {
        let cases: [(fixture: String, format: FormatEligibility.AdditionalFormat)] = [
            ("sample.dsf", .dsf),
            ("sample.dff", .dff),
            ("sample.webm", .webmOpus)
        ]

        for entry in cases {
            let url = try fixtureURL(entry.fixture)
            let result = await FormatEligibility.probe(url: url)
            let inventory = try XCTUnwrap(
                FormatEligibility.evaluatedInventory.first { $0.format == entry.format })

            XCTAssertEqual(
                result.decodes, inventory.decodes,
                "\(entry.fixture) decode capability diverged from inventory")
            XCTAssertEqual(
                result.seeks, inventory.seeks,
                "\(entry.fixture) seek capability diverged from inventory")
            XCTAssertEqual(
                result.readsTags, inventory.readsTags,
                "\(entry.fixture) tag capability diverged from inventory")
            XCTAssertFalse(
                result.isSupported,
                "\(entry.fixture) must not be marked natively supported without full decode+seek+tags")

            let preflight = FormatEligibility.preflightLocalFile(at: url)
            XCTAssertNotNil(preflight, "\(entry.fixture) must be rejected at preflight")
            if case .unsupportedFormat = preflight {
                // Expected.
            } else {
                XCTFail("Expected .unsupportedFormat for \(entry.fixture), got \(String(describing: preflight))")
            }
        }
    }

    /// Truncated files across both unsupported containers (DSF, DFF, WebM) and natively playable
    /// formats (M4A, WAV, FLAC) must fail validation cleanly without crashing.
    func testTruncatedFixturesAreRejectedCleanly() async throws {
        for fixture in [
            "sample_truncated.dsf", "sample_truncated.dff", "sample_truncated.webm", "sample_truncated.m4a"
        ] {
            let url = try fixtureURL(fixture)
            let probe = await FormatEligibility.probe(url: url)
            XCTAssertFalse(probe.decodes, "\(fixture) must not decode")
            XCTAssertFalse(probe.seeks, "\(fixture) must not seek")
            XCTAssertFalse(probe.isSupported, "\(fixture) must not be supported")
            XCTAssertNotNil(FormatEligibility.preflightLocalFile(at: url), "\(fixture) must fail preflight")
            let validation = await FormatEligibility.validateLocalFile(at: url)
            XCTAssertNotNil(validation, "\(fixture) must fail async validation")
        }

        // Truncated WAV (valid RIFF header declaring 2s of PCM, cut short mid-payload)
        let dir = try makeTemporaryDirectory()
        let fullWav = try TestAudio.wav(seconds: 2.0, at: dir.appending(path: "full.wav"))
        let truncatedWav = dir.appending(path: "truncated.wav")
        try Data(try Data(contentsOf: fullWav).prefix(512)).write(to: truncatedWav)
        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: truncatedWav) {
            // Expected.
        } else {
            XCTFail("Truncated WAV must fail preflight with .truncatedOrUnreadable")
        }

        // Truncated FLAC (valid fLaC header, cut off inside metadata / before audio frames)
        let fullFlac = try TestAudio.flac(seconds: 2.0, at: dir.appending(path: "full.flac"))
        let truncatedFlac = dir.appending(path: "truncated.flac")
        try Data(try Data(contentsOf: fullFlac).prefix(48)).write(to: truncatedFlac)
        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: truncatedFlac) {
            // Expected.
        } else {
            XCTFail("Truncated FLAC must fail preflight with .truncatedOrUnreadable")
        }
        let flacValidation = await FormatEligibility.validateLocalFile(at: truncatedFlac)
        XCTAssertNotNil(flacValidation)
    }

    func testConversionLabelsAreAccurateAndNeverMislabelConvertedDSDAsNative() {
        XCTAssertEqual(FormatEligibility.conversionLabel(forCodec: "dsf", convertedToPCM: true), "DSD → PCM")
        XCTAssertEqual(FormatEligibility.conversionLabel(forCodec: "dff", convertedToPCM: true), "DSD → PCM")
        XCTAssertEqual(FormatEligibility.conversionLabel(forCodec: "dsd64", convertedToPCM: true), "DSD → PCM")
        XCTAssertEqual(FormatEligibility.conversionLabel(forCodec: "opus", convertedToPCM: true), "Opus → PCM")
        XCTAssertEqual(FormatEligibility.conversionLabel(forCodec: "webm", convertedToPCM: true), "Opus → PCM")
        XCTAssertNil(FormatEligibility.conversionLabel(forCodec: "flac", convertedToPCM: false))
        XCTAssertNil(FormatEligibility.conversionLabel(forCodec: "dsf", convertedToPCM: false))

        for entry in FormatEligibility.evaluatedInventory where entry.format == .dsf || entry.format == .dff {
            XCTAssertEqual(entry.conversionLabel, "DSD → PCM")
            XCTAssertFalse(entry.isSupported)
        }
    }

    func testImportAndTaggerFiltersStayClosedToUnsupportedFormats() {
        for ext in ["dsf", "dff", "webm", "weba", "opus", "ogg"] {
            XCTAssertFalse(LocalMediaFilter.musicExtensions.contains(ext), "musicExtensions must exclude .\(ext)")
            XCTAssertFalse(LocalMediaFilter.playableExtensions.contains(ext), "playableExtensions must exclude .\(ext)")
            XCTAssertFalse(MediaTagger.taggable.contains(ext), "MediaTagger.taggable must exclude .\(ext)")
            XCTAssertFalse(MediaTagger.carriesTags(ext), "MediaTagger.carriesTags must be false for .\(ext)")
        }
    }

    func testDisguisedUnsupportedContainerIsRejectedEvenWithPlayableExtension() async throws {
        let dir = try makeTemporaryDirectory()
        let disguisedDsf = dir.appending(path: "disguised.flac")
        try FixtureLoader(bundle: .module).data("sample.dsf").write(to: disguisedDsf)
        let disguisedWebm = dir.appending(path: "disguised.m4a")
        try FixtureLoader(bundle: .module).data("sample.webm").write(to: disguisedWebm)

        if case .unsupportedFormat = FormatEligibility.preflightLocalFile(at: disguisedDsf) {
            // Expected.
        } else {
            XCTFail("Disguised DSF must be rejected by magic-byte preflight")
        }
        if case .unsupportedFormat = FormatEligibility.preflightLocalFile(at: disguisedWebm) {
            // Expected.
        } else {
            XCTFail("Disguised WebM must be rejected by magic-byte preflight")
        }
    }

    @MainActor
    func testLocalMusicImporterRejectsUnsupportedAndTruncatedFiles() async throws {
        let dir = try makeTemporaryDirectory()
        let dsf = try fixtureURL("sample.dsf")
        let dff = try fixtureURL("sample.dff")
        let webm = try fixtureURL("sample.webm")
        let truncatedM4a = try fixtureURL("sample_truncated.m4a")

        // Also a truncated WAV (cut mid-payload after header)
        let fullWav = try TestAudio.wav(seconds: 2.0, at: dir.appending(path: "full.wav"))
        let truncatedWav = dir.appending(path: "truncated.wav")
        try Data(try Data(contentsOf: fullWav).prefix(512)).write(to: truncatedWav)

        let library = DownloadLibrary(store: DownloadStore(root: dir.appending(path: "store")))
        let importer = LocalMusicImporter(library: library, filterNonMusicAudio: false)

        let result = await importer.importItems(at: [dsf, dff, webm, truncatedM4a, truncatedWav])
        XCTAssertTrue(result.imported.isEmpty, "unsupported and truncated files must never enter the library")
        XCTAssertEqual(result.skipped.count, 5)
        XCTAssertTrue(library.songs().isEmpty)
    }

    /// Fragmented MP4 downloads contain hundreds of `moof`/`mdat` pairs; synchronous preflight must
    /// accept a valid multi-fragment file via O(1) bounded header inspection, reject truncated
    /// fragments, and invalidate its cache automatically if a file changes on disk.
    func testPreflightHandlesLongFragmentedMP4InBoundedReadsAndInvalidatesCacheOnChange() throws {
        let dir = try makeTemporaryDirectory()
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
        let fmp4URL = dir.appending(path: "long_fragmented.m4a")
        try fmp4.write(to: fmp4URL)

        XCTAssertNil(FormatEligibility.preflightLocalFile(at: fmp4URL), "valid multi-fragment fMP4 must pass preflight")
        XCTAssertNil(FormatEligibility.preflightLocalFile(at: fmp4URL), "cached preflight hit must still pass")

        // A fragmented MP4 truncated inside its first `mdat` box must fail preflight.
        var truncatedFirstMdat = Data(initSegment)
        truncatedFirstMdat.append(moof)
        truncatedFirstMdat.append(mdat.prefix(12))
        let truncatedFragmentURL = dir.appending(path: "truncated_fragment.m4a")
        try truncatedFirstMdat.write(to: truncatedFragmentURL)
        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: truncatedFragmentURL) {
            // Expected.
        } else {
            XCTFail("Fragmented MP4 truncated inside its initial mdat box must fail preflight")
        }

        // Overwriting the previously cached URL with truncated bytes must invalidate the cache.
        try Data(fmp4.prefix(64)).write(to: fmp4URL)
        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: fmp4URL) {
            // Expected.
        } else {
            XCTFail("Preflight cache must invalidate when a file is modified/truncated on disk")
        }
    }

    func testPreflightFollowsValidSymlinkHandlesBrokenSymlinkAndRejectsDirectorySymlink() throws {
        let dir = try makeTemporaryDirectory()
        let realM4a = try TestAudio.m4a(seconds: 1.0, at: dir.appending(path: "real.m4a"))
        let validLink = dir.appending(path: "valid_link.m4a")
        try FileManager.default.createSymbolicLink(at: validLink, withDestinationURL: realM4a)
        XCTAssertNil(
            FormatEligibility.preflightLocalFile(at: validLink),
            "valid symlink to a playable .m4a must pass preflight")

        let brokenLink = dir.appending(path: "broken_link.m4a")
        try FileManager.default.createSymbolicLink(
            at: brokenLink, withDestinationURL: dir.appending(path: "does_not_exist.m4a"))
        XCTAssertNil(
            FormatEligibility.preflightLocalFile(at: brokenLink),
            "broken symlink must return nil so missing-file recovery runs")

        let subdir = dir.appending(path: "folder", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subdir, withIntermediateDirectories: true)
        let dirLink = dir.appending(path: "dir_link.m4a")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: subdir)
        XCTAssertEqual(
            FormatEligibility.preflightLocalFile(at: dirLink),
            .truncatedOrUnreadable(reason: "Path is a directory"))
    }

    func testPreflightDoesNotCacheTransientOpenFailure() throws {
        let dir = try makeTemporaryDirectory()
        let fileURL = try TestAudio.m4a(seconds: 1.0, at: dir.appending(path: "transient.m4a"))
        let path = fileURL.path(percentEncoded: false)

        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path) }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: path)

        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: fileURL) {
            // Expected while unreadable.
        } else {
            XCTFail("Expected unreadable file to fail preflight with .truncatedOrUnreadable")
        }

        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path)
        XCTAssertNil(
            FormatEligibility.preflightLocalFile(at: fileURL),
            "transient open failure must not stay cached once the file becomes readable")
    }

    func testMPEGPreflightScansPast64BytesAndAccountsForID3v24Footer() throws {
        let dir = try makeTemporaryDirectory()

        // Valid MP3 with 256 bytes of leading zero padding before the first MPEG frame sync.
        var paddedMP3 = Data(repeating: 0x00, count: 256)
        paddedMP3.append(contentsOf: [0xFF, 0xFB, 0x90, 0x00])
        paddedMP3.append(Data(repeating: 0x00, count: 128))
        let paddedURL = dir.appending(path: "padded.mp3")
        try paddedMP3.write(to: paddedURL)
        XCTAssertNil(
            FormatEligibility.preflightLocalFile(at: paddedURL),
            "MP3 with >64 bytes of leading padding before frame sync must pass preflight")

        // ID3v2.4 header with footer flag (0x10) and syncsafe tag size = 16:
        // 10-byte header + 16-byte tag body + 10-byte footer = 36 bytes, with 0 audio bytes after footer.
        var truncatedID3v24 = Data([0x49, 0x44, 0x33, 0x04, 0x00, 0x10, 0x00, 0x00, 0x00, 0x10])
        truncatedID3v24.append(Data(repeating: 0x00, count: 16)) // tag body
        truncatedID3v24.append(Data([0x33, 0x44, 0x49, 0x04, 0x00, 0x10, 0x00, 0x00, 0x00, 0x10])) // 10-byte footer
        let truncatedID3URL = dir.appending(path: "id3v24_truncated.mp3")
        try truncatedID3v24.write(to: truncatedID3URL)
        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: truncatedID3URL) {
            // Expected.
        } else {
            XCTFail("ID3v2.4 file with 0 audio bytes after its 10-byte footer must fail preflight")
        }

        // Same ID3v2.4 tag followed by audio frame bytes passes preflight.
        var validID3v24 = truncatedID3v24
        validID3v24.append(contentsOf: [0xFF, 0xFB, 0x90, 0x00])
        let validID3URL = dir.appending(path: "id3v24_valid.mp3")
        try validID3v24.write(to: validID3URL)
        XCTAssertNil(
            FormatEligibility.preflightLocalFile(at: validID3URL),
            "ID3v2.4 file with audio bytes after its 10-byte footer must pass preflight")
    }
}
