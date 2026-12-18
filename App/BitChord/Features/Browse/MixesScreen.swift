import BitChordCore
import InnerTube
import PlaybackQueue
import SwiftUI

/// Snapshot backing the Mixes destination so both signed-in Home mixes and signed-out moods work.
struct MixesPage: Equatable, Sendable {
    let homeShelves: [HomeShelf]
    let moodSections: [MoodGenreSection]

    func sections(hideVideos: Bool) -> [MixesSection] {
        MixesCatalog.sections(homeShelves: homeShelves, moodSections: moodSections, hideVideos: hideVideos)
    }
}

/// State and loading for ``MixesScreen``, scoped to the active listener profile.
@MainActor
@Observable
final class MixesModel {
    private(set) var state: LoadState<MixesPage> = .loading
    private(set) var refreshing = false
    private(set) var loadedFor: String??
    private var generation = 0

    func isLoaded(for listener: String?) -> Bool {
        loadedFor == .some(listener)
    }

    func reset() {
        generation += 1
        loadedFor = nil
        refreshing = false
        state = .loading
    }

    func load(_ catalog: BrowseCatalog, listener: String?, signedIn _: Bool) async {
        generation += 1
        let mine = generation
        loadedFor = .some(listener)
        state = .loading
        await fetch(catalog, generation: mine)
    }

    func refresh(_ catalog: BrowseCatalog, listener: String?, signedIn _: Bool) async {
        await Task { @MainActor in
            guard !refreshing else { return }
            refreshing = true
            defer { refreshing = false }
            let mine = generation
            guard isLoaded(for: listener) else { return }
            await fetch(catalog, generation: mine, preserveOnError: state.value != nil)
        }.value
    }

    private func fetch(_ catalog: BrowseCatalog, generation mine: Int, preserveOnError: Bool = false) async {
        async let homeTask: Result<HomeFeed, Error> = {
            do { return .success(try await catalog.home()) } catch { return .failure(error) }
        }()
        async let moodsTask: [MoodGenreSection] = (try? await catalog.moodAndGenres()) ?? []

        let homeOutcome = await homeTask
        let moods = await moodsTask
        guard generation == mine else { return }

        switch homeOutcome {
        case .success(let feed):
            state = .success(MixesPage(homeShelves: feed.shelves, moodSections: moods))
        case .failure(let error):
            if !moods.isEmpty {
                state = .success(MixesPage(homeShelves: [], moodSections: moods))
            } else if !preserveOnError {
                state = .error(BrowseErrorText.friendly(error))
            }
        }
    }
}

/// Mixes destination reached from Home, grouping Named, Personal, and Mood mixes (ports `MixesScreen.kt`).
struct MixesScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @State private var mixes = MixesModel()

    private static let moodColumns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 2)

    var body: some View {
        let state = mixes.state
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !model.accounts.isSignedIn {
                        SignInBanner { model.router.present(.googleSignIn) }
                            .padding(.bottom, 8)
                    }
                    switch state {
                    case .loading:
                        FeedSkeleton(firstIsHero: false, width: proxy.size.width)
                    case .error(let message):
                        BrowseMessage(message: message, actionTitle: tr(.retry)) { reload() }
                    case .success(let page):
                        let sections = page.sections(hideVideos: settings.homeHideVideos)
                        if sections.isEmpty {
                            BrowseMessage(message: tr(.mixesEmpty), actionTitle: tr(.retry)) { reload() }
                        } else {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(sections) { section in
                                    sectionView(section)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 16)
            }
            .refreshable {
                await mixes.refresh(
                    model.repository, listener: model.accounts.listenerKey, signedIn: model.accounts.isSignedIn)
            }
        }
        .navigationTitle(tr(.mixes))
        .navigationBarTitleDisplayMode(.large)
        .task(id: model.accounts.listenerKey) {
            guard !mixes.isLoaded(for: model.accounts.listenerKey) else { return }
            reload()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.mixes")
    }

    @ViewBuilder
    private func sectionView(_ section: MixesSection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            BrowseSectionHeader(title: section.group.title)
                .accessibilityIdentifier("mixes.group.\(section.group.rawValue)")
            ForEach(Array(section.shelves.enumerated()), id: \.element.feedKey) { index, shelf in
                HomeShelfRow(shelf: shelf, onOpen: { openItem($0, shelfTitle: shelf.title) }, onMenu: openMenu)
                    .prefetchingShelfCovers(after: index, in: section.shelves)
            }
            if !section.moodGenres.isEmpty {
                LazyVGrid(columns: Self.moodColumns, spacing: 12) {
                    ForEach(section.moodGenres) { genre in
                        MoodGenreTile(item: genre) { model.router.open(.moodGenre(genre)) }
                    }
                }
                .padding(.horizontal, BrowseMetrics.gutter)
                .padding(.bottom, BrowseMetrics.shelfBottom)
            }
        }
    }

    private func reload() {
        let catalog = model.repository
        let listener = model.accounts.listenerKey
        let signedIn = model.accounts.isSignedIn
        Task { await mixes.load(catalog, listener: listener, signedIn: signedIn) }
    }

    private func openItem(_ item: ShelfItem, shelfTitle: String) {
        BrowseNavigator(app: model).openCard(item, source: QueueSource(title: shelfTitle, type: .home))
    }

    private func openMenu(_ item: ShelfItem) {
        BrowseNavigator(app: model).openCardMenu(item)
    }
}
