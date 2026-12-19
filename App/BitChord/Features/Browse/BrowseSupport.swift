import BitChordCore
import Foundation
import InnerTube
import SwiftUI

// Shared plumbing for the Browse screens (Home, Explore, a mood/genre page, Search): the slice of
// YTMusicRepository they call, Android's `friendly()` error text, the page metrics of
// ui/components/Common.kt, and the few strings Android hard-codes in English.

/// What the Browse screens ask of YouTube Music.
///
/// A protocol only so the view models can be driven by a scripted catalogue in tests; the app
/// passes ``YTMusicRepository`` (which conforms as is), and the app-hosted tests also run the real
/// repository over a stubbed `URLSession`.
protocol BrowseCatalog: Sendable {
    func home() async throws -> HomeFeed
    func homeRecentlyPlayed() async throws -> HomeShelf?
    func homeSupplement(browseId: String) async throws -> [HomeShelf]
    func moreHome(token: String) async throws -> HomeFeed
    func moodAndGenres() async throws -> [MoodGenreSection]
    func moodGenreShelves(browseId: String, params: String?) async throws -> [HomeShelf]
    func moodGenreArtwork(browseId: String, params: String?) async throws -> String?
    func searchPage(query: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage
    func searchContinuation(token: String, filter: SearchFilter) async throws -> InnerTubeParser.SearchPage
    func searchSuggestions(input: String) async throws -> [String]
    func searchTypeahead(input: String) async throws -> InnerTubeParser.SearchPage
}

extension YTMusicRepository: BrowseCatalog {}

enum BrowseCatalogDefaults {
    /// MainViewModel's `HOME_SUPPLEMENT_BROWSE_IDS`, read from the repository that fetches them.
    static var homeSupplementBrowseIds: [String] { YTMusicRepository.homeSupplementBrowseIds }
}

/// MainViewModel's `Throwable.friendly()`: a failure as the listener should read it.
enum BrowseErrorText {
    static func friendly(_ error: Error) -> String {
        if let url = error as? URLError {
            switch url.code {
            // "Unable to resolve host" on Android: no connection or no DNS.
            case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .networkConnectionLost,
                .dataNotAllowed, .internationalRoamingOff:
                return LanguageBundle.localized(.noInternetConnection)
            default:
                break
            }
        }
        if let innerTube = error as? InnerTubeError, case .httpStatus(let status, _) = innerTube,
            status == 401 || status == 403
        {
            return LanguageBundle.localized(.youtubeRequestRejected)
        }
        let message = error.localizedDescription
        return message.isEmpty ? LanguageBundle.localized(.somethingWentWrong) : message
    }
}

/// Strings Android draws as English literals (SearchScreen.kt's "Top result", the section titles,
/// `SearchFilter.label`) and so has no resource for. They live in this folder's own string catalog
/// (Browse.xcstrings) rather than as literals, so they can be translated like everything else.
enum BrowseStrings {
    static func tr(_ key: String) -> String {
        // Browse strings ship in Browse.xcstrings across all supported locales; keep the English
        // table as a fallback when a key or override bundle is missing.
        let fallback = Self.english.localizedString(forKey: key, value: key, table: "Browse")
        return LanguageBundle.current.localizedString(forKey: key, value: fallback, table: "Browse")
    }

    private static let english: Bundle =
        Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main

    static var topResult: String { tr("search_top_result") }
    static var sectionMore: String { tr("search_section_more") }
    static var discoverEyebrow: String { tr("home_discover_eyebrow") }
    static var surpriseMe: String { tr("home_discover_surprise_me") }
    static var weeklyEyebrow: String { tr("home_weekly_eyebrow") }
    static var weeklyTitle: String { tr("home_weekly_title") }
    static var weeklyAxisDay: String { tr("home_weekly_axis_day") }
    static var weeklyAxisMinutes: String { tr("home_weekly_axis_minutes") }
    static var controlsVisibility: String { tr("home_controls_visibility") }
    static var controlsContentTypes: String { tr("home_controls_content_types") }
    static var controlsSectionOrder: String { tr("home_controls_section_order") }
    static var controlsReorder: String { tr("home_controls_reorder") }
    static var controlsResetOrder: String { tr("home_controls_reset_order") }

    static func weeklyMinutes(_ minutes: Int64) -> String {
        String(format: tr("home_weekly_minutes"), locale: LanguageBundle.locale, minutes)
    }

    static func weeklyActiveDays(_ days: Int) -> String {
        String(format: tr("home_weekly_active_days"), locale: LanguageBundle.locale, Int64(days))
    }

    static func weeklyPeak(_ dayLabel: String) -> String {
        String(format: tr("home_weekly_peak"), locale: LanguageBundle.locale, dayLabel)
    }

    static func sectionName(_ kind: HomeSectionKind) -> String {
        switch kind {
        case .quickPicks: return tr("home_section_quick_picks")
        case .mixes: return tr("home_section_mixes")
        case .recents: return tr("home_section_recents")
        case .discover: return tr("home_section_discover")
        case .library: return tr("home_section_library")
        case .playlists: return tr("home_section_playlists")
        case .albums: return tr("home_section_albums")
        case .artists: return tr("home_section_artists")
        }
    }

    static func contentTypeName(_ type: HomeContentType) -> String {
        switch type {
        case .songs: return tr("home_content_songs")
        case .albums: return tr("home_content_albums")
        case .playlists: return tr("home_content_playlists")
        case .artists: return tr("home_content_artists")
        case .discover: return tr("home_content_discover")
        case .highlights: return tr("home_content_highlights")
        }
    }

    static func filterLabel(_ filter: SearchFilter) -> String {
        switch filter {
        case .all: return tr("search_filter_all")
        case .songs: return LanguageBundle.localized(.songs)
        case .videos: return tr("search_filter_videos")
        case .albums: return LanguageBundle.localized(.albums)
        case .artists: return LanguageBundle.localized(.artists)
        case .playlists: return LanguageBundle.localized(.playlists)
        }
    }
}

/// Page metrics from ui/components/Common.kt, in points.
enum BrowseMetrics {
    /// `PAGE_GUTTER`: every heading, row and shelf lines up on it. The app's own gutter rather than
    /// Android's 10 dp, so these pages line up with the shared rows (SongRow) and every other tab.
    static let gutter: CGFloat = AppTheme.gutter
    /// `SHELF_CARD_WIDTH`.
    static let shelfCardWidth: CGFloat = 150
    /// Space between cards in a shelf.
    static let cardSpacing: CGFloat = 14
    /// `HERO_CARD_RATIO` (width / height).
    static let heroCardRatio: CGFloat = 0.92
    /// Space under a shelf (`padding(bottom = 26.dp)`).
    static let shelfBottom: CGFloat = 26
    /// Where a divider under a search row starts (`ROW_DIVIDER_INSET`).
    static let rowDividerInset: CGFloat = gutter + 60

    /// `heroCardWidth`: 70% of the row, never past 320 pt, so the next card peeks in.
    static func heroCardWidth(_ available: CGFloat) -> CGFloat { min(available * 0.70, 320) }

    /// `trackColumnWidth`: 88% of the row, never past 400 pt.
    static func trackColumnWidth(_ available: CGFloat) -> CGFloat { min(available * 0.88, 400) }
}

/// The Material type roles the Android screens use, as Dynamic Type text styles so they scale with
/// the reader's text size (Theme.kt's sizes are the default-size equivalents).
enum BrowseFont {
    /// `headlineMedium`: section headings.
    static let headline = Font.title2.weight(.bold)
    /// `titleLarge`: hero card and top-result titles.
    static let titleLarge = Font.title3.weight(.bold)
    /// `titleMedium`: row and card titles.
    static let title = Font.body.weight(.semibold)
    /// `titleSmall`: the "Show all" link and search section titles.
    static let titleSmall = Font.subheadline.weight(.semibold)
    /// `bodyMedium`: subtitles.
    static let body = Font.subheadline
    /// `labelLarge`: filter pills and the "Top result" label.
    static let label = Font.subheadline.weight(.semibold)
}

extension ShelfItem {
    /// MainActivity's `shelfSong`: the track a card stands for, credited to the artist alone
    /// ("Song • Chelsea Wolfe" → "Chelsea Wolfe"), or nil when the card is a collection.
    var shelfSong: Song? {
        guard let videoId, !videoId.isEmpty else { return nil }
        return Song(
            videoId: videoId, title: title, artist: InnerTubeParser.artistFromSubtitle(subtitle),
            thumbnailUrl: thumbnailUrl, isVideo: isVideo)
    }

    /// The page a collection card opens, typed from its browse id (MainViewModel.browseTypeOf).
    var shelfBrowseItem: BrowseItem? {
        guard let browseId, !browseId.isEmpty else { return nil }
        return BrowseItem(
            browseId: browseId, title: title, subtitle: subtitle, thumbnailUrl: thumbnailUrl,
            type: BrowseType.of(browseId: browseId))
    }
}

/// A search history entry for what was tapped (MainActivity's `recordEntity` payloads).
extension SearchHistoryEntity {
    init(song: Song) {
        self.init(
            id: song.videoId, title: song.title, subtitle: song.artist, artworkUrl: song.thumbnailUrl,
            entityType: .track)
    }

    init(item: BrowseItem) {
        let type: EntityType =
            switch item.type {
            case .album: .album
            case .artist: .artist
            // MainActivity files anything else as a track, which a later tap then tries to play by its
            // browse id; a page is what it is, so it's filed as one.
            case .playlist, .other: .playlist
            }
        self.init(
            id: item.browseId, title: item.title, subtitle: item.subtitle, artworkUrl: item.thumbnailUrl,
            entityType: type)
    }
}

/// Artwork cropped to exactly `width` × `height`.
///
/// The shared ArtworkImage fills with `scaledToFill` and so takes the size of a non-square
/// picture (a video's 16:9 thumbnail) rather than its frame, spilling past the row's gutter. Here
/// the frame is set first and the picture cropped to it.
struct CroppedArtwork: View {
    let raw: String?
    let pixels: Int
    let width: CGFloat
    var height: CGFloat?
    var isVideo = false
    var cornerRadius: CGFloat = AppTheme.artCorner
    var placeholderSymbol: String = AppSymbol.musicNote

    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let resolvedHeight =
            height
            ?? (PlayerPreferences.usesWidescreenThumbnail(
                isVideo: isVideo, squareVideoThumbnails: settings?.squareVideoThumbnails ?? true)
                ? (width * 9 / 16).rounded() : width)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let stroke = AppTheme.borderStroke(Color.primary.opacity(0.08), contrast: colorSchemeContrast)
        Color.clear
            .frame(width: width, height: resolvedHeight)
            .overlay { ArtworkImage(raw, pixels: pixels, cornerRadius: 0, placeholderSymbol: placeholderSymbol) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(stroke.color, lineWidth: stroke.width))
            .accessibilityHidden(true)
    }
}
