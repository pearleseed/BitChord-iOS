import BitChordCore
import Lyrics
import XCTest

@testable import BitChord

extension LyricsShareTests {

    // MARK: The card

    /// The two numbers the brief names, so a change to the geometry has to say so here.
    func testTheCardIsNineBySixteenRoomAndOnlyAsTallAsItsContent() {
        XCTAssertEqual(LyricsShareCardLayout.cardHeight(contentHeight: 500, story: false), 966)
        XCTAssertEqual(LyricsShareCardLayout.cardHeight(contentHeight: 500, story: true), 1920)
        XCTAssertEqual(LyricsShareCardLayout.cardHeight(contentHeight: 1_500, story: false), 1966)
        XCTAssertEqual(
            LyricsShareCardLayout.cardHeight(contentHeight: 1_500, story: true), 1966,
            "a passage past the frame lengthens the card rather than shrinking the type")
    }

    func testTheStripIsOnlyAsTallAsItsLinesAndAStoryFillsNineBySixteen() {
        let content: CGFloat = 300
        let strip = LyricsShareCardLayout.cardHeight(contentHeight: content, story: false)
        XCTAssertEqual(
            strip, LyricsShareCardLayout.bodyTop(contentHeight: content, story: false) + content + 276,
            "header, air, the words, then the footer")

        let taller = LyricsShareCardLayout.cardHeight(contentHeight: content + 100, story: false)
        XCTAssertEqual(taller, strip + 100, "a longer passage makes a taller card, not smaller type")

        XCTAssertEqual(LyricsShareCardLayout.cardHeight(contentHeight: content, story: true), 1920)
        XCTAssertEqual(
            LyricsShareCardLayout.cardHeight(contentHeight: 1_500, story: true),
            LyricsShareCardLayout.cardHeight(contentHeight: 1_500, story: false),
            "past nine by sixteen the frame gives rather than the type shrinking")
    }

    func testAStoryCentresThePassageInTheRoomAboveTheFooter() {
        let content: CGFloat = 200
        let top = LyricsShareCardLayout.bodyTop(contentHeight: content, story: true) - LyricsShareCardLayout.bodyStart
        XCTAssertEqual(
            top, LyricsShareCardLayout.bodyRoom - content - top, accuracy: 0.001,
            "the air above the words matches the air below them")
        XCTAssertEqual(
            LyricsShareCardLayout.bodyTop(contentHeight: content, story: false), LyricsShareCardLayout.bodyStart,
            "a strip starts straight under the mark")
    }

    func testLongLinesWrapInsideTheCardAndScriptsWithoutSpacesStillBreak() {
        let font = ReplayPoster.heading(96)
        let tracking = LyricsShareCardLayout.tracking
        let width = LyricsShareCardLayout.contentWidth

        let long = "A much longer line that keeps on going until it wraps onto another row of the card"
        let rows = LyricsShareCard.wrapped(long, font: font, tracking: tracking, width: width)
        XCTAssertGreaterThan(rows.count, 1)
        XCTAssertEqual(
            rows.joined(separator: " ").split(separator: " "), long.split(separator: " "),
            "wrapping keeps every word, in order")
        for row in rows {
            XCTAssertLessThanOrEqual(ReplayPoster.measure(row, font: font, tracking: tracking), width)
        }

        let japanese = String(repeating: "静かな港に灯りがともる頃に", count: 4)
        let broken = LyricsShareCard.wrapped(japanese, font: font, tracking: tracking, width: width)
        XCTAssertGreaterThan(broken.count, 1, "a script with no spaces still gets several rows")
        XCTAssertEqual(broken.joined(), japanese)

        XCTAssertEqual(LyricsShareCard.wrapped("   ", font: font, tracking: tracking, width: width), [""])
    }

    func testTheCardIsTenEightyWideAndOnlyAsTallAsItsLines() async {
        let request = LyricsShareRequest(
            song: song, artworkUrl: nil,
            lines: [LyricsShareLine(text: "One short line", subText: nil)])
        let strip = await LyricsShareCard.render(request: request, story: false, loader: { _ in nil })
        XCTAssertEqual(strip.size.width, 1080)
        XCTAssertEqual(strip.scale, 1)
        XCTAssertLessThan(strip.size.height, 1920)
        XCTAssertGreaterThan(strip.size.height, 466, "the card always holds its header and footer")

        let story = await LyricsShareCard.render(request: request, story: true, loader: { _ in nil })
        XCTAssertEqual(story.size, CGSize(width: 1080, height: 1920))
    }

    func testTheCardAsksForTheSleeveOnce() async {
        final class Counter: @unchecked Sendable { var asked: [String] = [] }
        let counter = Counter()
        let request = LyricsShareRequest(
            song: song, artworkUrl: song.thumbnailUrl,
            lines: [LyricsShareLine(text: "One line", subText: nil)])
        _ = await LyricsShareCard.render(
            request: request, story: false,
            loader: { url in
                counter.asked.append(url)
                return nil
            })
        XCTAssertEqual(counter.asked, [song.thumbnailUrl])
    }
}
