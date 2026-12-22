import AVFoundation
import AudioCache
import BitChordCore
import Playback
import PlaybackPolicy
import Sources
import os

// Ports the resolving data source of PlaybackService.kt: where each queue row's bytes come from.
// Android resolved its `bitchord://` URIs lazily inside the data source; here each PlayableItem
// carries a factory the engine calls when it needs the audio (to start it, preload it for a
// gapless or crossfaded advance, or retry it), so an expiring stream URL is minted at play time.

/// A file saved on this device for a row, and whether it came from YouTube (whose fragmented MP4
/// needs AudioCache's duration fix, or AVFoundation reports twice its length).
struct SavedAudioFile: Hashable {
    var url: URL
    var isYouTubeOrigin: Bool
}

/// Builds the engine's ``PlayableItem`` for a queue row.
@MainActor
final class PlaybackSourceFactory {
    /// The app's resolver (Sources' SourceResolver over StreamResolution): substitutes, pinned
    /// source tracks and YouTube, raced.
    let resolver: any StreamResolving
    /// YouTube's own walk, for re-minting an expired or refused YouTube URL. Going back through
    /// the SourceResolver there could answer with a different file under the same cache entry.
    let youTube: (any StreamResolving)?
    /// Nil plays streams straight from the network (tests, or a cache that failed to open).
    let cache: AudioStreamCache?
    let facts: StreamFactsBook
    /// The HTTP session streams and read-ahead fetch through. The app passes its shared session;
    /// tests inject one whose protocol classes answer without a network.
    let session: URLSession
    /// What to ask for right now: the per-network ceiling (PlaybackPolicy's `currentRequest`).
    let request: @Sendable () -> StreamRequest
    /// Whether a source outranks YouTube for `request` (Sources' `canSubstituteForYouTube`).
    /// Read-ahead asks before it writes bytes: with substitution possible, read-ahead resolving to
    /// YouTube on its own would fill the entry a substitute is about to fill from another server,
    /// under the same key. Conservative by default: a caller that doesn't wire the ladder gets the
    /// URL-only warm-up plan.
    var canSubstitute: @Sendable (StreamRequest) -> Bool = { _ in true }
    /// Whether an immersive mix may play (device decodes E-AC-3 and the setting is on); keys the
    /// substitute cache entry so turning Atmos off never serves a cached Atmos file.
    let atmosAllowed: @Sendable () -> Bool
    /// StreamResolver's `onPlaybackRefused`: the evidence it needs to retire a client.
    let onRefused: (@Sendable (URL, Int) -> Void)?
    /// Tracks the listener reverted to YouTube's own upload ("Revert to original"): no substitute
    /// is raced for them until "Upgrade quality" lifts the pin.
    var isPinnedToOriginal: @Sendable (String) -> Bool = { OriginalVersion.shared.isPinned($0) }
    /// Whether the active listener opted into YouTube Premium audio.
    var premiumEnabled: @Sendable () -> Bool = { false }
    /// Tracks a substitute or an upgrade broke mid-play (``fallBackToYouTube(_:)``): they resolve
    /// through `youTube` alone until the refusal lapses.
    var streamChoice = StreamChoice.shared
    /// A saved download or import for the row, if there is one.
    var savedFile: (Song) -> SavedAudioFile? = { _ in nil }
    /// Drops the record of a download whose file the engine just failed to open, so the next play
    /// doesn't walk into the same hole (Android's `Downloads.forgetMissing`).
    var forgetMissing: (Song) -> Void = { _ in }
    /// The byte source for a row on the listener's SMB or WebDAV share, if it is one.
    var networkSource: (Song) -> (any AudioRangeDataSource)? = { _ in nil }
    /// Called on the main actor as each item's stream resolves (stats for nerds, loudness).
    var onResolved: ((String, ResolvedStream) -> Void)?
    /// Called on the main actor as an item opens a copy whole off the disk instead: nothing
    /// resolved for it, and what an earlier resolve recorded is forgotten.
    var onOpenedFromDisk: ((String) -> Void)?
    /// Lays a playlist stream (an add-on's lossless or Atmos) out as one file the cache can
    /// serve and keep; nil plays playlists the old way, uncached.
    var segmented: SegmentedSources?
    /// Whether the connection is unmetered: the only one a played segmented copy's missing parts
    /// are fetched on, so the track is whole for its next play and the offline backup.
    var isUnmetered: () -> Bool = { false }
    /// Whether `videoId` is still the track playing.
    let queueChanges = QueueChangeSignal()
    var isPlaying: (String) -> Bool = { _ in false }
    /// How long a segmented copy plays before its missing parts are fetched: past the start, and
    /// past a skip.
    var completionDelay: Duration = .seconds(10)
    /// Whether the device has no connection: a row then plays any whole copy it has on disk.
    var isOffline: @Sendable () -> Bool = { false }
    /// Called on the main actor when YouTube's loudness figure for a video id first becomes known.
    var onLoudness: ((String) -> Void)?
    /// Rows reopened as a different copy of the same recording, by base item id: a quality
    /// upgrade (`hifi`, with the stream it found), a revert to YouTube's own (`original`), or a
    /// plain reopen. The tag makes the engine item new (the engine reuses an opened asset by id)
    /// and keys the cache entry apart, so an upgrade's bytes never land inside the copy it replaces.
    var renditions: [String: (tag: String, stream: ResolvedStream?)] = [:]
    /// The URL each upgrade slot (`<id>#hifi`) was last emptied for and filled from this session.
    var upgradeSlotOrigins: [AudioCacheKey: URL] = [:]
    /// The cache key each video id's playing copy was last opened under, for Automix's
    /// `cacheKey(of:)`. Written from the asset factories, read from the analyzer's queue.
    let playingKeys = PlayingCacheKeys()
    /// The streams read-ahead's source race found for the tracks ahead (Direct source stream's
    /// Queue only), played by the track each was found for.
    let readAheadStreams = ReadAheadStreams()
    /// Session-local identity for speculative stream resolutions.
    var readAheadScope: () -> Int = { 0 }
    /// How long a row the queue has reached (a skip, an advance) waits for its look ahead,
    /// counted from when the lookup started (Android `DirectSourceGate.LOOKUP_TIMEOUT_MS`).
    var lookupJoinWait: Duration = .seconds(15)
    /// The quick sources' copy of a track (Sources' `prefetchSubstitute`: JioSaavn), or nil when
    /// none ranks above YouTube or none has it. With Direct source stream Off it is asked for the
    /// row ahead, which then starts on that copy, and read-ahead puts the same copy's bytes on disk
    /// (Android's `prefetchQueue` pinning `prefetchSubstitute`'s answer). Nil asks nothing ahead.
    var quickCopy: (@Sendable (Song, StreamRequest) async throws -> ResolvedStream?)?
    /// Whether the track playing has started sounding. Nothing is looked up for a row ahead before
    /// then, so on a weak link the playing track's start has the connection to itself.
    var isSounding: () -> Bool = { true }
    /// How long a look ahead waits for that before it goes anyway (a pause, a stall).
    var soundingWait: Duration = .seconds(20)
    /// How much of a track ahead's own copy is put on disk: its first seconds, at lossless rates.
    nonisolated static let openingBytes: Int64 = 2 * 1_024 * 1_024

    init(
        resolver: any StreamResolving,
        youTube: (any StreamResolving)?,
        cache: AudioStreamCache?,
        facts: StreamFactsBook,
        session: URLSession = BitChordHTTP.session,
        request: @escaping @Sendable () -> StreamRequest,
        atmosAllowed: @escaping @Sendable () -> Bool = { DeviceCodecs.shared.playsDolbyAtmos },
        onRefused: (@Sendable (URL, Int) -> Void)? = nil
    ) {
        self.resolver = resolver
        self.youTube = youTube
        self.cache = cache
        self.facts = facts
        self.session = session
        self.request = request
        self.atmosAllowed = atmosAllowed
        self.onRefused = onRefused
    }

    static let loudnessLookupDelay: Duration = .seconds(6)

    nonisolated static let logCategory = "Playback"

}
