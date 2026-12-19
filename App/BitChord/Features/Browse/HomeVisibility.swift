import BitChordCore
import Foundation

/// User preferences governing which Home shelves and cards are visible.
struct HomeVisibilityPreferences: Hashable, Sendable {
    var showRecents: Bool
    var showTopPicks: Bool
    var showMoods: Bool
    var hideVideos: Bool
    var sectionOrder: [HomeSectionKind]
    var hiddenContentTypes: Set<HomeContentType>

    init(
        showRecents: Bool = true,
        showTopPicks: Bool = true,
        showMoods: Bool = true,
        hideVideos: Bool = false,
        sectionOrder: [HomeSectionKind] = HomeSectionKind.defaultOrder,
        hiddenContentTypes: Set<HomeContentType> = []
    ) {
        self.showRecents = showRecents
        self.showTopPicks = showTopPicks
        self.showMoods = showMoods
        self.hideVideos = hideVideos
        self.sectionOrder = HomeSectionKind.normalizedOrder(sectionOrder)
        self.hiddenContentTypes = hiddenContentTypes
    }

    @MainActor
    init(settings: AppSettings) {
        self.init(
            showRecents: settings.homeShowRecents,
            showTopPicks: settings.homeShowTopPicks,
            showMoods: settings.homeShowMoods,
            hideVideos: settings.homeHideVideos,
            sectionOrder: settings.homeSectionOrder,
            hiddenContentTypes: settings.homeHiddenContentTypes
        )
    }
}

/// Top Picks shelf classification and extraction (ports `TopPicks.kt`).
enum TopPicks {
    private static let shelfExactMatches: Set<String> = [
        "quick picks", "top picks", "top picks for you", "picks for you",
        "featured playlists for you", "for you", "listen again", "forgotten favorites",
        "100% on repeat",
        "lựa chọn nhanh", "chọn nhanh đài phát", "nghe lại", "giai điệu quen thuộc",
        "danh sách phát đề xuất cho bạn", "danh sách phát nổi bật dành cho bạn", "dành cho bạn",
        "クイック ミックス", "もう一度聴く", "よく聴いたお気に入りの曲",
        "おすすめの再生リスト", "あなたへのおすすめ"
    ]

    private static let shelfPrefixes = ["similar to ", "tương tự như "]

    static func isTopPicksShelf(_ shelf: HomeShelf) -> Bool {
        let normalized = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if shelfExactMatches.contains(normalized) { return true }
        return shelfPrefixes.contains { normalized.hasPrefix($0) }
    }

    /// Collects non-empty Top Picks cards across Home shelves.
    static func items(from shelves: [HomeShelf]) -> [ShelfItem] {
        shelves.filter(isTopPicksShelf).flatMap(\.items)
    }
}

/// Filters Home shelves and items according to personalized visibility settings without affecting Search.
enum HomeVisibility {
    private static let recentsTitles: Set<String> = [
        "recents", "recently played", "gần đây", "最近"
    ]

    private static let videoShelfTerms = [
        "music videos", "video charts", "shorts",
        "video âm nhạc", "ミュージック ビデオ", "ショート"
    ]

    private static let videoShelfExact: Set<String> = [
        "videos", "video"
    ]

    private static let moodShelfTerms = [
        "moods", "mood", "feel good", "focus", "relax", "romance", "sad",
        "sleep", "workout", "commute", "energy boosters", "energy", "party",
        "chill", "unwind", "coffee shop blends",
        "tâm trạng", "thư giãn", "tập trung", "ngủ", "tập luyện", "tiệc tùng", "buồn", "lãng mạn"
    ]

    private static let videoSubtitleParts: Set<String> = [
        "video", "music video", "official video", "official music video", "shorts"
    ]

    /// Filters `ids` by dropping `videoIDs` when `hideVideos` is true.
    static func displayIDs(ids: [String], videoIDs: [String], hideVideos: Bool) -> [String] {
        guard hideVideos else { return ids }
        let hidden = Set(videoIDs)
        return ids.filter { !hidden.contains($0) }
    }

    /// Filters `shelves` using `preferences`, removing hidden items and dropping any empty shelves.
    static func filterShelves(_ shelves: [HomeShelf], preferences: HomeVisibilityPreferences) -> [HomeShelf] {
        shelves.compactMap { shelf in
            if !preferences.showRecents && isRecentsShelf(shelf) { return nil }
            if !preferences.showTopPicks && TopPicks.isTopPicksShelf(shelf) { return nil }
            if !preferences.showMoods && isMoodsShelf(shelf) { return nil }
            if preferences.hideVideos && isVideoShelf(shelf) { return nil }
            if !preferences.hiddenContentTypes.isEmpty,
                let kind = contentType(for: shelf),
                preferences.hiddenContentTypes.contains(kind)
            {
                return nil
            }

            let items = shelf.items.filter { item in
                if preferences.hideVideos && isVideoItem(item) { return false }
                if !preferences.hiddenContentTypes.isEmpty,
                    let itemKind = contentType(for: item),
                    preferences.hiddenContentTypes.contains(itemKind)
                {
                    return false
                }
                return true
            }
            guard !items.isEmpty else { return nil }
            return HomeShelf(
                title: shelf.title,
                items: items,
                subtitle: shelf.subtitle,
                moreBrowseId: shelf.moreBrowseId,
                moreParams: shelf.moreParams
            )
        }
    }

    static func isRecentsShelf(_ shelf: HomeShelf) -> Bool {
        let normalized = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return recentsTitles.contains(normalized)
    }

    static func isMoodsShelf(_ shelf: HomeShelf) -> Bool {
        let normalized = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return containsWholeTerm(normalized, in: moodShelfTerms)
    }

    static func isVideoShelf(_ shelf: HomeShelf) -> Bool {
        let normalized = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if videoShelfExact.contains(normalized) { return true }
        return containsWholeTerm(normalized, in: videoShelfTerms)
    }

    /// Matches whole words/phrases so short terms like "sad" or "mood" don't match substrings
    /// inside unrelated words like "Sade", "Ambassadors", or "Moody".
    static func containsWholeTerm(_ text: String, in terms: [String]) -> Bool {
        terms.contains { containsWholeTerm(text, term: $0) }
    }

    private static func containsWholeTerm(_ text: String, term: String) -> Bool {
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
            let range = text.range(of: term, range: searchStart..<text.endIndex)
        {
            let validStart =
                range.lowerBound == text.startIndex
                || !isWordCharacter(text[text.index(before: range.lowerBound)], matching: term.first)
            let validEnd =
                range.upperBound == text.endIndex
                || !isWordCharacter(text[range.upperBound], matching: term.last)
            if validStart && validEnd { return true }
            searchStart = range.upperBound
        }
        return false
    }

    private static func isWordCharacter(_ character: Character, matching edge: Character?) -> Bool {
        guard let edge, edge.isLetter || edge.isNumber else { return false }
        guard !isCJK(edge) else { return false }
        return character.isLetter || character.isNumber
    }

    private static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, // Hiragana & Katakana
                0x4E00...0x9FFF, // CJK Unified Ideographs
                0x3400...0x4DBF: // CJK Extension A
                return true
            default:
                return false
            }
        }
    }

    static func contentType(for item: ShelfItem) -> HomeContentType? {
        if item.videoId?.isEmpty == false { return .songs }
        switch item.shelfBrowseItem?.type {
        case .artist: return .artists
        case .album: return .albums
        case .playlist: return .playlists
        case .other, nil: return nil
        }
    }

    static func contentType(for shelf: HomeShelf) -> HomeContentType? {
        guard !shelf.items.isEmpty else { return nil }
        if isRecentsShelf(shelf) { return nil }
        if shelf.items.allSatisfy({ $0.videoId?.isEmpty == false }) { return .songs }
        let types = Set(shelf.items.compactMap { $0.shelfBrowseItem?.type })
        if types == [.artist] { return .artists }
        if types == [.album] { return .albums }
        if types == [.playlist] { return .playlists }
        return nil
    }

    static func sectionKind(for shelf: HomeShelf) -> HomeSectionKind {
        let title = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isRecentsShelf(shelf) { return .recents }
        if title == "from your library" || title == "từ thư viện của bạn" { return .library }
        if HomePersonalization.isMix(shelf) { return .mixes }
        switch contentType(for: shelf) {
        case .artists: return .artists
        case .albums: return .albums
        case .playlists: return .playlists
        case .songs, .discover, .highlights, nil: return .quickPicks
        }
    }

    static func isVideoItem(_ item: ShelfItem) -> Bool {
        if item.isVideo { return true }
        if let browseId = item.browseId, browseId.localizedCaseInsensitiveContains("charts_videos") {
            return true
        }
        let subtitleParts = item.subtitle
            .components(separatedBy: " • ")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return subtitleParts.contains { videoSubtitleParts.contains($0) }
    }
}

/// Logical groups on the Mixes destination (ports `MixesScreen.kt`).
enum MixesGroup: String, CaseIterable, Identifiable, Hashable, Sendable {
    case named
    case personal
    case mood

    var id: String { rawValue }

    var title: String {
        switch self {
        case .named: return tr(.mixesNamed)
        case .personal: return tr(.mixesPersonal)
        case .mood: return tr(.mixesMood)
        }
    }
}

/// One grouped section displayed by `MixesScreen`.
struct MixesSection: Identifiable, Equatable, Sendable {
    let group: MixesGroup
    let shelves: [HomeShelf]
    let moodGenres: [MoodGenre]

    var id: MixesGroup { group }
    var isEmpty: Bool { shelves.isEmpty && moodGenres.isEmpty }
}

/// Groups Home shelves and Moods & Genres categories into Named, Personal, and Mood mixes.
enum MixesCatalog {
    private static let genericMixShelfTitles: Set<String> = [
        "mixes", "your mixes", "mixes for you", "recommended mixes"
    ]

    private static let personalShelfTerms = [
        "mixed for you", "my mix", "my supermix", "supermix", "personal",
        "discover mix", "replay mix", "new release mix", "archive mix",
        "featured playlists for you", "for you", "from your library",
        "quick picks", "listen again", "forgotten favorites",
        "dành riêng cho bạn", "dành cho bạn", "từ thư viện của bạn",
        "ミックス", "あなたへのおすすめ"
    ]

    private static let personalItemTerms = [
        "my mix", "my supermix", "supermix", "discover mix", "replay mix",
        "new release mix", "archive mix", "for you"
    ]

    private static let moodItemTerms = [
        "chill", "focus", "relax", "workout", "sleep", "party", "commute",
        "feel good", "romance", "sad", "energy", "mood", "unwind", "blends"
    ]

    static func sections(
        homeShelves: [HomeShelf],
        moodSections: [MoodGenreSection],
        hideVideos: Bool
    ) -> [MixesSection] {
        let filteredShelves = HomeVisibility.filterShelves(
            homeShelves,
            preferences: HomeVisibilityPreferences(
                showRecents: false,
                showTopPicks: true,
                showMoods: true,
                hideVideos: hideVideos
            )
        )

        var groupedShelves: [MixesGroup: [HomeShelf]] = [
            .named: [],
            .personal: [],
            .mood: []
        ]

        for shelf in filteredShelves {
            let normalized = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if genericMixShelfTitles.contains(normalized) {
                var splitBuckets: [MixesGroup: [ShelfItem]] = [.named: [], .personal: [], .mood: []]
                for item in shelf.items {
                    splitBuckets[classifyItem(item), default: []].append(item)
                }
                for group in MixesGroup.allCases {
                    let bucketItems = splitBuckets[group] ?? []
                    guard !bucketItems.isEmpty else { continue }
                    groupedShelves[group, default: []].append(
                        HomeShelf(
                            title: group.title,
                            items: bucketItems,
                            subtitle: shelf.subtitle,
                            moreBrowseId: shelf.moreBrowseId,
                            moreParams: shelf.moreParams
                        )
                    )
                }
            } else {
                groupedShelves[classifyShelf(shelf), default: []].append(shelf)
            }
        }

        let moodTiles = fallbackMoodTiles(from: moodSections)
        return MixesGroup.allCases.compactMap { group in
            let shelves = groupedShelves[group] ?? []
            let genres = group == .mood ? moodTiles : []
            let section = MixesSection(group: group, shelves: shelves, moodGenres: genres)
            return section.isEmpty ? nil : section
        }
    }

    static func classifyShelf(_ shelf: HomeShelf) -> MixesGroup {
        let normalized = shelf.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if HomeVisibility.isMoodsShelf(shelf) { return .mood }
        if HomeVisibility.containsWholeTerm(normalized, in: personalShelfTerms) { return .personal }
        return .named
    }

    static func classifyItem(_ item: ShelfItem) -> MixesGroup {
        let normalized = item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if HomeVisibility.containsWholeTerm(normalized, in: personalItemTerms) || normalized.hasPrefix("my ") {
            return .personal
        }
        if HomeVisibility.containsWholeTerm(normalized, in: moodItemTerms) {
            return .mood
        }
        return .named
    }

    private static func fallbackMoodTiles(from moodSections: [MoodGenreSection]) -> [MoodGenre] {
        guard !moodSections.isEmpty else { return [] }
        if let moods = moodSections.first(where: {
            HomeVisibility.containsWholeTerm($0.title.lowercased(), in: ["mood", "moods"])
        }) {
            return moods.items
        }
        return moodSections.first?.items ?? []
    }
}
