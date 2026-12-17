import BitChordCore
import Foundation
import Integrations
import Playback
import Replay
import StreamResolution
import UIKit
import WidgetKit

// What PlaybackService.kt did alongside playing: scrobbling, Discord presence, the Replay listening
// record, YouTube Music history pings and the widget. Each one listens to PlayerController.

/// Last.fm and ListenBrainz: "now playing", then a scrobble once enough of the track has played
/// (ScrobbleTracker's timing rules).
@MainActor
final class ScrobblingObserver: PlaybackEventObserver {
    private let settings: AppSettings
    private let session: URLSession
    private let outbox: ScrobbleOutbox
    private let current: @MainActor @Sendable () -> ScrobbleSession
    private var changes: ChangeTracker?
    private var retry: Task<Void, Never>?
    private var tracker: ScrobbleTracker?
    private var started: (date: Date, listener: String?, token: String)?

    init(
        settings: AppSettings, session: URLSession = BitChordHTTP.session,
        store: JSONFileStore = .applicationSupport("Scrobbles"),
        listener: @escaping @MainActor () -> String? = { "local" },
        online: @escaping @MainActor () -> Bool = { true }
    ) {
        self.settings = settings
        self.session = session
        outbox = ScrobbleOutbox(store: store, session: session)
        current = { ScrobbleSession(listener: listener(), online: online(), settings: settings) }
        changes = ChangeTracker.track(current) { [weak self] _ in
            Task { await self?.flush() }
        }
    }

    /// While iOS allows execution, wake at the next deadline. Relaunch, a profile change or
    /// reconnection also checks the persisted deadlines, even if playback hasn't resumed.
    func flush() async {
        retry?.cancel()
        do {
            guard let delay = try await outbox.drain(current: current) else { return }
            schedule(after: delay)
        } catch {
            TrackLog.d("Scrobbling", "Could not update pending listens: \(error)")
            schedule(after: 30)
        }
    }

    private func schedule(after delay: TimeInterval) {
        retry?.cancel()
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.retry = nil
            await self?.flush()
        }
    }

    func playback(
        didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool,
        previousPositionMs: Int64
    ) {
        if let previous, previousListened {
            playbackQueueEnded(previous, positionMs: previousPositionMs)
        } else {
            playbackDidStop()
        }
        if isPlaying { start(song, durationMs: durationMs) }
    }

    func playbackQueueEnded(_ song: Song, positionMs: Int64) {
        if let started, !started.token.isEmpty,
            started.token == settings.listenBrainzToken, settings.listenBrainzEnabled,
            started.listener == current().listener
        {
            let start = Int64(started.date.timeIntervalSince1970 * 1000)
            let state = current()
            let primary = settings.listenBrainzPrimaryArtistOnly
            Task {
                do {
                    try await outbox.enqueue(
                        song, startMs: start, endMs: start + max(positionMs, 0),
                        primaryArtistOnly: primary, for: state)
                    await flush()
                } catch {
                    TrackLog.d("Scrobbling", "Could not save ListenBrainz listen: \(error)")
                }
            }
        }
        playbackDidStop()
    }

    private func start(_ song: Song, durationMs: Int64) {
        let state = current()
        guard let listener = state.listener else { return }
        let date = Date()
        let token = settings.listenBrainzEnabled ? settings.listenBrainzToken : ""
        started = (date, listener, token)
        if !token.isEmpty, state.online {
            let primary = settings.listenBrainzPrimaryArtistOnly
            let client = ListenBrainzClient(session: session)
            Task { await client.submitPlayingNow(token: token, song: song, positionMs: 0, primaryArtistOnly: primary) }
        }
        guard settings.lastfmEnabled, !settings.lastfmSessionKey.isEmpty else { return }
        let config = LastFMConfiguration.resolved(settings: settings)
        let timing = ScrobbleTracker.Configuration(
            minDurationSeconds: settings.scrobbleMinDuration,
            delayPercent: Double(settings.scrobbleDelayPercent),
            maxDelaySeconds: settings.scrobbleDelaySeconds,
            useNowPlaying: settings.lastfmNowPlaying && state.online,
            usePrimaryArtistOnly: settings.lastfmPrimaryArtistOnly)
        // Bind each countdown to the listener and provider session at first play. A pause or a
        // delayed callback from the preceding song must never reassign that play to someone else.
        let tracker = ScrobbleTracker(
            configuration: timing,
            nowPlaying: { [weak self] event in
                await self?.nowPlaying(event, listener: listener, config: config)
            },
            scrobble: { [weak self] event in
                await self?.finish(event, listener: listener, config: config)
            })
        self.tracker = tracker
        Task { await tracker.noteStarted(song: song, durationMs: durationMs > 0 ? durationMs : nil, at: date) }
    }

    private func nowPlaying(_ event: ScrobbleTracker.ScrobbleEvent, listener: String, config: LastFMConfiguration) async
    {
        let state = current()
        guard state.listener == listener, state.online, settings.lastfmEnabled, settings.lastfmNowPlaying,
            config == LastFMConfiguration.resolved(settings: settings)
        else { return }
        try? await LastFMClient(configuration: config, session: session).updateNowPlaying(
            artist: event.artist, track: event.title, album: event.album, durationSeconds: event.durationSeconds)
    }

    private func finish(_ event: ScrobbleTracker.ScrobbleEvent, listener: String, config: LastFMConfiguration) async {
        let state = current()
        guard state.listener == listener, config == LastFMConfiguration.resolved(settings: settings) else { return }
        do {
            try await outbox.enqueue(event, for: state)
            await flush()
        } catch {
            TrackLog.d("Scrobbling", "Could not save Last.fm listen: \(error)")
        }
    }

    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {
        if isPlaying, started == nil {
            start(song, durationMs: durationMs)
        } else if let tracker {
            Task {
                await tracker.notePlayingChanged(
                    isPlaying: isPlaying, song: song, durationMs: durationMs > 0 ? durationMs : nil)
            }
        }
    }

    func playbackDidStop() {
        if let tracker { Task { await tracker.noteStopped() } }
        tracker = nil
        started = nil
    }
}

/// Discord Rich Presence while playing (only while audio keeps the app alive: iOS suspends the
/// gateway socket otherwise, PORTING.md §4).
@MainActor
final class DiscordPresenceObserver: PlaybackEventObserver {
    @MainActor
    private struct SettingsSnapshot: Equatable {
        let enabled: Bool
        let token: String
        let useDetails: Bool
        let status: String
        let activityType: String
        let activityName: String
        let button1Text: String
        let button1Visible: Bool
        let button2Text: String
        let button2Visible: Bool
        let showAudioQuality: Bool

        init(_ settings: AppSettings) {
            enabled = settings.discordRpcEnabled
            token = settings.discordToken
            useDetails = settings.discordUseDetails
            status = settings.discordStatus
            activityType = settings.discordActivityType
            activityName = settings.discordActivityName
            button1Text = settings.discordButton1Text
            button1Visible = settings.discordButton1Visible
            button2Text = settings.discordButton2Text
            button2Visible = settings.discordButton2Visible
            showAudioQuality = settings.discordShowAudioQuality
        }
    }

    private let settings: AppSettings
    private var client: DiscordPresenceClient?
    private var clientToken: String?
    private let speed: () -> Float
    /// What the decoder measured for a track, once it has; nil while the figures on hand would be
    /// another track's (Android's `NerdStats.current`).
    private let stats: (Song) -> PlaybackStats?
    private let makeClient: (String) -> DiscordPresenceClient
    private var latestPlayback: (song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool)?
    private var pendingTask: Task<Void, Never>?
    private var changes: ChangeTracker?

    init(
        settings: AppSettings,
        speed: @escaping () -> Float,
        stats: @escaping (Song) -> PlaybackStats?,
        makeClient: @escaping (String) -> DiscordPresenceClient = { DiscordPresenceClient(token: $0) }
    ) {
        self.settings = settings
        self.speed = speed
        self.stats = stats
        self.makeClient = makeClient
        self.changes = ChangeTracker.track(
            { SettingsSnapshot(settings) },
            initial: false,
            apply: { [weak self] _ in
                self?.handleSettingsChanged()
            }
        )
    }

    private func tearDownClient() {
        guard let existing = client else { return }
        client = nil
        clientToken = nil
        existing.beginTeardown()
        Task {
            await existing.clear()
            await existing.close()
        }
    }

    private func disableOrLogoutCleanup() {
        pendingTask?.cancel()
        pendingTask = nil
        publishedKey = nil
        publishedLine = nil
        publishedSnapshot = nil
        tearDownClient()
    }

    private func activeClient() -> DiscordPresenceClient? {
        guard settings.discordRpcEnabled, !settings.discordToken.isEmpty else {
            disableOrLogoutCleanup()
            return nil
        }
        if client != nil, clientToken != settings.discordToken {
            tearDownClient()
        }
        if client == nil {
            client = makeClient(settings.discordToken)
            clientToken = settings.discordToken
        }
        return client
    }

    private func handleSettingsChanged() {
        guard settings.discordRpcEnabled, !settings.discordToken.isEmpty else {
            disableOrLogoutCleanup()
            return
        }
        if client != nil, clientToken != settings.discordToken {
            pendingTask?.cancel()
            pendingTask = nil
            publishedKey = nil
            publishedLine = nil
            publishedSnapshot = nil
            tearDownClient()
        }
        guard let latest = latestPlayback else { return }
        let snapshot = SettingsSnapshot(settings)
        if latest.isPlaying {
            guard
                publishedSnapshot != snapshot
                    || publishedKey != "\(settings.discordToken)\u{1F}\(latest.song.videoId)"
            else { return }
            publish(
                latest.song, positionMs: latest.positionMs, durationMs: latest.durationMs,
                isPlaying: true)
        } else if client != nil {
            publish(
                latest.song, positionMs: latest.positionMs, durationMs: latest.durationMs,
                isPlaying: false)
        }
    }

    /// The sleeve's hover line: a premium format, when "Show audio quality" is on (Android
    /// `discordAudioQualityLine(NerdStats.current.value)` behind the same switch).
    private func qualityLine(for song: Song) -> String? {
        DiscordCard.audioQualityLine(stats(song), enabled: settings.discordShowAudioQuality)
    }

    func options(for song: Song) -> DiscordPresenceOptions {
        DiscordPresenceOptions(
            useDetails: settings.discordUseDetails,
            status: settings.discordStatus,
            button1Text: settings.discordButton1Text,
            button1Visible: settings.discordButton1Visible,
            button2Text: settings.discordButton2Text,
            button2Visible: settings.discordButton2Visible,
            activityType: settings.discordActivityType,
            activityName: settings.discordActivityName,
            audioQuality: qualityLine(for: song)
        )
    }

    /// The track (under which token) the card was last set for, so a progress tick can tell that
    /// Discord was switched on, or signed into, mid-song and publish then rather than at the next
    /// track change.
    private var publishedKey: String?
    /// The quality line that card carried, so a stats sample arriving after the track started (or
    /// the switch being flipped) can send it again — but only when the line actually differs, since
    /// Discord rate-limits presence updates (Android re-pushes on a changed line alone).
    private var publishedLine: String?
    /// The settings snapshot for which the active playing track was last published, so a deferred
    /// `ChangeTracker` turn does not cancel and republish an identical presence.
    private var publishedSnapshot: SettingsSnapshot?

    private func publish(_ song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        pendingTask?.cancel()
        pendingTask = nil
        guard let client = activeClient() else {
            publishedKey = nil
            publishedLine = nil
            publishedSnapshot = nil
            return
        }
        let options = self.options(for: song)
        publishedKey = isPlaying ? "\(clientToken ?? "")\u{1F}\(song.videoId)" : nil
        publishedLine = isPlaying ? options.audioQuality : nil
        publishedSnapshot = isPlaying ? SettingsSnapshot(settings) : nil
        let rate = Double(speed())
        pendingTask = Task {
            guard !Task.isCancelled else { return }
            if isPlaying {
                await client.updateSong(
                    song, currentPositionMs: positionMs, durationMs: durationMs,
                    playbackSpeed: rate, options: options)
            } else {
                await client.clear()
            }
        }
    }

    func playback(
        didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool,
        previousPositionMs: Int64
    ) {
        latestPlayback = (song, 0, durationMs, isPlaying)
        publish(song, positionMs: 0, durationMs: durationMs, isPlaying: isPlaying)
    }

    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {
        latestPlayback = (song, positionMs, durationMs, isPlaying)
        publish(song, positionMs: positionMs, durationMs: durationMs, isPlaying: isPlaying)
    }

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        latestPlayback = (song, positionMs, durationMs, isPlaying)
        guard settings.discordRpcEnabled, !settings.discordToken.isEmpty else {
            disableOrLogoutCleanup()
            return
        }
        // Cheap on every tick: only a card that isn't up for this track under this token, or whose
        // quality line has changed since it went out, is sent.
        guard isPlaying,
            publishedKey != "\(settings.discordToken)\u{1F}\(song.videoId)"
                || publishedLine != qualityLine(for: song)
                || clientToken != settings.discordToken
        else { return }
        publish(song, positionMs: positionMs, durationMs: durationMs, isPlaying: true)
    }

    func playbackDidStop() {
        latestPlayback = nil
        pendingTask?.cancel()
        pendingTask = nil
        publishedKey = nil
        publishedLine = nil
        publishedSnapshot = nil
        guard settings.discordRpcEnabled, !settings.discordToken.isEmpty else {
            tearDownClient()
            return
        }
        guard let client else { return }
        pendingTask = Task {
            guard !Task.isCancelled else { return }
            await client.clear()
        }
    }

    /// Reconnects and reconciles the Discord gateway on foreground return. iOS suspends sockets
    /// when the app backgrounds without active audio playback (we do not keep background tasks open
    /// for Rich Presence), so a suspended socket may need a wake-up.
    func reconcileForeground() {
        guard settings.discordRpcEnabled, !settings.discordToken.isEmpty else {
            disableOrLogoutCleanup()
            return
        }
        pendingTask?.cancel()
        pendingTask = nil
        if let latest = latestPlayback, latest.isPlaying {
            guard let client = activeClient() else { return }
            let options = self.options(for: latest.song)
            publishedKey = "\(clientToken ?? "")\u{1F}\(latest.song.videoId)"
            publishedLine = options.audioQuality
            publishedSnapshot = SettingsSnapshot(settings)
            let rate = Double(speed())
            pendingTask = Task {
                guard !Task.isCancelled else { return }
                await client.updateSong(
                    latest.song, currentPositionMs: latest.positionMs, durationMs: latest.durationMs,
                    playbackSpeed: rate, options: options)
            }
        } else if client != nil {
            guard let client = activeClient() else { return }
            publishedKey = nil
            publishedLine = nil
            publishedSnapshot = nil
            pendingTask = Task {
                guard !Task.isCancelled else { return }
                await client.wakeUp()
                guard !Task.isCancelled else { return }
                await client.clear()
            }
        }
    }
}

/// The device's own listening record behind Replay.
@MainActor
final class ReplayObserver: PlaybackEventObserver {
    private let recorder: ReplayListeningRecorder
    private let enrichment: ReplayEnrichment

    init(recorder: ReplayListeningRecorder, enrichment: ReplayEnrichment) {
        self.recorder = recorder
        self.enrichment = enrichment
    }

    /// One tick, with whatever the lookups have found about the track, and the artists it
    /// queued looked up in the background.
    private func sample(_ song: Song, durationMs: Int64) {
        recorder.onSample(enrichment.enriched(song), durationMs: durationMs)
        enrichment.drainArtistsIfNeeded()
    }

    func playback(
        didStart song: Song, durationMs: Int64, isPlaying: Bool, previous: Song?, previousListened: Bool,
        previousPositionMs: Int64
    ) {
        // Anchors the new track; the next sample starts counting it.
        if isPlaying { sample(song, durationMs: durationMs) } else { recorder.onStopped() }
    }

    func playback(progress song: Song, positionMs: Int64, durationMs: Int64, isPlaying: Bool) {
        if isPlaying { sample(song, durationMs: durationMs) }
    }

    func playback(didChangePlaying isPlaying: Bool, song: Song, positionMs: Int64, durationMs: Int64) {
        if isPlaying { sample(song, durationMs: durationMs) } else { recorder.onStopped() }
    }

    func playbackDidStop() { recorder.onStopped() }
}
