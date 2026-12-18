import BitChordCore
import Canvas
import Foundation
import Lyrics
import Observation
import Playback
import PlaybackPolicy
import SwiftUI
import Theming

/// Which sheet is up over the player. Presented from the player itself: the app's sheets are
/// attached under the full-screen player and can't show over it, so one the app asks for while the
/// player is up (the song menu's "Add to playlist" and "Lyrics offset") is shown here as `.app`.
enum NowPlayingSheet: Identifiable, Hashable {
    case output, pipeline, songActions, lyricsProvider, lyricsShare
    case app(AppSheet)

    var id: String {
        switch self {
        case .output: return "output"
        case .pipeline: return "pipeline"
        case .songActions: return "songActions"
        case .lyricsProvider: return "lyricsProvider"
        case .lyricsShare: return "lyricsShare"
        case .app(let sheet): return "app.\(sheet.id)"
        }
    }

    /// The player's own sheets by name (`-nowPlayingSheet`).
    init?(name: String) {
        switch name {
        case "output": self = .output
        case "pipeline": self = .pipeline
        case "songActions": self = .songActions
        case "lyricsProvider": self = .lyricsProvider
        case "lyricsShare": self = .lyricsShare
        default: return nil
        }
    }
}

/// The open player's state, owned by ``NowPlayingScreen`` and shared by both its layouts, so
/// rotating mid-song carries the open panel, the scrub and the sheets straight across.
@MainActor
@Observable
final class NowPlayingModel {
    var panes: PlayerPaneState {
        didSet {
            if panes.pane != oldValue.pane { persistPane?(panes.pane.lastPlayerScreen) }
        }
    }
    let scrub = PlayerScrub()
    let canvas = PlayerCanvasModel()
    let artwork: PlayerArtworkLoader
    /// Active Automix cover-blend state for the full Now Playing surface.
    private(set) var mixCover = MixCoverState()
    /// Active transition generation ID, tracked separately from ``mixCover`` so task keys do not
    /// observe 33 Hz progress updates.
    private(set) var mixTransitionID: UInt64?
    /// Decoded outgoing cover matched to ``mixCover``; cleared immediately on skip or settle.
    private(set) var mixOutgoingImage: UIImage?
    /// The full-bleed banner's sticky bit, per track. ``PlayerHeroState``.
    var hero = PlayerHeroState()
    let mesh: ArtworkMeshModel
    let legacyPalette: MeshPaletteModel
    let tint: ArtworkTintModel

    var sheet: NowPlayingSheet?
    /// The lyrics for the playing track: read by the strip over the scrubber and, through the
    /// environment, by the lyrics panel and the provider sheet — one lookup for all three. Not the
    /// player's own: the app's (``CurrentTrackLyrics``), which looked the track up when it started
    /// and outlives the player, so closing and reopening it doesn't look the lyrics up again.
    var lyrics: LyricsSession { currentLyrics?.session ?? unattached }
    private var currentLyrics: CurrentTrackLyrics?
    /// Stands in until the app's is attached (previews, tests that host a part on its own).
    @ObservationIgnored private let unattached = LyricsSession()
    var party = PlayerPartyBadge()
    var outputs: [AudioRouting.Device] = []
    /// Until when the menu glyph shows the undo arrow after a quality upgrade.
    var revertCueUntil: Date?
    /// Reliable highlight timestamp in ms for ``highlightTrackID`` (never a fallback guess).
    private(set) var highlightMs: Int64?
    /// The video id ``highlightMs`` belongs to, so a late result can never bleed onto another track.
    private(set) var highlightTrackID: String?
    /// How far the finger has dragged the artwork sideways (undamped).
    var swipeTranslation: CGFloat = 0
    /// How far the artwork has been pulled up towards the queue, 0…1.
    var queuePull: CGFloat = 0
    /// A finger is on the volume bar. With the scrubber's, the one touch the deck's idle wait
    /// never runs out under.
    var volumeDragging = false

    @ObservationIgnored var persistPane: ((LastPlayerScreen) -> Void)?
    @ObservationIgnored private var lastEntry: String?
    @ObservationIgnored private var lastStream: ResolvedStream?
    @ObservationIgnored private var mixOutgoingURL: URL?
    @ObservationIgnored private var lastRenderedArtwork: (trackID: String, image: UIImage)?
    @ObservationIgnored private var highlightGeneration: UInt64 = 0
    @ObservationIgnored private var highlightEntryID: String?

    init(
        restoring screen: LastPlayerScreen = .main, lyrics: CurrentTrackLyrics? = nil,
        palettes: ArtworkPaletteCache = .shared,
        initialArtworkURL: URL? = nil
    ) {
        panes = PlayerPaneState(restoring: screen)
        currentLyrics = lyrics
        artwork = PlayerArtworkLoader(initialURL: initialArtworkURL)
        mesh = ArtworkMeshModel(cache: palettes)
        legacyPalette = MeshPaletteModel(cache: palettes)
        tint = ArtworkTintModel(cache: palettes)
        #if DEBUG
            applyDebugLaunchArguments()
        #endif
    }

    /// Reads the app's lyrics for the playing track.
    func attachLyrics(_ current: CurrentTrackLyrics) {
        guard currentLyrics !== current else { return }
        currentLyrics = current
    }

    /// How long the deck stands under the lyrics untouched before going (Android's
    /// `LYRICS_CONTROLS_IDLE_MS`).
    nonisolated static let lyricsControlsIdle: Duration = .seconds(5)

    /// What the lyrics panel hears from the portrait player: whether the deck is up, and how to put
    /// it away or bring it back. Each change runs on the deck's own 420 ms curve, so the lyrics
    /// take the freed height as the deck goes.
    var lyricsPanelChrome: LyricsPanelChrome {
        LyricsPanelChrome(
            controlsOpen: panes.lyricsControlsOpen,
            onRevealControls: { [weak self] in self?.setLyricsControls(open: true) },
            onHideControls: { [weak self] in self?.setLyricsControls(open: false) }
        )
    }

    func setLyricsControls(open: Bool) {
        guard panes.lyricsOpen, panes.lyricsControlsOpen != open else { return }
        // VoiceOver reaches none of the ways back (a scroll's travel, the lower-half tap), so under
        // it the deck stays where the transport can be reached, however the hide was asked for.
        guard open || !UIAccessibility.isVoiceOverRunning else { return }
        withAnimation(NowPlayingMotion.collapse) { panes.lyricsControlsOpen = open }
    }

    /// Present when you arrive, out of the way once you are reading: left alone for
    /// ``lyricsControlsIdle`` the deck stands down and gives the words the screen. Run by the
    /// portrait player as a task keyed on everything it reads, so bringing the deck back, or
    /// letting go of the scrubber or the volume, starts the wait over. Never while either is held:
    /// they are used while nothing else on screen moves, and timing out under them would take the
    /// control away mid-gesture.
    func hideLyricsControlsWhenIdle(after idle: Duration = lyricsControlsIdle) async {
        guard lyricsControlsCanIdle else { return }
        try? await Task.sleep(for: idle)
        guard !Task.isCancelled, lyricsControlsCanIdle else { return }
        setLyricsControls(open: false)
    }

    /// Everything ``hideLyricsControlsWhenIdle(after:)`` waits on, for the task's key.
    var lyricsControlsIdleKey: [Bool] {
        [panes.lyricsOpen, panes.lyricsControlsOpen, scrub.scrubbing, volumeDragging]
    }

    private var lyricsControlsCanIdle: Bool {
        panes.lyricsOpen && panes.lyricsControlsOpen && !scrub.scrubbing && !volumeDragging
    }

    var showsRevertCue: Bool {
        guard let revertCueUntil else { return false }
        return revertCueUntil > Date()
    }

    /// Fed with every change of the playing entry's stream: a quality upgrade lights the revert
    /// cue for ``PlayerRevertCue/duration``.
    func streamDidChange(_ stream: ResolvedStream?, entry: String?) {
        defer {
            lastEntry = entry
            if stream != nil { lastStream = stream }
        }
        let sameEntry = entry != nil && entry == lastEntry
        if !sameEntry { lastStream = nil }
        guard PlayerRevertCue.isUpgrade(from: lastStream, to: stream, sameEntry: sameEntry) else { return }
        let until = Date().addingTimeInterval(PlayerRevertCue.duration)
        revertCueUntil = until
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(PlayerRevertCue.duration))
            if self?.revertCueUntil == until { self?.revertCueUntil = nil }
        }
    }

    /// Active outgoing artwork only while ``mixCover`` is actively blending.
    var activeMixOutgoingImage: UIImage? {
        mixCover.isBlending ? mixOutgoingImage : nil
    }

    var activeMixProgress: Double {
        mixCover.isBlending ? mixCover.progress : 0.0
    }

    /// Remembers the currently rendered track cover so an imminent handoff can blend from it
    /// without waiting for a second cache fetch.
    func rememberRenderedArtwork(_ image: UIImage?, for trackID: String?) {
        guard let image, let trackID, !trackID.isEmpty else { return }
        lastRenderedArtwork = (trackID: trackID, image: image)
    }

    /// Synchronizes Now Playing's cover-blend state with the engine handoff and clears any
    /// obsolete outgoing cover synchronously.
    func syncMix(handoff: TransitionHandoff?, currentTrackID: String?, policy: MixPresentationPolicy) {
        mixCover.apply(handoff: handoff, currentTrackID: currentTrackID, policy: policy)
        if mixTransitionID != mixCover.activeTransitionID {
            mixTransitionID = mixCover.activeTransitionID
        }
        guard mixCover.isBlending, let raw = mixCover.outgoingArtworkURL else {
            mixOutgoingImage = nil
            mixOutgoingURL = nil
            return
        }
        let resized = Artwork.resized(raw, to: ArtworkSize.player).flatMap(URL.init(string:))
        guard resized != mixOutgoingURL || mixOutgoingImage == nil else { return }
        mixOutgoingURL = resized
        if let last = lastRenderedArtwork, last.trackID == mixCover.outgoingTrackID {
            mixOutgoingImage = last.image
            return
        }
        if let resized, let cached = ArtworkImageCache.shared.memoryImage(for: resized) {
            mixOutgoingImage = cached
            return
        }
        if let rowURL = Artwork.resized(raw, to: ArtworkSize.row).flatMap(URL.init(string:)),
            let cached = ArtworkImageCache.shared.memoryImage(for: rowURL, pixels: ArtworkSize.row)
        {
            mixOutgoingImage = cached
            return
        }
        mixOutgoingImage = nil
    }

    /// Fetches the outgoing cover asynchronously if it was not already warm in memory, dropping
    /// the result if the transition skipped or settled before the fetch returned.
    func loadMixOutgoingArtworkIfNeeded() async {
        guard mixCover.isBlending, mixOutgoingImage == nil,
            let url = mixOutgoingURL, let expectedID = mixCover.activeTransitionID
        else { return }
        let fetched = await ArtworkImageCache.shared.image(for: url)
        guard !Task.isCancelled,
            mixCover.isBlending,
            mixCover.activeTransitionID == expectedID,
            mixOutgoingURL == url
        else { return }
        mixOutgoingImage = fetched
    }

    /// Suppresses the current transition generation when cover blending is disabled or degraded
    /// (Reduce Motion / Low Power Mode) without requiring a handoff read in the view body.
    func suppressMixForPolicyChange() {
        mixCover.suppressCurrentGeneration()
        if mixTransitionID != nil { mixTransitionID = nil }
        mixOutgoingImage = nil
        mixOutgoingURL = nil
    }

    /// Drops any active cover blend immediately on a user skip so obsolete artwork never lingers.
    func invalidateMixForSkip() {
        mixCover.invalidateForSkip()
        if mixTransitionID != nil { mixTransitionID = nil }
        mixOutgoingImage = nil
        mixOutgoingURL = nil
    }

    /// Reliable highlight start in ms for `trackID`, or `nil` when disabled, missing, or belonging
    /// to another track.
    func highlightStartMs(for trackID: String?, showBestPart: Bool) -> Int64? {
        guard showBestPart, let trackID, highlightTrackID == trackID else { return nil }
        return highlightMs
    }

    /// Clamps a highlight timestamp in ms into `[0, duration]` seconds so seeking can never go
    /// negative or past the end of the track. When `duration` is unknown (`<= 0` or non-finite),
    /// preserves the non-negative highlight timestamp instead of rewinding to `0`.
    nonisolated static func clampedHighlightSeconds(ms: Int64, duration: TimeInterval) -> TimeInterval {
        let seconds = max(0, Double(ms) / 1_000.0)
        guard duration.isFinite, duration > 0 else { return seconds }
        return min(seconds, duration)
    }

    #if DEBUG
        /// `-nowPlayingPane lyrics|queue` and `-nowPlayingSheet output|pipeline` open the player on a
        /// given surface, for screenshots and manual checks.
        private func applyDebugLaunchArguments() {
            let arguments = UserDefaults.standard
            if let pane = arguments.string(forKey: "nowPlayingPane") {
                switch pane {
                case "lyrics": panes.openLyrics()
                case "queue": panes.openQueue()
                default: panes.showMain()
                }
            }
            if let sheet = arguments.string(forKey: "nowPlayingSheet") {
                self.sheet = NowPlayingSheet(name: sheet)
            }
        }
    #endif
}

extension NowPlayingModel {

    /// Drops the current highlight and invalidates any in-flight lookup so late responses cannot
    /// appear on or seek a subsequent track.
    func clearHighlight() {
        highlightGeneration &+= 1
        highlightEntryID = nil
        highlightMs = nil
        highlightTrackID = nil
    }

    /// Resolves a reliable highlight for `song`, discarding the result if the track changed, the
    /// task was cancelled, or a newer lookup started while awaiting.
    func loadHighlight(
        for song: Song?,
        showBestPart: Bool,
        currentTrackID: @escaping @MainActor () -> String?,
        lookup: (Song) async -> Int64?
    ) async {
        highlightGeneration &+= 1
        highlightEntryID = song?.id
        let generation = highlightGeneration
        guard showBestPart, let song else {
            highlightMs = nil
            highlightTrackID = nil
            return
        }
        if highlightTrackID != song.videoId {
            highlightMs = nil
            highlightTrackID = nil
        }
        let found = await lookup(song)
        guard !Task.isCancelled,
            highlightGeneration == generation,
            currentTrackID() == song.videoId
        else { return }
        highlightTrackID = song.videoId
        highlightMs = found
    }

    /// Seeks to the verified highlight for `song`, clamped to `[0, duration]` when `duration > 0`.
    /// Returns the seek target when a seek was dispatched, or `nil` when refused.
    @discardableResult
    func jumpToHighlight(
        for song: Song?,
        duration: TimeInterval,
        showBestPart: Bool,
        seek: (TimeInterval) -> Void
    ) -> TimeInterval? {
        guard let ms = highlightStartMs(for: song?.videoId, showBestPart: showBestPart) else { return nil }
        let target = Self.clampedHighlightSeconds(ms: ms, duration: duration)
        seek(target)
        return target
    }

    /// Shared Best Part tap handler for portrait and landscape Now Playing surfaces.
    @discardableResult
    func jumpToHighlight(for song: Song, player: PlayerController, showBestPart: Bool) -> TimeInterval? {
        let effectiveDuration = player.duration > 0 ? player.duration : Double(song.durationMillis) / 1_000.0
        guard
            let target = jumpToHighlight(
                for: song, duration: effectiveDuration, showBestPart: showBestPart,
                seek: { player.seek(to: $0) })
        else { return nil }
        Haptics.shared.play(.select)
        return target
    }

    /// A new track: the swipe, the scrub and the revert cue belonged to the last one, and the
    /// banner starts over. Preserves an active Automix handoff only when this track change is the
    /// handoff itself.
    func trackDidChange(
        to trackID: String? = nil, entryID: String? = nil, handoff: TransitionHandoff? = nil
    ) {
        scrub.trackDidChange()
        swipeTranslation = 0
        revertCueUntil = nil
        // `.task(id: highlightKey)` may start before `.onChange(of: currentSong?.id)` fires;
        // do not cancel a lookup that already began for this queue entry.
        if entryID == nil || highlightEntryID != entryID {
            clearHighlight()
        }
        hero.trackDidChange()
        let isMatchingHandoff =
            handoff?.isSmartMix == true
            && handoff?.phase == .fading
            && trackID != nil
            && handoff?.incomingTrackID == trackID
        if !isMatchingHandoff {
            invalidateMixForSkip()
        }
    }
}
