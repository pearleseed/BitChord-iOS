import BitChordCore
import BitChordTestSupport
import Foundation
import Testing

@testable import Downloads

@Suite("Format Eligibility")
struct FormatEligibilityTests {
    private func fixtureURL(_ name: String, in directory: URL) throws -> URL {
        let data = try FixtureLoader(bundle: .module).data(name)
        let url = directory.appending(path: name)
        try data.write(to: url)
        return url
    }

    @Test(arguments: [
        (true, false, true, false),
        (true, true, true, true),
        (false, true, true, false),
        (true, true, false, false),
        (false, false, false, false)
    ])
    func supportedRequiresDecodeSeekAndTags(
        decodes: Bool,
        seeks: Bool,
        readsTags: Bool,
        expected: Bool
    ) {
        #expect(
            FormatEligibility.supported(decodes: decodes, seeks: seeks, readsTags: readsTags) == expected
        )
    }

    /// Control check: proves the empirical probe detects decode, seek, and tags on natively
    /// supported containers (tagged M4A and FLAC) so negative results on DSF/DFF/WebM are real.
    @Test
    func probeControlPassesForTaggedM4aAndFlac() async throws {
        let dir = try TemporaryDirectory(prefix: "FormatEligibilityControl")
        defer { dir.remove() }

        let m4aURL = try TestAudio.m4a(seconds: 1.5, at: dir.url.appending(path: "control.m4a"))
        let taggedM4a = try #require(
            Mp4Tagger.tag(
                try Data(contentsOf: m4aURL), title: "Control M4A", artist: "BitChord", album: "Probe",
                lyrics: nil, cover: nil, coverIsPng: false
            )
        )
        try taggedM4a.write(to: m4aURL)

        let m4aProbe = await FormatEligibility.probe(url: m4aURL)
        #expect(m4aProbe.decodes && m4aProbe.seeks && m4aProbe.readsTags)
        #expect(m4aProbe.tags.title == "Control M4A" && m4aProbe.isSupported)
        #expect(FormatEligibility.preflightLocalFile(at: m4aURL) == nil)
        #expect(await FormatEligibility.validateLocalFile(at: m4aURL) == nil)

        let flacURL = try TestAudio.flac(seconds: 1.5, at: dir.url.appending(path: "control.flac"))
        let taggedFlac = try #require(
            FlacTagger.tag(
                try Data(contentsOf: flacURL), title: "Control FLAC", artist: "BitChord", album: "Probe",
                lyrics: nil, cover: nil, coverMime: "image/jpeg"
            )
        )
        try taggedFlac.write(to: flacURL)

        let flacProbe = await FormatEligibility.probe(url: flacURL)
        #expect(flacProbe.decodes && flacProbe.seeks && flacProbe.readsTags)
        #expect(flacProbe.tags.title == "Control FLAC" && flacProbe.isSupported)
        #expect(FormatEligibility.preflightLocalFile(at: flacURL) == nil)
        #expect(await FormatEligibility.validateLocalFile(at: flacURL) == nil)
    }

    @Test(arguments: [
        ("sample.dsf", "dsf"),
        ("sample.dff", "dff"),
        ("sample.webm", "webmOpus")
    ])
    func empiricalProbeOfUnsupportedFixtureMatchesInventory(fixture: String, formatKey: String) async throws {
        let dir = try TemporaryDirectory(prefix: "FormatEligibilityProbe")
        defer { dir.remove() }

        let targetFormat: FormatEligibility.AdditionalFormat =
            switch formatKey {
            case "dsf": .dsf
            case "dff": .dff
            default: .webmOpus
            }

        let url = try fixtureURL(fixture, in: dir.url)
        let result = await FormatEligibility.probe(url: url)
        let inventory = try #require(
            FormatEligibility.evaluatedInventory.first { $0.format == targetFormat }
        )

        #expect(result.decodes == inventory.decodes)
        #expect(result.seeks == inventory.seeks)
        #expect(result.readsTags == inventory.readsTags)
        #expect(!result.isSupported)

        let preflight = FormatEligibility.preflightLocalFile(at: url)
        if case .unsupportedFormat = preflight {
            // Expected.
        } else {
            Issue.record("Expected .unsupportedFormat for \(fixture), got \(String(describing: preflight))")
        }
    }

    @Test(arguments: [
        "sample_truncated.dsf",
        "sample_truncated.dff",
        "sample_truncated.webm",
        "sample_truncated.m4a"
    ])
    func truncatedFixtureIsRejectedCleanly(fixture: String) async throws {
        let dir = try TemporaryDirectory(prefix: "FormatEligibilityTruncatedFixture")
        defer { dir.remove() }

        let url = try fixtureURL(fixture, in: dir.url)
        let probe = await FormatEligibility.probe(url: url)
        #expect(!probe.decodes && !probe.seeks && !probe.isSupported)
        #expect(FormatEligibility.preflightLocalFile(at: url) != nil)
        #expect(await FormatEligibility.validateLocalFile(at: url) != nil)
    }

    @Test
    func truncatedWAVAndFLACAreRejectedCleanly() async throws {
        let dir = try TemporaryDirectory(prefix: "FormatEligibilityTruncatedLossless")
        defer { dir.remove() }

        let fullWav = try TestAudio.wav(seconds: 2.0, at: dir.url.appending(path: "full.wav"))
        let truncatedWav = dir.url.appending(path: "truncated.wav")
        try Data(try Data(contentsOf: fullWav).prefix(512)).write(to: truncatedWav)
        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: truncatedWav) {
            // Expected.
        } else {
            Issue.record("Truncated WAV must fail preflight with .truncatedOrUnreadable")
        }

        let fullFlac = try TestAudio.flac(seconds: 2.0, at: dir.url.appending(path: "full.flac"))
        let truncatedFlac = dir.url.appending(path: "truncated.flac")
        try Data(try Data(contentsOf: fullFlac).prefix(48)).write(to: truncatedFlac)
        if case .truncatedOrUnreadable = FormatEligibility.preflightLocalFile(at: truncatedFlac) {
            // Expected.
        } else {
            Issue.record("Truncated FLAC must fail preflight with .truncatedOrUnreadable")
        }
        #expect(await FormatEligibility.validateLocalFile(at: truncatedFlac) != nil)
    }

    struct ConversionLabelCase: Sendable {
        let codec: String
        let convertedToPCM: Bool
        let expected: String?
    }

    @Test(arguments: [
        ConversionLabelCase(codec: "dsf", convertedToPCM: true, expected: "DSD → PCM"),
        ConversionLabelCase(codec: "dff", convertedToPCM: true, expected: "DSD → PCM"),
        ConversionLabelCase(codec: "dsd64", convertedToPCM: true, expected: "DSD → PCM"),
        ConversionLabelCase(codec: "opus", convertedToPCM: true, expected: "Opus → PCM"),
        ConversionLabelCase(codec: "webm", convertedToPCM: true, expected: "Opus → PCM"),
        ConversionLabelCase(codec: "flac", convertedToPCM: false, expected: nil),
        ConversionLabelCase(codec: "dsf", convertedToPCM: false, expected: nil)
    ])
    func conversionLabelIsAccurate(_ testCase: ConversionLabelCase) {
        #expect(
            FormatEligibility.conversionLabel(forCodec: testCase.codec, convertedToPCM: testCase.convertedToPCM)
                == testCase.expected
        )
    }

    @Test
    func inventoryDSDEntriesNeverMislabelAsNative() {
        for entry in FormatEligibility.evaluatedInventory where entry.format == .dsf || entry.format == .dff {
            #expect(entry.conversionLabel == "DSD → PCM")
            #expect(!entry.isSupported)
        }
    }

    @Test(arguments: ["dsf", "dff", "webm", "weba", "opus", "ogg"])
    func importAndTaggerFiltersStayClosedToUnsupportedFormat(ext: String) {
        #expect(!LocalMediaFilter.musicExtensions.contains(ext))
        #expect(!LocalMediaFilter.playableExtensions.contains(ext))
        #expect(!MediaTagger.taggable.contains(ext))
        #expect(!MediaTagger.carriesTags(ext))
    }

    @Test
    func disguisedUnsupportedContainerIsRejectedEvenWithPlayableExtension() throws {
        let dir = try TemporaryDirectory(prefix: "FormatEligibilityDisguised")
        defer { dir.remove() }

        let disguisedDsf = dir.url.appending(path: "disguised.flac")
        try FixtureLoader(bundle: .module).data("sample.dsf").write(to: disguisedDsf)
        let disguisedWebm = dir.url.appending(path: "disguised.m4a")
        try FixtureLoader(bundle: .module).data("sample.webm").write(to: disguisedWebm)

        if case .unsupportedFormat = FormatEligibility.preflightLocalFile(at: disguisedDsf) {
            // Expected.
        } else {
            Issue.record("Disguised DSF must be rejected by magic-byte preflight")
        }
        if case .unsupportedFormat = FormatEligibility.preflightLocalFile(at: disguisedWebm) {
            // Expected.
        } else {
            Issue.record("Disguised WebM must be rejected by magic-byte preflight")
        }
    }

    @Test
    @MainActor
    func localMusicImporterRejectsUnsupportedAndTruncatedFiles() async throws {
        let dir = try TemporaryDirectory(prefix: "FormatEligibilityImporter")
        defer { dir.remove() }

        let dsf = try fixtureURL("sample.dsf", in: dir.url)
        let dff = try fixtureURL("sample.dff", in: dir.url)
        let webm = try fixtureURL("sample.webm", in: dir.url)
        let truncatedM4a = try fixtureURL("sample_truncated.m4a", in: dir.url)

        let fullWav = try TestAudio.wav(seconds: 2.0, at: dir.url.appending(path: "full.wav"))
        let truncatedWav = dir.url.appending(path: "truncated.wav")
        try Data(try Data(contentsOf: fullWav).prefix(512)).write(to: truncatedWav)

        let library = DownloadLibrary(store: DownloadStore(root: dir.url.appending(path: "store")))
        let importer = LocalMusicImporter(library: library, filterNonMusicAudio: false)

        let result = await importer.importItems(at: [dsf, dff, webm, truncatedM4a, truncatedWav])
        #expect(result.imported.isEmpty)
        #expect(result.skipped.count == 5)
        #expect(library.songs().isEmpty)
    }
}
