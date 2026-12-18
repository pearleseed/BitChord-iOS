import BitChordCore
import PlaybackQueue
import Replay
import SwiftUI

// Ports ui/replay/ReplayScreen.kt and the part of MainActivity.kt that mounts it: the page washed
// in the top song's colours under a transparent top bar titled "Replay" once scrolled; the period
// line and picker; the headline cards; "Play your Replay" (which opens the stories at their
// first card); the four charts (a song starts playing on its own, an artist or album opens its
// page, found by name when the row has no id); the genres-pending note; the listening shape; and
// "Share my Replay". The stories and the share sheet are presented over it, the share sheet over
// the stories too.

/// Master switch for temporarily hiding the Replay UI and background listening-history recording.
enum ReplayFeature {
    nonisolated static let isEnabled = false
}

struct ReplayScreen: View {
    /// Which chart the page opens scrolled to (a Library card for songs, artists or albums), or
    /// the top.
    var landingPage: ReplayStoryPage = .intro

    @Environment(AppModel.self) private var app

    var body: some View {
        ReplayPage(
            source: source, landingPage: landingPage,
            genresAvailable: ReplayText.genresAvailable(settings: app.settings))
    }

    private var source: ReplayDataSource {
        #if DEBUG
            if let demo = SocialDebugLaunch.replaySource { return demo }
        #endif
        return LiveReplayDataSource(
            stats: app.replayStats, onSummary: { [app] in app.replayEnrichment.drainArtistsIfNeeded() })
    }
}

/// Which card the stories open on (a value the full-screen cover can be presented for).
struct ReplayStoryLaunch: Identifiable, Hashable {
    let page: ReplayStoryPage
    var id: Int { page.rawValue }
}

/// What the share sheet is for: one story card, or the whole Replay (nil).
struct ReplayShareRequest: Identifiable, Hashable {
    let page: ReplayStoryPage?
    var id: Int { page?.rawValue ?? -1 }
}

/// Which annual Replay story is presented over the Replay page.
struct ReplayYearLaunch: Identifiable {
    let year: ReplayYear
    var id: Int { year.year }
}

/// The page over any ``ReplayDataSource``.
struct ReplayPage: View {
    let landingPage: ReplayStoryPage
    let genresAvailable: Bool

    @Environment(AppModel.self) private var app
    @Environment(PlayerController.self) private var player
    @Environment(AppRouter.self) private var router
    @Environment(\.colorScheme) private var colorScheme

    @State private var model: ReplayPageModel
    @State private var story: ReplayStoryLaunch?
    @State private var yearStory: ReplayYearLaunch?
    @State private var share: ReplayShareRequest?

    init(
        source: ReplayDataSource, landingPage: ReplayStoryPage = .intro, genresAvailable: Bool = false,
        period: ReplayPeriod? = nil
    ) {
        self.landingPage = landingPage
        self.genresAvailable = genresAvailable
        _model = State(initialValue: ReplayPageModel(source: source, period: period))
    }

    var dark: Bool { colorScheme == .dark }
    var ink: Color { dark ? .white : .black }
    private var holder: String { app.accounts.account?.name ?? "" }
    private var periodLabel: String { ReplayText.label(model.period) }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    heading
                    content
                }
                .padding(.bottom, 24)
            }
            .adaptiveScrollEdgeEffect(.top)
            .onChange(of: model.shownSummary == nil) { scrollToLanding(reader) }
            .onChange(of: model.period) { scrollToLanding(reader) }
            .onAppear { scrollToLanding(reader) }
        }
        .background { backdrop }
        .navigationTitle(tr(.replay))
        .navigationBarTitleDisplayMode(.large)
        .toolbarBackground(.hidden, for: .navigationBar)
        .task {
            await model.load()
            #if DEBUG
                if let page = SocialDebugLaunch.storyPage { story = ReplayStoryLaunch(page: page) }
                if let request = SocialDebugLaunch.sharePage { share = request }
            #endif
            await model.refreshWhileVisible()
        }
        .fullScreenCover(item: $story) { launch in
            if let summary = model.shownSummary {
                ReplayStories(
                    summary: summary, periodLabel: periodLabel, start: launch.page,
                    holder: holder, memberSince: model.memberSince
                ) { story = nil }
            }
        }
        .fullScreenCover(item: $yearStory) { launch in
            ReplayYearStories(
                year: launch.year,
                highlights: app.replayHighlights,
                mainPlayer: player,
                makeClipPlayer: {
                    YearClipPlayer(resolver: YearClipPlayer.liveResolver(sources: player.sources))
                },
                onClose: {
                    yearStory = nil
                }
            )
        }
        .sheet(item: $share) { request in
            if let summary = model.shownSummary {
                ReplayShareSheet(
                    summary: summary, periodLabel: periodLabel, holder: holder,
                    memberSince: model.memberSince, page: request.page)
            }
        }
    }

    // MARK: Backdrop

    /// The player's mesh in the top song's colours, then most of it put back under ink so a page
    /// of ranked lists reads over it.
    private var backdrop: some View {
        ZStack {
            ReplayMeshBackground(artwork: model.summary?.songs.first?.song.thumbnailUrl)
            LinearGradient(
                colors: dark
                    ? [.black.opacity(0.30), .black.opacity(0.72), .black.opacity(0.88)]
                    : [.white.opacity(0.25), .white.opacity(0.65), .white.opacity(0.82)],
                startPoint: .top, endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }

    // MARK: Heading

    private var heading: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Android: `summary?.localizedLabel ?: period.localizedChip` — the chip's words until
            // the first read lands.
            Text(model.summary == nil ? ReplayText.chip(model.period) : periodLabel)
                .font(.headline.weight(.regular))
                .foregroundStyle(ink.opacity(0.6))
                .accessibilityIdentifier("replay.periodLabel")
            ReplayPeriodPicker(selected: model.period, ink: ink, dark: dark) { period in
                Task { await model.select(period) }
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, ReplayMetrics.gutter)
        .padding(.bottom, 18)
        .id("heading")
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if model.loading && model.summary == nil {
            ProgressView()
                .tint(ink.opacity(0.6))
                .frame(maxWidth: .infinity)
                .padding(64)
        } else if let summary = model.shownSummary {
            loaded(summary)
        } else {
            ReplayEmptyState(period: model.period, ink: ink)
        }
    }

    @ViewBuilder
    private func loaded(_ summary: ReplaySummary) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 12) {
                ForEach(ReplayText.heroCards(summary, periodLabel: periodLabel), id: \.label) { card in
                    ReplayWalletCard(card: card, holder: holder, memberSince: model.memberSince) {
                        story = ReplayStoryLaunch(page: card.page)
                    }
                    .frame(width: 300)
                }
            }
            .padding(.horizontal, ReplayMetrics.gutter)
            .padding(.vertical, 8)
        }
        .scrollClipDisabled()
        .accessibilityIdentifier("replay.cards")

        ReplayActionRow(symbol: AppSymbol.play, title: tr(.playYourReplay), ink: ink) {
            if let page = model.playYourReplay() { story = ReplayStoryLaunch(page: page) }
        }
        .accessibilityIdentifier("replay.play")

        if model.period == .thisYear {
            let currentYear = Calendar.current.component(.year, from: Date())
            ReplayActionRow(
                symbol: "sparkles",
                title: tr(.replayYearOpen(String(currentYear))),
                ink: ink
            ) {
                Task {
                    let facts = app.replayFacts
                    if let prepared = await model.loadAnnualReplay(
                        for: currentYear,
                        genresForArtist: { facts.replayGenres(for: $0) }
                    ) {
                        yearStory = ReplayYearLaunch(year: prepared)
                    }
                }
            }
            .accessibilityIdentifier("replay.yearStory")
        }

        chart(
            id: "songs", title: tr(.topSongs), rows: replaySongRows(for: summary, limit: replayChartLength)
        ) { index in
            guard summary.songs.indices.contains(index) else { return }
            // A track on a chart is one the listener already likes: it plays on its own, with
            // AutoPlay carrying on, rather than queueing the chart it was on.
            player.playSong(summary.songs[index].song, source: QueueSource(title: tr(.replay), type: .replay))
        }
        chart(
            id: "artists", title: tr(.topArtists), rows: replayArtistRows(for: summary, limit: replayChartLength),
            circular: true
        ) { index in
            guard summary.artists.indices.contains(index) else { return }
            let artist = summary.artists[index]
            open(
                browseId: artist.browseId, name: artist.title, subtitle: nil, artwork: artist.artworkUrl, type: .artist)
        }
        chart(
            id: "albums", title: tr(.topAlbums), rows: replayAlbumRows(for: summary, limit: replayChartLength)
        ) { index in
            guard summary.albums.indices.contains(index) else { return }
            let album = summary.albums[index]
            open(
                browseId: album.browseId, name: album.title, subtitle: album.subtitle, artwork: album.artworkUrl,
                type: .album)
        }
        if !summary.genres.isEmpty {
            chart(
                id: "genres", title: tr(.topGenres), rows: replayGenreRows(for: summary, limit: replayChartLength)
            ) { _ in
            }
        } else if genresAvailable {
            Text(tr(.genresPending))
                .font(.subheadline)
                .foregroundStyle(ink.opacity(0.6))
                .padding(.horizontal, ReplayMetrics.gutter)
        }

        ReplayHabits(summary: summary, ink: ink)
        ReplayActionRow(symbol: "square.and.arrow.up", title: tr(.shareMyReplay), ink: ink) {
            share = ReplayShareRequest(page: nil)
        }
        .accessibilityIdentifier("replay.share")
    }

    @ViewBuilder
    func chart(
        id: String, title: String, rows: [ReplayRow], circular: Bool = false, onTap: @escaping (Int) -> Void
    ) -> some View {
        if !rows.isEmpty {
            Text(title)
                .font(.title.weight(.heavy))
                .foregroundStyle(ink)
                .padding(.horizontal, ReplayMetrics.gutter)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .accessibilityAddTraits(.isHeader)
                .id("\(id)-title")
            ForEach(rows, id: \.key) { row in
                ReplayChartRow(row: row, circular: circular, ink: ink) { onTap(row.rank - 1) }
            }
            Spacer().frame(height: 20)
        }
    }

    // MARK: Actions

    /// A Library card lands on its chart; the minutes card and the intro land at the top.
    private func scrollToLanding(_ reader: ScrollViewProxy) {
        guard model.shownSummary != nil else { return }
        let target: String?
        switch landingPage {
        case .songs: target = "songs-title"
        case .artists: target = "artists-title"
        case .albums: target = "albums-title"
        default: target = nil
        }
        guard let target else { return }
        DispatchQueue.main.async { reader.scrollTo(target, anchor: .top) }
    }

    /// Opens an artist's or album's page. Most rows have no id — an artist is counted by name — so
    /// the page is found by searching for the name (MainActivity's `openByName`).
    func open(browseId: String?, name: String, subtitle: String?, artwork: String?, type: BrowseType) {
        if let browseId {
            let seed = BrowseItem(
                browseId: browseId, title: name,
                subtitle: subtitle ?? (type == .artist ? tr(.artist) : tr(.album)),
                thumbnailUrl: artwork, type: type)
            router.open(
                type == .artist ? .artist(browseId: browseId, seed: seed) : .album(browseId: browseId, seed: seed))
            return
        }
        let repository = app.repository
        let query = [name, subtitle].compactMap { $0 }.joined(separator: " ")
        Task {
            let hit = try? await repository.search(query: query, filter: type == .artist ? .artists : .albums)
                .lazy.compactMap { result -> BrowseItem? in
                    if case .browse(let item) = result { return item }
                    return nil
                }.first
            if var hit {
                if hit.thumbnailUrl == nil { hit.thumbnailUrl = artwork }
                router.open(.item(hit))
            } else {
                player.notice = QueueNotice(message: tr(.couldntFind(name)), symbol: nil)
            }
        }
    }
}

enum ReplayMetrics {
    /// PAGE_GUTTER + 10 dp.
    static let gutter: CGFloat = AppTheme.gutter + 10
}
