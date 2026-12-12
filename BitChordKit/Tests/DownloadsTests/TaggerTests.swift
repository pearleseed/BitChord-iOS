import AVFoundation
import BitChordCore
import BitChordTestSupport
import XCTest

@testable import Downloads

// Ports MediaTaggerTest (the MP4 and FLAC halves; WebM isn't saved on iOS) at the byte level, then
// checks the same output the way the app and every other player will actually read it: AVAsset.

/// Stand-in LRC in the shape the lyrics writer emits: two stamped lines and the newline between.
let lrc = "[00:01.20]first line here\n[00:04.50]second line here"

private func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
    let size = 8 + payload.count
    return [UInt8(size >> 24 & 0xFF), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)]
        + Array(type.data(using: .isoLatin1)!) + payload
}

private func u32(_ value: Int) -> [UInt8] {
    [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
}

func be32(_ bytes: [UInt8], _ offset: Int) -> Int {
    Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
}

func le32(_ bytes: [UInt8], _ offset: Int) -> Int {
    Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
}

func indexOf(_ haystack: [UInt8], _ needle: [UInt8]) -> Int? {
    guard needle.count <= haystack.count else { return nil }
    for index in 0...(haystack.count - needle.count) where Array(haystack[index..<(index + needle.count)]) == needle {
        return index
    }
    return nil
}

/// `ftyp` + `moov(trak/mdia/minf/stbl/stco)` + `mdat`, with `stco`'s one entry pointing at `mdat`'s
/// payload.
private func fakeMp4(mdatPayload: [UInt8], withUdta: [UInt8]? = nil) -> (bytes: [UInt8], mdatPayloadOffset: Int) {
    let ftyp = box("ftyp", [UInt8](repeating: 0, count: 8))
    func moov(stcoOffset: Int) -> [UInt8] {
        let stco = box("stco", [0, 0, 0, 0] + u32(1) + u32(stcoOffset))
        let trak = box("trak", box("mdia", box("minf", box("stbl", stco))))
        return box("moov", trak + (withUdta ?? []))
    }
    // moov's length doesn't depend on the offset value, so a placeholder pass finds where mdat's
    // payload will start.
    let placeholder = moov(stcoOffset: 0)
    let payloadOffset = ftyp.count + placeholder.count + 8
    return (ftyp + moov(stcoOffset: payloadOffset) + box("mdat", mdatPayload), payloadOffset)
}

final class Mp4TaggerTests: XCTestCase {
    func testTaggingPreservesMdatBytesAndRepointsStcoAtTheirNewOffset() throws {
        let payload = (1...24).map(UInt8.init)
        let (original, payloadOffset) = fakeMp4(mdatPayload: payload)
        let cover: [UInt8] = [9, 8, 7, 6, 5]

        let tagged = try XCTUnwrap(
            Mp4Tagger.tag(
                Data(original), title: "My Title", artist: "My Artist", album: "My Album",
                lyrics: nil, cover: Data(cover), coverIsPng: false))
        let bytes = [UInt8](tagged)
        let delta = bytes.count - original.count
        XCTAssertGreaterThan(delta, 0, "tagging should grow the file")

        let newOffset = payloadOffset + delta
        XCTAssertEqual(Array(bytes[newOffset..<(newOffset + payload.count)]), payload)
        let stco = try XCTUnwrap(indexOf(bytes, Array("stco".utf8)))
        XCTAssertEqual(be32(bytes, stco + 4 + 4 + 4), newOffset, "past type, version/flags and entry_count")

        XCTAssertNotNil(indexOf(bytes, Array("My Title".utf8)))
        XCTAssertNotNil(indexOf(bytes, Array("My Artist".utf8)))
        XCTAssertNotNil(indexOf(bytes, Array("My Album".utf8)))
        XCTAssertNotNil(indexOf(bytes, cover))
    }

    /// `moov` after `mdat` (a file written without the faststart pass, EmbeddedArtTest's "moov at
    /// end"): the samples sit before the splice, so no offset moves, and the cover is written.
    func testMoovAfterMdatLeavesTheSampleOffsetsAlone() throws {
        let ftyp = box("ftyp", [UInt8](repeating: 0, count: 8))
        let payload = [UInt8](repeating: 0xAB, count: 100)
        let payloadOffset = ftyp.count + 8
        let stco = box("stco", [0, 0, 0, 0] + u32(1) + u32(payloadOffset))
        let file = ftyp + box("mdat", payload) + box("moov", box("trak", box("mdia", box("minf", box("stbl", stco)))))
        let tagged = [UInt8](
            try XCTUnwrap(
                Mp4Tagger.tag(
                    Data(file), title: "T", artist: "A", album: nil, lyrics: nil,
                    cover: Data([0xFF, 0xD8, 0xFF, 0xE0]), coverIsPng: false)))
        XCTAssertEqual(Array(tagged[payloadOffset..<(payloadOffset + payload.count)]), payload)
        let stcoType = try XCTUnwrap(indexOf(tagged, Array("stco".utf8)))
        XCTAssertEqual(be32(tagged, stcoType + 12), payloadOffset)
        XCTAssertNotNil(indexOf(tagged, Array("covr".utf8)))
    }

    func testNoMoovMeansLeaveTheFileAlone() {
        let bytes = box("ftyp", [UInt8](repeating: 0, count: 8)) + box("mdat", [UInt8](repeating: 0, count: 16))
        XCTAssertNil(
            Mp4Tagger.tag(
                Data(bytes), title: "Title", artist: "Artist", album: nil, lyrics: nil, cover: nil, coverIsPng: false))
    }

    func testNothingWorthWritingMeansLeaveTheFileAlone() {
        let (original, _) = fakeMp4(mdatPayload: [0, 0, 0, 0])
        XCTAssertNil(
            Mp4Tagger.tag(
                Data(original), title: "", artist: "  ", album: nil, lyrics: nil, cover: nil, coverIsPng: false))
    }

    /// Lyrics on their own have to be enough to trigger a rewrite, or a track with lyrics and nothing
    /// else would silently never get the field.
    func testLyricsAloneGoIntoALyrAtom() throws {
        let (original, _) = fakeMp4(mdatPayload: [0, 0, 0, 0])
        let tagged = try XCTUnwrap(
            Mp4Tagger.tag(Data(original), title: "", artist: "", album: nil, lyrics: lrc, cover: nil, coverIsPng: false)
        )
        let bytes = [UInt8](tagged)
        // ISO-8859-1, because the atom name leads with the 0xA9 byte ASCII can't encode.
        XCTAssertNotNil(indexOf(bytes, Array("\u{A9}lyr".data(using: .isoLatin1)!)))
        XCTAssertNotNil(indexOf(bytes, Array(lrc.utf8)))
    }

    /// iOS-specific: an existing `udta` is merged, not joined by a second one (AVFoundation reads
    /// only the first), and its items this rewrite doesn't own — the gapless `iTunSMPB` — survive.
    func testAnExistingUdtaIsMergedAndItsOtherItemsKept() throws {
        let smpb = box(
            "----",
            box("mean", [0, 0, 0, 0] + Array("com.apple.iTunes".utf8))
                + box("name", [0, 0, 0, 0] + Array("iTunSMPB".utf8))
                + box("data", u32(1) + u32(0) + Array(" 00000000 00000840".utf8)))
        let oldTitle = box("\u{A9}nam", box("data", u32(1) + u32(0) + Array("Old Title".utf8)))
        var hdlr = [UInt8](repeating: 0, count: 25)
        hdlr.replaceSubrange(8..<12, with: Array("mdir".utf8))
        let udta = box("udta", box("meta", [0, 0, 0, 0] + box("hdlr", hdlr) + box("ilst", oldTitle + smpb)))
        let payload = (1...32).map(UInt8.init)
        let (original, payloadOffset) = fakeMp4(mdatPayload: payload, withUdta: udta)

        let tagged = try XCTUnwrap(
            Mp4Tagger.tag(
                Data(original), title: "New Title", artist: "A", album: nil,
                lyrics: nil, cover: nil, coverIsPng: false, wordLyrics: "<00:01.00>w"))
        let bytes = [UInt8](tagged)
        let moov = try XCTUnwrap(Mp4Tagger.parseBoxes(bytes, 0, bytes.count).first { $0.type == "moov" })
        let children = Mp4Tagger.parseBoxes(bytes, moov.contentOffset, moov.end)
        XCTAssertEqual(children.filter { $0.type == "udta" }.count, 1)
        XCTAssertNil(indexOf(bytes, Array("Old Title".utf8)))
        XCTAssertNotNil(indexOf(bytes, Array("New Title".utf8)))
        XCTAssertNotNil(indexOf(bytes, Array("iTunSMPB".utf8)))
        XCTAssertNotNil(indexOf(bytes, Array(wordLyricsField.utf8)))

        let delta = bytes.count - original.count
        XCTAssertEqual(Array(bytes[(payloadOffset + delta)..<(payloadOffset + delta + payload.count)]), payload)
        let stco = try XCTUnwrap(indexOf(bytes, Array("stco".utf8)))
        XCTAssertEqual(be32(bytes, stco + 12), payloadOffset + delta)
    }

    /// A fragmented file (YouTube's adaptive audio, a flattened package) with an explicit tfhd
    /// base-data-offset: that absolute offset moves with the splice too.
    func testFragmentBaseOffsetsMoveWithTheSplice() throws {
        let (header, _) = fakeMp4(mdatPayload: [])
        let moofStart = header.count - 8 // the empty mdat is dropped below
        let head = Array(header[0..<moofStart])
        let target = moofStart + 200
        // tfhd: version/flags with base-data-offset-present, track_ID, 64-bit base offset.
        let tfhd = box("tfhd", [0, 0, 0, 1] + u32(1) + u32(0) + u32(target))
        let moof = box("moof", box("traf", tfhd))
        let file = head + moof + box("mdat", [UInt8](repeating: 7, count: 300))

        let tagged = try XCTUnwrap(
            Mp4Tagger.tag(Data(file), title: "T", artist: "A", album: nil, lyrics: nil, cover: nil, coverIsPng: false))
        let bytes = [UInt8](tagged)
        let delta = bytes.count - file.count
        let tfhdAt = try XCTUnwrap(indexOf(bytes, Array("tfhd".utf8)))
        XCTAssertEqual(be32(bytes, tfhdAt + 4 + 4 + 4 + 4), target + delta)
    }
}

let typeStreamInfo = 0
let typePadding = 1
let typeSeekTable = 3
let typeVorbisComment = 4
let typePicture = 6
let flacMagic = Array("fLaC".utf8)

func flacBlock(_ type: Int, _ payload: [UInt8], last: Bool = false) -> [UInt8] {
    [
        UInt8(type | (last ? 0x80 : 0)), UInt8(payload.count >> 16 & 0xFF), UInt8(payload.count >> 8 & 0xFF),
        UInt8(payload.count & 0xFF)
    ] + payload
}

private func le(_ value: Int) -> [UInt8] {
    [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 24 & 0xFF)]
}

func vorbisComment(vendor: String, fields: [String]) -> [UInt8] {
    var out = le(vendor.utf8.count) + Array(vendor.utf8) + le(fields.count)
    for field in fields { out += le(field.utf8.count) + Array(field.utf8) }
    return out
}

/// The metadata chain as (type, payload), and where the audio frames begin. Walks to the last-block
/// flag rather than a known count: a flag left set on a block that is no longer last stops the walk
/// early, which is exactly the bug worth catching.
func flacChain(_ bytes: [UInt8]) -> (blocks: [(Int, [UInt8])], framesAt: Int) {
    XCTAssertEqual(Array(bytes[0..<4]), flacMagic)
    var blocks: [(Int, [UInt8])] = []
    var offset = 4
    while true {
        let flags = Int(bytes[offset])
        let length = Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
        blocks.append((flags & 0x7F, Array(bytes[(offset + 4)..<(offset + 4 + length)])))
        offset += 4 + length
        if flags & 0x80 != 0 { return (blocks, offset) }
    }
}
