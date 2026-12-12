import BitChordCore
import XCTest

@testable import InnerTube

/// Ports SearchPagingTest.kt: credits, promoted cards, paging and the library/playlist helpers that
/// share its row parsing.
final class SearchParsingTests: XCTestCase {

}

extension SearchParsingTests {

    func testSearchSongKeepsArtistsThatHaveNoBrowseLink() {
        let response = json(
            #"""
            {
              "contents": [{
                "musicResponsiveListItemRenderer": {
                  "playlistItemData": { "videoId": "pull-me-closer" },
                  "flexColumns": [
                    { "musicResponsiveListItemFlexColumnRenderer": {
                      "text": { "runs": [{ "text": "Pull Me Closer (feat. JDP)" }] }
                    } },
                    { "musicResponsiveListItemFlexColumnRenderer": {
                      "text": { "runs": [
                        { "text": "Song" }, { "text": " • " },
                        { "text": "BBYX", "navigationEndpoint": { "browseEndpoint": {
                          "browseId": "UC_BBYX", "browseEndpointContextSupportedConfigs": {
                            "browseEndpointContextMusicConfig": { "pageType": "MUSIC_PAGE_TYPE_ARTIST" }
                          }
                        } } },
                        { "text": ", " },
                        { "text": "Kenny Can't Dance", "navigationEndpoint": { "browseEndpoint": {
                          "browseId": "UC_KENNY", "browseEndpointContextSupportedConfigs": {
                            "browseEndpointContextMusicConfig": { "pageType": "MUSIC_PAGE_TYPE_ARTIST" }
                          }
                        } } },
                        { "text": ", " }, { "text": "Carla Frigo" },
                        { "text": " & " }, { "text": "Vinny Vibe" },
                        { "text": " • " }, { "text": "3:03" }
                      ] }
                    } }
                  ]
                }
              }]
            }
            """#)

        let songs = InnerTubeParser.parseSearchSongs(response)
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs.first?.artist, "BBYX, Kenny Can't Dance, Carla Frigo, Vinny Vibe")
        XCTAssertEqual(songs.first?.artistId, "UC_BBYX")
        XCTAssertEqual(songs.first?.durationText, "3:03")
    }

    func testPromotedSongKeepsEveryArtistInAPartiallyLinkedCredit() {
        let response = json(
            #"""
            {
              "contents": [{ "musicCardShelfRenderer": {
                "title": { "runs": [{ "text": "Pull Me Closer (feat. JDP)" }] },
                "subtitle": { "runs": [
                  { "text": "Song" }, { "text": " • " },
                  { "text": "BBYX", "navigationEndpoint": { "browseEndpoint": {
                    "browseId": "UC_BBYX", "browseEndpointContextSupportedConfigs": {
                      "browseEndpointContextMusicConfig": { "pageType": "MUSIC_PAGE_TYPE_ARTIST" }
                    }
                  } } },
                  { "text": ", " }, { "text": "Kenny Can't Dance" },
                  { "text": ", " }, { "text": "Carla Frigo" },
                  { "text": " & " }, { "text": "Vinny Vibe" },
                  { "text": " • " }, { "text": "3:03" }
                ] },
                "onTap": { "watchEndpoint": { "videoId": "pull-me-closer" } }
              } }]
            }
            """#)

        let tops = InnerTubeParser.parseSearchPage(response).rows.compactMap(\.topSong)
        XCTAssertEqual(tops.count, 1)
        XCTAssertEqual(tops.first?.artist, "BBYX, Kenny Can't Dance, Carla Frigo, Vinny Vibe")
    }

    func testShelfSubtitleConversionPreservesTheCompleteArtistSegment() {
        XCTAssertEqual(
            InnerTubeParser.artistFromSubtitle("Song • BBYX, Kenny Can't Dance, Carla Frigo & Vinny Vibe • 3:03"),
            "BBYX, Kenny Can't Dance, Carla Frigo & Vinny Vibe"
        )
        // Nothing but labels and counts: the whole line is kept rather than an empty credit.
        XCTAssertEqual(InnerTubeParser.artistFromSubtitle("Single • 1.2M plays"), "Single • 1.2M plays")
        // A name that merely starts with a number is a name.
        XCTAssertEqual(InnerTubeParser.artistFromSubtitle("Song • 21 Savage • 3:30"), "21 Savage")
    }

    func testAlbumRowsInheritEveryArtistFromTheReleaseHeader() {
        let response = json(
            #"""
            {
              "header": { "musicResponsiveHeaderRenderer": {
                "title": { "runs": [{ "text": "Pull Me Closer" }] },
                "straplineTextOne": { "runs": [
                  { "text": "BBYX", "navigationEndpoint": { "browseEndpoint": {
                    "browseId": "UC_BBYX", "browseEndpointContextSupportedConfigs": {
                      "browseEndpointContextMusicConfig": { "pageType": "MUSIC_PAGE_TYPE_ARTIST" }
                    }
                  } } },
                  { "text": ", " }, { "text": "Kenny Can't Dance" },
                  { "text": ", " }, { "text": "Carla Frigo" },
                  { "text": " & " }, { "text": "Vinny Vibe" }
                ] },
                "subtitle": { "runs": [
                  { "text": "Album" }, { "text": " • " }, { "text": "2026" }
                ] }
              } },
              "contents": [{ "musicResponsiveListItemRenderer": {
                "playlistItemData": { "videoId": "pull-me-closer" },
                "flexColumns": [{ "musicResponsiveListItemFlexColumnRenderer": {
                  "text": { "runs": [{ "text": "Pull Me Closer (feat. JDP)" }] }
                } }]
              } }]
            }
            """#)

        let songs = InnerTubeParser.collectSongsDeep(response)
        XCTAssertEqual(songs.count, 1)
        XCTAssertEqual(songs.first?.artist, "BBYX, Kenny Can't Dance, Carla Frigo, Vinny Vibe")
        XCTAssertEqual(songs.first?.artistId, "UC_BBYX")
    }

    func testAPlaylistHeaderNeverCreditsItsRows() {
        // A playlist's header names whoever put it together, which is not what its tracks are by.
        let response = json(
            #"""
            {
              "header": { "musicResponsiveHeaderRenderer": {
                "title": { "runs": [{ "text": "Road songs" }] },
                "subtitle": { "runs": [{ "text": "Playlist" }, { "text": " • " }, { "text": "Ada" }] }
              } },
              "contents": [{ "musicResponsiveListItemRenderer": {
                "playlistItemData": { "videoId": "abc" },
                "flexColumns": [{ "musicResponsiveListItemFlexColumnRenderer": {
                  "text": { "runs": [{ "text": "Untitled" }] }
                } }]
              } }]
            }
            """#)
        XCTAssertEqual(InnerTubeParser.collectSongsDeep(response).first?.artist, "Unknown artist")
    }

    func testWatchQueueKeepsTheFullArtistBylineForAutoplayAndLinkLookup() {
        let response = json(
            #"""
            {
              "contents": [{ "playlistPanelVideoRenderer": {
                "videoId": "pull-me-closer",
                "title": { "runs": [{ "text": "Pull Me Closer (feat. JDP)" }] },
                "longBylineText": { "runs": [
                  { "text": "BBYX" }, { "text": ", " },
                  { "text": "Kenny Can't Dance" }, { "text": ", " },
                  { "text": "Carla Frigo" }, { "text": " & " },
                  { "text": "Vinny Vibe" }, { "text": " • " },
                  { "text": "Pull Me Closer" }
                ] },
                "lengthText": { "runs": [{ "text": "3:03" }] },
                "thumbnail": { "thumbnails": [{ "url": "https://example.test/cover.jpg" }] }
              } }]
            }
            """#)

        let queue = InnerTubeParser.parseWatchQueue(response)
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(queue.first?.artist, "BBYX, Kenny Can't Dance, Carla Frigo & Vinny Vibe")
        XCTAssertEqual(queue.first?.durationText, "3:03")
        XCTAssertEqual(queue.first?.isVideo, false)
    }

    func testYouTubeExplicitBadgeIsCarriedOntoTheSong() {
        func row(_ id: String, _ badge: String) -> String {
            #"""
            {
              "musicResponsiveListItemRenderer": {
                "playlistItemData": { "videoId": "\#(id)" },
                "flexColumns": [
                  { "musicResponsiveListItemFlexColumnRenderer": {
                    "text": { "runs": [{ "text": "Starboy" }] }
                  } },
                  { "musicResponsiveListItemFlexColumnRenderer": {
                    "text": { "runs": [{ "text": "The Weeknd" }, { "text": " • " }, { "text": "3:50" }] }
                  } }
                ],
                "badges": \#(badge)
              }
            }
            """#
        }
        let explicitBadge = #"[{"musicInlineBadgeRenderer":{"icon":{"iconType":"MUSIC_EXPLICIT_BADGE"}}}]"#
        let response = json(#"{"contents":[\#(row("explicit", explicitBadge)),\#(row("clean", "[]"))]}"#)

        let songs = InnerTubeParser.parseSearchSongs(response)
        XCTAssertEqual(songs.first { $0.videoId == "explicit" }?.isExplicit, true)
        // No badge is not proof of a clean edition: several renderer shapes simply omit badges.
        XCTAssertEqual(songs.count, 2)
        XCTAssertNil(songs.first { $0.videoId == "clean" }?.isExplicit)
    }
}
