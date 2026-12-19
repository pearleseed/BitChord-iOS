import Foundation

// Ports localizeShelfTitle / localizeShelfSubtitle / localizeCardSubtitle from
// ui/screens/HomeScreen.kt.
//
// YouTube answers in the language the request asked for, but a few shelf names come back in
// English (or Vietnamese / Japanese) whatever was asked, so the app maps the ones it knows onto its
// own translations. Anything else is shown exactly as YouTube sent it.

enum ShelfLocalization {
    private static func matches(_ text: String, _ candidates: String...) -> Bool {
        candidates.contains { text.caseInsensitiveCompare($0) == .orderedSame }
    }

    private static let titleTable: [([String], LocalizedStringResource)] = [
        (["Recents", "Recently played", "Gần đây", "最近"], .shelfRecents),
        (["Playlists", "Danh sách phát", "再生リスト"], .playlists),
        (["Albums", "Album", "アルバム"], .albums),
        (["Artists", "Nghệ sĩ", "アーティスト"], .artists),
        (["Subscriptions", "Đã đăng ký", "登録チャンネル"], .subscriptions),
        (
            [
                "Trending community playlists", "Danh sách phát cộng đồng thịnh hành",
                "Danh sách phát thịnh hành trong cộng đồng người dùng", "急上昇のコミュニティ再生リスト"
            ], .shelfTrendingCommunityPlaylists
        ),
        (
            [
                "Featured playlists for you", "Danh sách phát đề xuất cho bạn",
                "Danh sách phát nổi bật dành cho bạn", "おすすめの再生リスト"
            ], .shelfFeaturedPlaylistsForYou
        ),
        (["Quick picks", "Lựa chọn nhanh", "Chọn nhanh đài phát", "クイック ミックス"], .shelfQuickPicks),
        (["Listen again", "Nghe lại", "もう一度聴く"], .shelfListenAgain),
        (["Mixed for you", "Dành riêng cho bạn", "ミックス"], .shelfMixedForYou),
        (["Forgotten favorites", "Giai điệu quen thuộc", "よく聴いたお気に入りの曲"], .shelfForgottenFavorites),
        (["Recommended music videos", "Video âm nhạc đề xuất", "おすすめのミュージック ビデオ"], .shelfRecommendedMusicVideos),
        (["From your library", "Từ thư viện của bạn", "ライブラリから"], .shelfFromYourLibrary),
        (["Charts", "Bảng xếp hạng", "チャート"], .shelfCharts),
        (["New releases", "Bản phát hành mới", "最新リリース"], .shelfNewReleases),
        (["Top music videos", "Video âm nhạc hàng đầu", "人気のミュージック ビデオ"], .shelfTopMusicVideos),
        (["For you", "Dành cho bạn", "あなたへのおすすめ"], .shelfForYou),
        (["Hits today", "Today's Hits", "Bản hit hôm nay", "今日のヒット曲"], .shelfHitsToday),
        (["Artists on the rise", "Nghệ sĩ đang lên"], .shelfArtistsOnTheRise),
        (["Concerts", "Buổi hòa nhạc", "コンサート"], .shelfConcerts),
        (["Trending", "Thịnh hành", "急上昇"], .shelfTrending)
    ]

    /// A shelf heading in the app's language.
    static func title(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let entry = titleTable.first(where: { candidates, _ in
            candidates.contains { trimmed.caseInsensitiveCompare($0) == .orderedSame }
        }) {
            return tr(entry.1)
        }
        if matches(trimmed, "100% on repeat") {
            return tr(.shelf100OnRepeat(LanguageBundle.percent(100)))
        }
        if let rest = trimmed.droppingPrefix("Similar to") ?? trimmed.droppingPrefix("Tương tự như") {
            return tr(.shelfSimilarTo(rest))
        }
        if trimmed.lowercased().hasPrefix("shorts") || matches(trimmed, "Shorts nổi bật", "ショート") {
            return tr(.shelfShorts)
        }
        return title
    }

    /// A shelf's strapline in the app's language.
    static func subtitle(_ subtitle: String) -> String {
        let trimmed = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if matches(trimmed, "TOP TUNES RIGHT NOW", "Top tunes right now", "Giai điệu hàng đầu hiện nay", "注目の曲") {
            return tr(.shelfTopTunesRightNow)
        }
        if matches(trimmed, "From the community", "Từ cộng đồng", "コミュニティより") { return tr(.shelfFromTheCommunity) }
        if matches(trimmed, "YouTube Charts", "Bảng xếp hạng YouTube", "YouTube チャート") {
            return tr(.shelfYoutubeCharts)
        }
        return subtitle
    }

    /// A card's "Song • Artist • 1.2M plays" line, with the type words and tallies translated.
    static func cardSubtitle(_ subtitle: String) -> String {
        guard !subtitle.trimmingCharacters(in: .whitespaces).isEmpty else { return subtitle }
        let delimiter = " • "
        return subtitle.components(separatedBy: delimiter).map { part -> String in
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            let lower = trimmed.lowercased()
            if matches(trimmed, "Song", "Titre", "Bài hát", "曲") { return tr(.shelfSongItem) }
            if matches(trimmed, "Single", "Đĩa đơn", "シングル") { return tr(.shelfSingle) }
            if matches(trimmed, "Chart", "Bảng xếp hạng", "チャート") { return tr(.shelfChart) }
            if matches(trimmed, "Playlist", "Danh sách phát", "再生リスト") { return tr(.playlist) }
            if [" views", " view", " lượt xem", " 回視聴", "回視聴"].contains(where: lower.hasSuffix) {
                return tally(trimmed, fallback: part, format: { tr(.cardViewsFormat($0)) })
            }
            if [" plays", " play", " lượt phát", " 回再生", "回再生"].contains(where: lower.hasSuffix) {
                return tally(trimmed, fallback: part, format: { tr(.cardPlaysFormat($0)) })
            }
            if [" songs", " song", " bài hát", " 曲", "曲"].contains(where: lower.hasSuffix) {
                return tally(trimmed, fallback: part, format: { tr(.cardSongsFormat($0)) })
            }
            return part
        }.joined(separator: delimiter)
    }

    /// Kotlin's `substringBeforeLast(' ', "")`: the count ahead of the unit, when there is one.
    private static func tally(_ text: String, fallback: String, format: (String) -> String) -> String {
        guard let space = text.lastIndex(of: " ") else { return fallback }
        let count = text[..<space].trimmingCharacters(in: .whitespaces)
        return count.contains(where: \.isNumber) ? format(count) : fallback
    }
}

extension String {
    /// The rest of the string after `prefix` (case-insensitive), trimmed; nil if it doesn't start so.
    fileprivate func droppingPrefix(_ prefix: String) -> String? {
        guard lowercased().hasPrefix(prefix.lowercased()) else { return nil }
        return String(dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
    }
}
