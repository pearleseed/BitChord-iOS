import AVFoundation
import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Downloads

final class FlacTaggerTests: XCTestCase {
    func testKeepsTheFramesCarriesOtherBlocksAndSpendsThePadding() throws {
        let streamInfo = (0..<34).map(UInt8.init)
        let seekTable = (0..<18).map { UInt8($0 + 100) }
        let frames = (1...64).map(UInt8.init)
        let original =
            flacMagic + flacBlock(typeStreamInfo, streamInfo) + flacBlock(typeSeekTable, seekTable)
            + flacBlock(typePadding, [UInt8](repeating: 0, count: 200), last: true) + frames
        let cover: [UInt8] = [9, 8, 7, 6, 5]

        let tagged = [UInt8](
            try XCTUnwrap(
                FlacTagger.tag(
                    Data(original), title: "My Title", artist: "My Artist",
                    album: "My Album", lyrics: nil, cover: Data(cover), coverMime: "image/jpeg")))
        let (blocks, framesAt) = flacChain(tagged)
        XCTAssertEqual(blocks.map(\.0), [typeStreamInfo, typeSeekTable, typeVorbisComment, typePicture])
        XCTAssertEqual(blocks[0].1, streamInfo)
        XCTAssertEqual(blocks[1].1, seekTable)
        XCTAssertEqual(Array(tagged[framesAt...]), frames)

        // Little-endian lengths, and no framing bit after the last field.
        let comment = blocks[2].1
        let vendorLength = le32(comment, 0)
        XCTAssertEqual(String(repairingUTF8: comment[4..<(4 + vendorLength)]), "BitChord")
        var byteIndex = 4 + vendorLength
        let count = le32(comment, byteIndex)
        byteIndex += 4
        XCTAssertEqual(count, 3)
        var fields: [String] = []
        for _ in 0..<count {
            let length = le32(comment, byteIndex)
            byteIndex += 4
            fields.append(String(repairingUTF8: comment[byteIndex..<(byteIndex + length)]))
            byteIndex += length
        }
        XCTAssertEqual(fields, ["TITLE=My Title", "ARTIST=My Artist", "ALBUM=My Album"])
        XCTAssertEqual(comment.count, byteIndex)

        // The picture block is big-endian, unlike the one above it.
        let picture = blocks[3].1
        XCTAssertEqual(be32(picture, 0), 3, "front cover")
        let mimeLength = be32(picture, 4)
        XCTAssertEqual(String(repairingUTF8: picture[8..<(8 + mimeLength)]), "image/jpeg")
        var point = 8 + mimeLength
        for _ in 0..<5 {
            XCTAssertEqual(be32(picture, point), 0)
            point += 4
        }
        XCTAssertEqual(be32(picture, point), cover.count)
        XCTAssertEqual(Array(picture[(point + 4)...]), cover)
    }

    func testReplacesAnExistingCommentRatherThanAddingASecond() throws {
        let stale = vorbisComment(vendor: "Somebody Else", fields: ["TITLE=Old Title", "COMMENT=stale"])
        let frames = [UInt8](repeating: 7, count: 16)
        let original =
            flacMagic + flacBlock(typeStreamInfo, [UInt8](repeating: 0, count: 34))
            + flacBlock(typeVorbisComment, stale, last: true) + frames

        let tagged = [UInt8](
            try XCTUnwrap(
                FlacTagger.tag(
                    Data(original), title: "New Title", artist: "New Artist",
                    album: nil, lyrics: nil, cover: nil, coverMime: "image/jpeg")))
        let (blocks, framesAt) = flacChain(tagged)
        XCTAssertEqual(blocks.filter { $0.0 == typeVorbisComment }.count, 1)
        XCTAssertEqual(Array(tagged[framesAt...]), frames)
        XCTAssertNotNil(indexOf(tagged, Array("TITLE=New Title".utf8)))
        XCTAssertNil(indexOf(tagged, Array("Old Title".utf8)))
        XCTAssertNil(indexOf(tagged, Array("stale".utf8)))
    }

    /// The streaming rewrite (header + a copy of the frames) must produce the same file as the
    /// in-memory one: two implementations of one output, pinned together.
    func testHeaderPlusAStreamCopyOfTheFramesIsTheWholeTaggedFile() throws {
        let streamInfo = (0..<34).map(UInt8.init)
        let seekTable = (0..<18).map { UInt8($0 + 100) }
        let frames = (0..<4096).map { UInt8(truncatingIfNeeded: $0 * 31) }
        let original =
            flacMagic + flacBlock(typeStreamInfo, streamInfo) + flacBlock(typeSeekTable, seekTable)
            + flacBlock(typePadding, [UInt8](repeating: 0, count: 200), last: true) + frames
        let cover = Data((0..<512).map { UInt8(truncatingIfNeeded: $0 + 3) })

        let whole = try XCTUnwrap(
            FlacTagger.tag(
                Data(original), title: "T", artist: "A", album: "Alb", lyrics: lrc, cover: cover,
                coverMime: "image/jpeg"))
        let rewrite = try XCTUnwrap(
            FlacTagger.header(
                Data(original), title: "T", artist: "A", album: "Alb", lyrics: lrc, cover: cover,
                coverMime: "image/jpeg"))
        XCTAssertEqual(rewrite.metadata + Data(original[rewrite.audioStart...]), whole)
        XCTAssertEqual(Array(original[rewrite.audioStart...]), frames, "the offset is where the frames begin")
    }

    /// Nil means "leave the file alone"; a prefix cut short of the chain must read as incomplete, not
    /// as a file with no metadata.
    func testHeaderRefusesAChainThatRunsPastTheBytesItWasGiven() {
        let original =
            flacMagic + flacBlock(typeStreamInfo, [UInt8](repeating: 0, count: 34))
            + flacBlock(typeSeekTable, [UInt8](repeating: 0, count: 4_000), last: true)
            + [UInt8](repeating: 7, count: 64)
        XCTAssertNil(
            FlacTagger.header(
                Data(original[0..<100]), title: "T", artist: "A", album: nil, lyrics: nil, cover: nil,
                coverMime: "image/jpeg"))
        XCTAssertNotNil(
            FlacTagger.header(
                Data(original), title: "T", artist: "A", album: nil, lyrics: nil, cover: nil, coverMime: "image/jpeg"))
    }

    func testNoMagicMeansLeaveTheFileAlone() {
        XCTAssertNil(
            FlacTagger.tag(
                Data((0..<64).map(UInt8.init)), title: "Title", artist: "Artist", album: nil, lyrics: nil, cover: nil,
                coverMime: "image/jpeg"))
    }

    func testABlockClaimingMoreBytesThanTheFileHasMeansLeaveItAlone() {
        let original = flacMagic + [UInt8(typeStreamInfo), 0xFF, 0xFF, 0xFF] + [UInt8](repeating: 0, count: 34)
        XCTAssertNil(
            FlacTagger.tag(
                Data(original), title: "Title", artist: "Artist", album: nil, lyrics: nil, cover: nil,
                coverMime: "image/jpeg"))
    }

    func testNothingToWriteMeansLeaveTheFileAlone() {
        let original =
            flacMagic + flacBlock(typeStreamInfo, [UInt8](repeating: 0, count: 34), last: true)
            + [UInt8](repeating: 0, count: 16)
        XCTAssertNil(
            FlacTagger.tag(
                Data(original), title: "   ", artist: "", album: nil, lyrics: nil, cover: nil, coverMime: "image/jpeg"))
    }

    /// Lyrics alone produce a VORBIS_COMMENT, and the field survives its own newlines (it is
    /// length-prefixed, so a truncation at the first line break would be the bug).
    func testMultiLineLyricsAloneGoIntoALyricsField() throws {
        let frames = [UInt8](repeating: 7, count: 16)
        let original = flacMagic + flacBlock(typeStreamInfo, [UInt8](repeating: 0, count: 34), last: true) + frames
        let tagged = [UInt8](
            try XCTUnwrap(
                FlacTagger.tag(
                    Data(original), title: "", artist: "", album: nil, lyrics: lrc, cover: nil, coverMime: "image/jpeg")
            ))
        let (blocks, framesAt) = flacChain(tagged)
        XCTAssertEqual(blocks.map(\.0), [typeStreamInfo, typeVorbisComment])
        XCTAssertEqual(Array(tagged[framesAt...]), frames)
        XCTAssertNotNil(indexOf(tagged, Array("LYRICS=\(lrc)".utf8)))
    }
}

/// The tagged files as AVFoundation reads them — what the player, the lock screen and a Files
/// import see. Also covers EmbeddedArtTest's MP4 `covr` and FLAC `PICTURE` cases for the files the
/// taggers write.
final class TagRoundTripTests: XCTestCase {
    func tag(
        _ url: URL, ext: String, cover: DownloadArtwork?, lyrics: DownloadLyrics?
    ) async throws
        -> EmbeddedTags
    {
        let store = DownloadStore(root: url.deletingLastPathComponent())
        let tagger = MediaTagger(store: store, http: URLProtocolStub().makeSession())
        let track = Song(videoId: "abc", title: "My Title", artist: "My Artist", albumName: "My Album")
        let rewritten = await tagger.embed(file: url, track: track, extension: ext, lyrics: lyrics, artwork: cover)
        XCTAssertTrue(rewritten)
        return await EmbeddedTags.read(from: url)
    }

    func testM4aTitleArtistAlbumArtworkAndLyricsReadBackThroughAVAsset() async throws {
        let dir = try makeTemporaryDirectory()
        let file = try TestAudio.m4a(at: dir.appending(path: "t.m4a"))
        let before = await EmbeddedTags.read(from: file)
        let jpeg = TestImages.image(width: 40, height: 30, type: .jpeg)

        let tags = try await tag(
            file, ext: "m4a", cover: DownloadArtwork(data: jpeg, mime: "image/jpeg"),
            lyrics: DownloadLyrics(plain: lrc, enhanced: "[00:01.20]<00:01.20>first <00:01.60>line"))
        XCTAssertEqual(tags.title, "My Title")
        XCTAssertEqual(tags.artist, "My Artist")
        XCTAssertEqual(tags.album, "My Album")
        XCTAssertEqual(tags.lyrics, lrc)
        XCTAssertEqual(tags.wordLyrics, "[00:01.20]<00:01.20>first <00:01.60>line")
        XCTAssertEqual(tags.artwork, jpeg)
        XCTAssertEqual(tags.artworkMime, "image/jpeg")
        XCTAssertTrue(tags.isPlayable)
        XCTAssertEqual(
            try XCTUnwrap(tags.durationSeconds), try XCTUnwrap(before.durationSeconds), accuracy: 0.01,
            "the samples still play in full after the stco shift")
    }

    func testM4aPngCoverIsDeclaredAsPng() async throws {
        let dir = try makeTemporaryDirectory()
        let file = try TestAudio.m4a(at: dir.appending(path: "t.m4a"))
        let png = TestImages.image(width: 8, height: 8, type: .png)
        let tags = try await tag(file, ext: "m4a", cover: DownloadArtwork(data: png, mime: "image/png"), lyrics: nil)
        XCTAssertEqual(tags.artwork, png)
        XCTAssertEqual(tags.artworkMime, "image/png")
    }

    func testFlacTitleArtistAlbumArtworkAndLyricsReadBackThroughAVAsset() async throws {
        let dir = try makeTemporaryDirectory()
        let file = try TestAudio.flac(at: dir.appending(path: "t.flac"))
        let before = await EmbeddedTags.read(from: file)
        let png = TestImages.image(width: 16, height: 16, type: .png)

        let tags = try await tag(
            file, ext: "flac", cover: DownloadArtwork(data: png, mime: "image/png"),
            lyrics: DownloadLyrics(plain: lrc, enhanced: "<words>"))
        XCTAssertEqual(tags.title, "My Title")
        XCTAssertEqual(tags.artist, "My Artist")
        XCTAssertEqual(tags.album, "My Album")
        XCTAssertEqual(tags.lyrics, lrc)
        XCTAssertEqual(tags.wordLyrics, "<words>")
        XCTAssertEqual(tags.artwork, png)
        XCTAssertEqual(tags.artworkMime, "image/png")
        XCTAssertTrue(tags.isPlayable)
        XCTAssertEqual(try XCTUnwrap(tags.durationSeconds), try XCTUnwrap(before.durationSeconds), accuracy: 0.01)
    }

    /// A file with no cover reads back as none, rather than as some other item's bytes.
    func testFilesWithoutACoverReadBackWithoutOne() async throws {
        let dir = try makeTemporaryDirectory()
        let m4a = try TestAudio.m4a(at: dir.appending(path: "t.m4a"))
        let flac = try TestAudio.flac(at: dir.appending(path: "t.flac"))
        let m4aTags = try await tag(m4a, ext: "m4a", cover: nil, lyrics: nil)
        let flacTags = try await tag(flac, ext: "flac", cover: nil, lyrics: nil)
        XCTAssertNil(m4aTags.artwork)
        XCTAssertNil(flacTags.artwork)
        XCTAssertEqual(m4aTags.title, "My Title")
        XCTAssertEqual(flacTags.title, "My Title")
    }

    /// Re-tagging a tagged file replaces the fields rather than stacking a second set.
    func testTaggingTwiceReplacesRatherThanStacks() async throws {
        let dir = try makeTemporaryDirectory()
        let file = try TestAudio.m4a(at: dir.appending(path: "t.m4a"))
        _ = try await tag(
            file, ext: "m4a",
            cover: DownloadArtwork(data: TestImages.image(width: 4, height: 4, type: .jpeg), mime: "image/jpeg"),
            lyrics: DownloadLyrics(plain: "[00:01.00]old"))
        let tags = try await tag(file, ext: "m4a", cover: nil, lyrics: DownloadLyrics(plain: lrc))
        XCTAssertEqual(tags.lyrics, lrc)
        let bytes = try Data(contentsOf: file)
        XCTAssertNil(bytes.range(of: "[00:01.00]old"))
        XCTAssertNil(tags.artwork, "the second pass wrote no cover, and the old covr is one this rewrite owns")
    }

    func testWavCarriesNoTagsAndIsLeftAlone() async throws {
        let dir = try makeTemporaryDirectory()
        let file = try TestAudio.wav(at: dir.appending(path: "t.wav"))
        let before = try Data(contentsOf: file)
        let tagger = MediaTagger(store: DownloadStore(root: dir), http: URLProtocolStub().makeSession())
        let rewritten = await tagger.embed(
            file: file, track: song("a"), extension: "wav", lyrics: DownloadLyrics(plain: lrc), artwork: nil)
        XCTAssertFalse(rewritten)
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertFalse(MediaTagger.carriesTags("wav"))
        XCTAssertTrue(MediaTagger.carriesTags("m4a"))
        XCTAssertTrue(MediaTagger.carriesTags("FLAC"))
    }
}

/// Cover handling: fetched at 1200 px, scaled to 1000 on the long side, saved as JPEG beside the audio.
final class DownloadArtworkTests: XCTestCase {
    func testLargeCoversAreScaledToTheLongSideAndReencodedAsJpeg() throws {
        let big = TestImages.image(width: 1600, height: 1200, type: .png)
        let jpeg = try XCTUnwrap(MediaTagger.normalizedCover(big))
        XCTAssertEqual(ImageKind.sniff(jpeg), .jpeg)
        XCTAssertEqual(TestImages.size(of: jpeg), CGSize(width: 1000, height: 750))
    }

    func testSmallCoversAreNeverScaledUp() throws {
        let small = TestImages.image(width: 300, height: 300, type: .png)
        let jpeg = try XCTUnwrap(MediaTagger.normalizedCover(small))
        XCTAssertEqual(TestImages.size(of: jpeg), CGSize(width: 300, height: 300))
    }

    func testBytesThatArentAnImageGiveNoCover() {
        XCTAssertNil(MediaTagger.normalizedCover(Data("hello world!".utf8)))
    }

    func testMimeIsSniffedFromTheBytes() {
        XCTAssertEqual(ImageKind.sniff(Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2])), .jpeg)
        XCTAssertEqual(ImageKind.sniff(Data([0x89, 0x50, 0x4E, 0x47, 5, 6])), .png)
        XCTAssertNil(ImageKind.sniff(Data()))
        XCTAssertNil(ImageKind.sniff(Data("hello".utf8)))
    }

    func testCoversAreFetchedAt1200AndSavedAsASidecarSharedByTheAlbum() async throws {
        let dir = try makeTemporaryDirectory()
        let stub = URLProtocolStub()
        stub.register(host: "lh3.googleusercontent.com") { request in
            XCTAssertTrue(request.url!.absoluteString.contains("w1200-h1200"))
            return .data(
                TestImages.image(width: 1200, height: 1200, type: .jpeg), headers: ["Content-Type": "image/jpeg"])
        }
        let store = DownloadStore(root: dir)
        let tagger = MediaTagger(store: store, http: stub.makeSession())
        let cover = "https://lh3.googleusercontent.com/abc=w120-h120-l90-rj"
        let first = try await unwrapAsync(await tagger.artwork(for: song("a", thumbnail: cover)))
        XCTAssertEqual(TestImages.size(of: first.data), CGSize(width: 1000, height: 1000))
        let path = try XCTUnwrap(tagger.persistArtwork(sourceUrl: cover, artwork: first))
        XCTAssertTrue(store.exists(relativePath: path))

        // The next track off the same album reads the sidecar instead of the network.
        _ = try await unwrapAsync(await tagger.artwork(for: song("b", thumbnail: cover)))
        XCTAssertEqual(stub.requests.count, 1)
        let none = await tagger.artwork(for: song("c"))
        XCTAssertNil(none, "no URL, no cover")
    }
}

func unwrapAsync<T>(
    _ value: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line
) async throws -> T {
    let resolved = try await value()
    return try XCTUnwrap(resolved, file: file, line: line)
}
