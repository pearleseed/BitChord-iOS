import BitChordCore
import Downloads
import Foundation
import InnerTube
import Observation
import PlaybackQueue
import Replay

// Ports the parts of ui/MainViewModel.kt the Collections screens stand on: the library feed and its
// refresh rules, the account's playlists and who owns them, the album/artist/playlist pages that are
// open (so an edit made from a sheet shows on the page behind it), listening history, and every
// playlist, library and rating write — each optimistic where Android's is, and rolled back where
// Android rolls back.

/// How a batch of adds went, per playlist (MainViewModel's `AddOutcome` counts).
struct PlaylistAddSummary: Equatable {
    var added = 0
    var alreadyThere = 0
    var failed = 0
}

/// Snapshot of playlist ownership and canonical server state captured when reorder editing begins.
struct PlaylistRevisionToken: Equatable, Sendable {
    var listenerKey: String?
    var generation: Int
    var revision: Int
    var setVideoIds: [String]
}

/// Draft state for owner-only canonical playlist reordering on a single open playlist page.
struct PlaylistReorderSession: Equatable {
    let browseId: String
    let snapshot: PlaylistRevisionToken
    var draftSongs: [Song]
    var isSaving = false
    var errorMessage: String?
    var refetchFailed = false
}

@MainActor
@Observable
final class CollectionsStore {
    @ObservationIgnored let service: CollectionsService
    @ObservationIgnored let likeState: LikeState
    /// Shows a one-line confirmation above the mini player (Android's queue-notice toast).
    @ObservationIgnored var notify: (String, String?) -> Void = { _, _ in }
    /// Hands a batch to the download queue (MainActivity's `startDownload`).
    @ObservationIgnored var enqueueDownloads: ([Song], DownloadTarget?) -> Void = { _, _ in }
    /// Takes a deleted playlist's page off every tab's stack.
    @ObservationIgnored var closePages: (String) -> Void = { _ in }

    init(service: CollectionsService, likeState: LikeState) {
        self.service = service
        self.likeState = likeState
    }

    @ObservationIgnored static var stores: [ObjectIdentifier: Entry] = [:]

    // MARK: - Library

    var library: LoadState<LibraryPage> = .loading
    var libraryRefreshing = false
    /// Whose library `library` is; a different listener's must be fetched again.
    @ObservationIgnored var libraryListener: String?
    @ObservationIgnored var libraryFetched = false
    /// Android's `listenerCache` (MainViewModel.kt): the page each listener had when we left them,
    /// keyed by `listenerKey` (`accountId:profileId`), so switching back paints at once while the
    /// refresh runs behind it. Cleared on sign-out; `libraryListener` is the key, so
    /// one listener's page is never filed under another's.
    @ObservationIgnored var librarySnapshots: [String: LibraryPage] = [:]
    /// Set by every write; acted on when the tab is next shown, because rearranging a page under
    /// whoever is reading it is worse than showing it a moment out of date.
    var libraryStale = false
    @ObservationIgnored var likedSync: Task<Void, Never>?

    // MARK: - The account's playlists

    /// The playlists a track can be added to (the picker), newest first.
    var playlists: [UserPlaylist] = []
    var playlistsLoading = false
    /// Which playlists the account made, by browse id; absent means nobody has asked yet.
    var playlistOwned: [String: Bool] = [:]
    @ObservationIgnored var ownershipInFlight: Set<String> = []
    /// Whose `playlists` and `playlistOwned` these are.
    @ObservationIgnored var playlistsListener: String?
    /// The load that is out, joined by anyone who asks meanwhile rather than turned away empty.
    @ObservationIgnored var playlistsLoad: Task<Void, Never>?
    /// Bumped each time another listener's playlists are dropped. A load that began before the bump
    /// is stale even when the listener has come back (A → B → A): its answer predates the newer load.
    @ObservationIgnored var playlistsGeneration = 0

    // MARK: - Pages

    struct PageContinuationState {
        var generation: Int
        var nextToken: String?
        var seenTokens: Set<String> = []
        var inFlight: (token: String, task: Task<YTMusicRepository.SongPage, Error>)?
        var resolvedPages: [String: QueueContinuation.Page] = [:]
        var isExhausted = false
    }

    /// The album, artist and playlist pages that are open, by browse id.
    var pages: [String: DetailPage] = [:]
    var pageRevisions: [String: Int] = [:]
    var playlistReorders: [String: PlaylistReorderSession] = [:]
    var queueSaveRevision = 0
    var importedPlaylistsRevision = 0
    @ObservationIgnored var pageGeneration: [String: Int] = [:]
    @ObservationIgnored var pageContinuations: [String: PageContinuationState] = [:]

    // MARK: - Likes

    /// The open track menu's account state; nil while it is fetched.
    var songMenu: SongMenu?

    // MARK: - Replay

    /// Replay's headline cards at the top of the Library; empty until there is listening to show.
    var replayCards: [ReplayHeroCard] = []
    var replayMemberSince: String?

    // MARK: - History

    var history: LoadState<[HistoryEntry]> = .loading
    var historyListener: String?
    var historyRemovalPending = false
    @ObservationIgnored var historyGeneration = 0

    // MARK: - Whole releases

    /// The tracks a release page hands its own overflow menu: the sheet opened from the page it
    /// would navigate to has the rows already, and leaves off Play, Shuffle and Open — the buttons
    /// beside the one that opened it (BrowseTarget's `fromCard = false`). Set just before the page
    /// presents the sheet; a card's long-press never sets it.
    @ObservationIgnored var pageMenuContext: (browseId: String, songs: [Song])?

}
