import BitChordCore
import Lyrics
import SwiftUI

/// The full lyrics, inside Now Playing (ports `LyricsPanel` and its translate / romanize discs
/// from ui/player/PlayerLyrics.kt and NowPlayingScreen.kt).
///
/// Apple Music's lyrics view: big tight type, the line being sung lit word by word, everything
/// else falling out of focus the further it is from it. Scrolling by hand clears the blur and
/// suspends the auto-follow so you can read ahead; a moment after you stop it goes back to the
/// song. Tapping a line seeks to it.
///
/// The lyrics come from the player's ``LyricsSession`` in the environment (one lookup shared with
/// the strip over the scrubber and the provider sheet); without one — the panel shown on its own —
/// it looks the playing track up itself. Translation state likewise comes from an injected
/// ``LyricsTranslationController`` when the player provides one, so the status line and the strip
/// agree with the panel; otherwise the panel keeps its own.
struct LyricsPanel: View {
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(PlayerController.self) var player: PlayerController?
    @Environment(AppSettings.self) private var settings
    @Environment(LyricsSession.self) private var injectedSession: LyricsSession?
    @Environment(LyricsTranslationController.self) private var injectedTranslation: LyricsTranslationController?
    @Environment(LyricsShareController.self) var share: LyricsShareController?
    @Environment(\.lyricsPanelChrome) var chrome
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    @State private var ownSession: LyricsSession?
    @State private var ownTranslation = LyricsTranslationController()
    @State var clock = LyricFrameClock()

    private var session: LyricsSession? { injectedSession ?? ownSession }
    var translation: LyricsTranslationController { injectedTranslation ?? ownTranslation }
    var trackKey: String { player?.currentSong?.videoId ?? "" }
    private var allowsExport: Bool { session?.source?.allowsExport != false }

    var body: some View {
        LyricsPanelContent(
            lines: session?.lines ?? [],
            subLines: allowsExport ? translation.subLines : nil,
            looking: !(session?.isChecked ?? false),
            trackKey: trackKey,
            clock: clock,
            isPlaying: player?.isPlaying ?? false,
            translation: translation,
            onSeek: seek,
            allowsExport: allowsExport,
            attribution: session?.attribution
        )
        .background {
            if let player {
                LyricClockFeed(player: player, clock: clock, offsetMs: settings.lyricsOffsetMs, trackKey: trackKey)
            }
        }
        .onAppear {
            if injectedSession == nil, ownSession == nil {
                ownSession = LyricsSession(repository: app?.lyrics ?? .shared)
            }
        }
        .task(id: ownLookupKey) { loadOwnLookup() }
        .onChange(of: translationKey, initial: true) {
            translation.configure(
                trackId: trackKey,
                lines: allowsExport ? session?.lines : nil,
                preferredLanguage: settings.translationLanguage,
                appLanguageTag: LanguageBundle.override ?? LyricsTranslationTarget.appLanguageTag
            )
        }
        .onChange(of: runnable, initial: true) { clock.isRunnable = runnable }
        // The panel's own lines, and the player's sleeve, for the card: the pick indexes into these
        // and the sheet draws them, so a new track or a re-fetched verse starts the pick over rather
        // than leaving stale indices behind.
        .onChange(of: shareKey, initial: true) {
            share?.configure(
                song: player?.currentSong, trackKey: trackKey, lines: session?.lines ?? [],
                subLines: translation.subLines,
                artworkUrl: player?.currentSong?.thumbnailUrl, source: session?.source,
                offsetMs: settings.lyricsOffsetMs)
        }
        // `onDisappear` stops the display link; coming back with nothing else changed (a cover
        // dismissed over the player) has to start it again rather than wait for the next report,
        // and catch up with the engine first.
        .onAppear {
            clock.isRunnable = runnable
            clock.resume()
        }
        .onChange(of: translation.notice) { _, notice in
            guard let notice else { return }
            player?.notice = QueueNotice(message: LyricsStatus.message(for: notice.kind), symbol: nil)
        }
        .onDisappear { clock.stop() }
    }

    private var runnable: Bool {
        chrome.active && scenePhase == .active && (app?.isInForeground ?? true)
    }

    /// Everything the translation is keyed on (Android: `remember(trackId, translationLanguage,
    /// lyrics)`). The whole line list, not a summary of it: another provider's answer for the same
    /// song usually has the same line count and first line but different timings, and the
    /// translation and the strip must follow it.
    private var translationKey: TranslationKey {
        TranslationKey(
            track: trackKey, language: settings.translationLanguage, lines: allowsExport ? session?.lines : nil,
            session: session.map(ObjectIdentifier.init))
    }

    private struct TranslationKey: Equatable {
        var track: String
        var language: String
        var lines: [LyricLine]?
        var session: ObjectIdentifier?
    }

    /// Everything the pick mode's lines and card are keyed on (Android's
    /// `LaunchedEffect(song.videoId, lines)` and the artwork the card carries).
    private struct ShareKey: Equatable {
        var song: Song?
        var source: LyricsSource?
        var lines: [LyricLine]
        var subLines: [LyricLine]?
        var artworkUrl: String?
        var offsetMs: Int
    }

    private var shareKey: ShareKey {
        ShareKey(
            song: player?.currentSong, source: session?.source, lines: session?.lines ?? [],
            subLines: translation.subLines,
            artworkUrl: player?.currentSong?.thumbnailUrl, offsetMs: settings.lyricsOffsetMs)
    }

    private var ownLookupKey: String {
        guard injectedSession == nil, ownSession != nil, let player, let song = player.currentSong else { return "" }
        return "\(song.videoId)|\(player.duration > 0)|\(settings.syncedLyrics)|\(settings.lyricsSources.count)"
    }

    /// The panel on its own does the player's lookup (the same inputs MainViewModel uses).
    private func loadOwnLookup() {
        guard injectedSession == nil, let session = ownSession, let player else { return }
        guard let song = player.currentSong else { return session.reset() }
        let durationMs = player.duration > 0 ? Int(player.duration * 1_000) : song.durationMillis
        session.load(
            LyricsTrack(
                videoId: song.videoId, title: song.title, artist: song.artist, album: song.albumName,
                durationMs: durationMs, localFileURL: PlaybackSourceFactory.localFileURL(of: song)),
            preferences: LyricsPreferences(settings: settings)
        )
    }

    /// Tapping a line lands on it with the listener's offset applied.
    func seek(to lineTimeMs: Int) {
        guard let player else { return }
        let target = LyricsOffset.seekTarget(lineTimeMs: lineTimeMs, offsetMs: settings.lyricsOffsetMs)
        Haptics.shared.play(.select)
        player.seek(to: Double(target) / 1_000)
        clock.report(positionMs: lineTimeMs, isPlaying: player.isPlaying)
    }
}

/// Feeds the player's position reports into a lyric clock (the panel's and the strip's). Its own
/// view so the 4×-a-second position tick re-renders this and nothing else. It also hands the
/// clock a direct line to the player, so the clock can re-sync the moment frames resume instead
/// of waiting for the next report to come through SwiftUI.
struct LyricClockFeed: View {
    let player: PlayerController
    let clock: LyricFrameClock
    let offsetMs: Int
    let trackKey: String

    var body: some View {
        let position = LyricsOffset.adjustedPosition(positionMs: Int(player.position * 1_000), offsetMs: offsetMs)
        let playing = player.isPlaying
        Color.clear
            .onChange(of: trackKey, initial: true) {
                connect()
                clock.reset(positionMs: position, isPlaying: playing)
            }
            .onChange(of: position) { clock.report(positionMs: position, isPlaying: playing) }
            .onChange(of: playing) { clock.report(positionMs: position, isPlaying: playing) }
            .onChange(of: offsetMs) {
                connect()
                clock.reset(positionMs: position, isPlaying: playing)
            }
            .onAppear { connect() }
            .accessibilityHidden(true)
    }

    private func connect() {
        let offset = offsetMs
        clock.source = { [weak player] in
            guard let player else { return (0, false) }
            return (
                LyricsOffset.adjustedPosition(positionMs: Int(player.position * 1_000), offsetMs: offset),
                player.isPlaying
            )
        }
    }
}

/// The panel proper, fed with plain values so it can be hosted without a player (tests, previews,
/// the debug screens).
struct LyricsPanelContent: View {
    let lines: [LyricLine]
    /// Romanized or translated copies of `lines`, index for index, drawn small under each line.
    let subLines: [LyricLine]?
    /// Whether the lookup for this track is still out.
    let looking: Bool
    let trackKey: String
    let clock: LyricFrameClock
    let isPlaying: Bool
    let translation: LyricsTranslationController
    let onSeek: (Int) -> Void
    var allowsExport = true
    var attribution: LyricsAttribution?

    @Environment(AppSettings.self) private var settings
    @Environment(\.lyricsPanelChrome) var chrome
    @Environment(\.accessibilityReduceMotion) var systemReduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(LyricsShareController.self) var share: LyricsShareController?
    @Environment(PlayerController.self) var player: PlayerController?
    @State var model = LyricsPanelModel()

    var body: some View {
        let picking = allowsExport && (share?.picking ?? false)
        ZStack(alignment: .bottom) {
            if lines.isEmpty {
                emptyState
            } else {
                LyricsList(
                    model: model,
                    subLines: subLines,
                    trackKey: trackKey,
                    clock: clock,
                    playing: isPlaying && chrome.active,
                    blurEnabled: settings.lyricsBlur && !settings.reduceDynamicBlur,
                    glowing: !reduceMotion && !settings.reduceDynamicBlur && settings.lyricsBlur,
                    rises: !reduceMotion,
                    letterByLetter: settings.letterByLetterLyrics,
                    reduceMotion: reduceMotion,
                    systemReduceMotion: systemReduceMotion,
                    particleTrigger: reduceMotion ? 0 : translation.transition,
                    picking: picking,
                    picks: share?.picks ?? [],
                    canPick: allowsExport && share != nil,
                    onPick: { refused(share?.pick($0) ?? false) },
                    onToggle: { refused(share?.toggle($0) ?? false) },
                    onSeek: onSeek,
                    attribution: attribution
                )
            }
            if allowsExport {
                LyricsTranslationDiscs(
                    translation: translation, hasLyrics: !lines.isEmpty,
                    shown: chrome.active && chrome.controlsOpen && !picking)
            }
            // The bar arrives and leaves without a transition of its own: it is an instruction over
            // the words, and one that has to be legible the instant it is on.
            if let share, picking {
                LyricsPickBar(
                    shareEnabled: share.canShare,
                    onCancel: { share.cancel() },
                    onShare: { share.share() })
            }
        }
        .onChange(of: lines, initial: true) {
            model.setLines(lines)
            model.update(positionMs: clock.positionMs)
        }
        .onAppear {
            let panel = model
            clock.onTick = { [weak panel] position in panel?.update(positionMs: position) }
            model.update(positionMs: clock.positionMs)
        }
        // A container: without this the identifier lands on every child and hides theirs.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics.panel")
    }

    /// Either setting turns off the glow, the particles and the sub-lyric reveal. Only iOS's own
    /// Reduce Motion changes how the page moves: Android's "Reduce animation" leaves the scroll,
    /// fades, blur and scale running, and iOS's setting swaps the travel for a short ease.
    var reduceMotion: Bool { settings.reduceAnimation || systemReduceMotion }

    /// A line that will not fit on the card says so for itself, the way every other refusal in this
    /// player is worded (Android's `showMessage`). The bar is not the place to say it: it is two
    /// buttons over somebody's words, and a line that stays dim is the answer.
    private func refused(_ refused: Bool) {
        guard refused else { return }
        player?.notice = QueueNotice(message: tr(.lyricsSharePickLimit), symbol: nil)
    }

    @ViewBuilder
    private var emptyState: some View {
        Group {
            // "None" is a finding, and only worth reporting once the lookup has come back with it.
            if looking {
                LyricsSkeleton()
                    .accessibilityHidden(true)
            } else {
                Text(tr(.noLyricsForTrack))
                    .font(.headline)
                    .foregroundStyle(.white.opacity(AppTheme.foregroundOpacity(0.6, contrast: colorSchemeContrast)))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("lyrics.empty")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .onTapGesture { if !chrome.controlsOpen { chrome.onRevealControls() } }
    }
}
