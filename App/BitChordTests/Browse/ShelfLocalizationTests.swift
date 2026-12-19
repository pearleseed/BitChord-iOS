import XCTest

@testable import BitChord

/// HomeScreen.kt's shelf-title, strapline and card-subtitle translations (part of "Home feed").
final class ShelfLocalizationTests: XCTestCase {
    func testKnownShelfTitlesUseTheAppsStringsInAnyOfYouTubesLanguages() {
        XCTAssertEqual(ShelfLocalization.title("Quick picks"), tr(.shelfQuickPicks))
        XCTAssertEqual(ShelfLocalization.title("  listen again "), tr(.shelfListenAgain))
        XCTAssertEqual(ShelfLocalization.title("Nghe lại"), tr(.shelfListenAgain))
        XCTAssertEqual(ShelfLocalization.title("チャート"), tr(.shelfCharts))
        XCTAssertEqual(ShelfLocalization.title("Recently played"), tr(.shelfRecents))
        XCTAssertEqual(ShelfLocalization.title("Similar to Daft Punk"), tr(.shelfSimilarTo("Daft Punk")))
        XCTAssertEqual(ShelfLocalization.title("Shorts for you"), tr(.shelfShorts))
        XCTAssertEqual(
            ShelfLocalization.title("India’s biggest hits"), "India’s biggest hits", "unknown titles pass through")
    }

    func testStraplines() {
        XCTAssertEqual(ShelfLocalization.subtitle("TOP TUNES RIGHT NOW"), tr(.shelfTopTunesRightNow))
        XCTAssertEqual(ShelfLocalization.subtitle("YouTube Charts"), tr(.shelfYoutubeCharts))
        XCTAssertEqual(ShelfLocalization.subtitle("MUSIC THAT'S HOT"), "MUSIC THAT'S HOT")
    }

    func testCardSubtitlesTranslateTypeWordsAndTallies() {
        XCTAssertEqual(ShelfLocalization.cardSubtitle("Song • Daft Punk"), "\(tr(.shelfSongItem)) • Daft Punk")
        XCTAssertEqual(ShelfLocalization.cardSubtitle("Single • IU"), "\(tr(.shelfSingle)) • IU")
        XCTAssertEqual(
            ShelfLocalization.cardSubtitle("Daft Punk • 1.2M plays"), "Daft Punk • \(tr(.cardPlaysFormat("1.2M")))")
        XCTAssertEqual(
            ShelfLocalization.cardSubtitle("Playlist • 35 songs"), "\(tr(.playlist)) • \(tr(.cardSongsFormat("35")))")
        XCTAssertEqual(
            ShelfLocalization.cardSubtitle("Artist • many views"), "Artist • many views", "no number, no rewrite")
        XCTAssertEqual(ShelfLocalization.cardSubtitle(""), "")
    }

    /// Browse.xcstrings ships all 16 locales; an unsupported override falls back cleanly to English.
    func testBrowseOwnStringsFallBackToEnglishUnderALanguageOverride() {
        let saved = LanguageBundle.override
        defer { LanguageBundle.override = saved }

        LanguageBundle.override = "fr"
        XCTAssertEqual(BrowseStrings.filterLabel(.all), "Tout")
        XCTAssertEqual(BrowseStrings.filterLabel(.videos), "Vidéos")
        XCTAssertEqual(BrowseStrings.topResult, "Meilleur résultat")
        XCTAssertEqual(BrowseStrings.sectionMore, "Plus")

        LanguageBundle.override = "he"
        XCTAssertEqual(BrowseStrings.filterLabel(.all), "הכול")
        XCTAssertEqual(BrowseStrings.filterLabel(.videos), "סרטונים")
        XCTAssertEqual(BrowseStrings.topResult, "התוצאה המובילה")
        XCTAssertEqual(BrowseStrings.sectionMore, "עוד")

        for language in ["en", "xx"] {
            LanguageBundle.override = language
            XCTAssertEqual(BrowseStrings.filterLabel(.all), "All", language)
            XCTAssertEqual(BrowseStrings.filterLabel(.videos), "Videos", language)
            XCTAssertEqual(BrowseStrings.topResult, "Top result", language)
            XCTAssertEqual(BrowseStrings.sectionMore, "More", language)
        }
    }
}
