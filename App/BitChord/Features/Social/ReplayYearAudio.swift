import AVFoundation
import AudioCache
import BitChordCore
import Foundation
import PlaybackPolicy
import Replay
import Sources
import os

// Ports Android's ui/replay/year/ReplayYearAudio.kt with strict isolation from main playback:
// - Uses two private AVPlayer instances for clip crossfades (never touches PlayerController,
//   the main queue, listening history, Replay stats, scrobbling, or Automix).
// - Enforces YearHighlights.clipLengthMs (up to 15 s, stopping cleanly at track end).
// - Uses YearStoryPlaybackGuard so late clip loads/completions after exit, slide change,
//   interruption, or a newer user playback command are discarded and never override newer playback.

/// A resolved audio clip ready for the isolated annual Replay deck.
struct YearClipAsset: Sendable {
    private let assetBox: UncheckedSendableBox<AVAsset>
    var asset: AVAsset { assetBox.value }
    /// Known track duration in milliseconds, when available.
    let durationMs: Int?

    init(url: URL, durationMs: Int? = nil) {
        self.assetBox = UncheckedSendableBox(AVURLAsset(url: url))
        self.durationMs = durationMs
    }

    init(asset: AVAsset, durationMs: Int? = nil) {
        self.assetBox = UncheckedSendableBox(asset)
        self.durationMs = durationMs
    }
}

/// Resolves a playable asset for a clip song, returning nil when missing or ineligible (silent card).
typealias YearClipAssetResolver = @Sendable (Song) async -> YearClipAsset?

/// Dual-deck isolated clip player for annual Replay stories.
@MainActor
final class YearClipPlayer {
    static let crossfadeSteps = 8
    static let crossfadeDurationNs: UInt64 = 320_000_000

    private let resolver: YearClipAssetResolver
    private let deckA: AVPlayer
    private let deckB: AVPlayer
    private var activeIsA = true

    private var loadTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var fadeTask: Task<Void, Never>?
    private var activeTicket: YearClipTicket?
    private var remainingClipMs = 0
    private var clipPlayStartedAt: ContinuousClock.Instant?
    private var playbackCommandObserverId: UUID?
    private weak var observedMainPlayer: PlayerController?
    private let interruptionObserver = OSAllocatedUnfairLock<UncheckedSendableBox<NSObjectProtocol>?>(initialState: nil)

    private(set) var guardState = YearStoryPlaybackGuard()
    private(set) var activeVideoId: String?
    private(set) var isClipPlaying = false
    private(set) var muted = false
    private(set) var held = false
    private(set) var appliedClipCount = 0
    private(set) var discardedLateClipCount = 0
    private(set) var lastAppliedClipLengthMs: Int?
    private(set) var lastAppliedStartMs: Int?

    var activeDeckVolume: Float { activeDeck.volume }
    var remainingClipDurationMs: Int { currentRemainingClipMs() }

    init(resolver: @escaping YearClipAssetResolver) {
        self.resolver = resolver
        self.deckA = AVPlayer()
        self.deckB = AVPlayer()
        self.deckA.automaticallyWaitsToMinimizeStalling = true
        self.deckB.automaticallyWaitsToMinimizeStalling = true
    }

    deinit {
        if let box = interruptionObserver.withLock({
            defer { $0 = nil }
            return $0
        }) {
            NotificationCenter.default.removeObserver(box.value)
        }
    }

    /// Builds an AVURLAsset for an online stream preserving headers, MIME type, and custom
    /// `bitchord-hls://` playlist loading (mirroring `PlaybackSourceFactory`).
    nonisolated static func streamAsset(for stream: ResolvedStream) -> AVURLAsset {
        if SourcePlaylistLoader.handles(stream.url) {
            var options: [String: Any] = [:]
            if !stream.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = stream.headers }
            let asset = AVURLAsset(url: stream.url, options: options)
            SourcePlaylistLoader.shared.attach(to: asset)
            return asset
        }
        return PlaybackSourceFactory.plainAsset(for: stream)
    }

    /// Standard live clip resolver backed by local files, downloads, audio cache, or a read-only
    /// stream URL — never touching the main player's engine or queue.
    static func liveResolver(sources: PlaybackSourceFactory) -> YearClipAssetResolver {
        { song in
            let videoId = song.videoId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !videoId.isEmpty else { return nil }
            let durationMs = song.durationMillis > 0 ? Int(song.durationMillis) : nil

            if let localURL = await MainActor.run(body: { PlaybackSourceFactory.localFileURL(of: song) }),
                FileManager.default.fileExists(atPath: localURL.path)
            {
                return YearClipAsset(url: localURL, durationMs: durationMs)
            }
            if let saved = await MainActor.run(body: { sources.savedFile(song) }),
                FileManager.default.fileExists(atPath: saved.url.path)
            {
                return YearClipAsset(url: saved.url, durationMs: durationMs)
            }
            if let cache = await MainActor.run(body: { sources.cache }) {
                let renditions = await cache.renditions(ofTrack: videoId)
                if let complete = renditions.first(where: \.isComplete) {
                    let asset = await MainActor.run {
                        cache.makeAsset(for: complete.key, source: nil)
                    }
                    return YearClipAsset(asset: asset, durationMs: durationMs)
                }
            }
            guard ReplayHighlights.isYouTubeId(videoId) else { return nil }
            let isOffline = await MainActor.run { sources.isOffline() }
            guard !isOffline else { return nil }
            let (resolver, request) = await MainActor.run { (sources.resolver, sources.request()) }
            guard let stream = try? await resolver.resolveStream(for: song, request: request) else {
                return nil
            }
            return YearClipAsset(asset: Self.streamAsset(for: stream), durationMs: durationMs)
        }
    }

    /// Begins an annual story session: captures prior main playback without mutating the queue,
    /// pauses main playback if it was playing, and subscribes to user playback & audio interruptions.
    func beginStory(with mainPlayer: PlayerController?) {
        removeObservers(from: mainPlayer)
        let snapshot = mainPlayer?.captureAnnualStorySnapshot()
        let shouldPauseMain = guardState.beginStory(snapshot: snapshot)
        if shouldPauseMain {
            mainPlayer?.pauseForAnnualStory()
        }
        observedMainPlayer = mainPlayer
        if let mainPlayer {
            playbackCommandObserverId = mainPlayer.addUserPlaybackCommandObserver { [weak self] in
                self?.handleUserPlaybackTakeover()
            }
        }
        let token = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = typeValue.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            Task { @MainActor [weak self] in
                guard let self, let type else { return }
                switch type {
                case .began:
                    self.handleAudioInterruption(began: true)
                case .ended:
                    self.handleAudioInterruption(began: false)
                @unknown default:
                    break
                }
            }
        }
        let box = UncheckedSendableBox(token)
        let previous = interruptionObserver.withLock { state -> UncheckedSendableBox<NSObjectProtocol>? in
            let prev = state
            state = box
            return prev
        }
        if let previous {
            NotificationCenter.default.removeObserver(previous.value)
        }
    }

    /// Loads and starts the clip for `slide` on an isolated deck, or falls back silently if the song
    /// is missing/ineligible or muted. Returns the in-flight load task so tests can await deterministically.
    @discardableResult
    func play(song: Song?, slide: YearSlide, highlightStartMs: Int64) -> Task<Void, Never>? {
        cancelClipTasks()
        guard let song else {
            guardState.invalidateClips()
            silenceActiveDeck()
            return nil
        }
        guard let ticket = guardState.issueClipRequest(for: slide) else {
            silenceActiveDeck()
            return nil
        }
        let targetStartMs = Int(YearHighlights.clipStartMs(highlightStartMs: highlightStartMs, slide: slide))
        let songDurationMs = song.durationMillis > 0 ? Int(song.durationMillis) : nil
        let resolve = resolver
        let task = Task { [weak self] in
            var resolved = await resolve(song)
            if let clip = resolved, clip.durationMs == nil, songDurationMs == nil {
                if let assetDurationMs = await Self.loadAssetDurationMs(clip.asset) {
                    resolved = YearClipAsset(asset: clip.asset, durationMs: assetDurationMs)
                }
            }
            await MainActor.run {
                self?.applyResolvedClip(
                    resolved,
                    song: song,
                    ticket: ticket,
                    startMs: targetStartMs,
                    fallbackDurationMs: songDurationMs)
            }
        }
        loadTask = task
        return task
    }

    func setHeld(_ held: Bool) {
        guard self.held != held else { return }
        self.held = held
        if held {
            pauseActiveClipPlayback()
        } else {
            resumeActiveClipPlaybackIfEligible()
        }
    }

    func setMuted(_ muted: Bool) {
        guard self.muted != muted else { return }
        self.muted = muted
        standbyDeck.volume = 0
        if muted {
            pauseActiveClipPlayback()
            activeDeck.volume = 0
        } else {
            resumeActiveClipPlaybackIfEligible()
        }
    }

    /// Called when main playback receives a new user command while the annual story is open.
    func handleUserPlaybackTakeover() {
        guardState.noteUserPlaybackCommand()
        cancelClipTasks()
        stopBothDecks()
    }

    /// Called on AVAudioSession interruption notifications (and directly in tests).
    func handleAudioInterruption(began: Bool) {
        guardState.noteAudioInterruption(began: began)
        if began {
            loadTask?.cancel()
            loadTask = nil
            pauseActiveClipPlayback()
        }
    }

    /// Ends the annual story, tearing down isolated clip decks and restoring main playback ONLY if
    /// no newer user playback command superseded it.
    func endStory(with mainPlayer: PlayerController?) {
        cancelClipTasks()
        stopBothDecks()
        removeObservers(from: mainPlayer)
        if let snapshot = guardState.endStory() {
            mainPlayer?.restoreAnnualStorySnapshot(snapshot)
        }
    }

    // MARK: - Private

    private func removeObservers(from mainPlayer: PlayerController?) {
        if let id = playbackCommandObserverId {
            (observedMainPlayer ?? mainPlayer)?.removeUserPlaybackCommandObserver(id)
            playbackCommandObserverId = nil
        }
        observedMainPlayer = nil
        if let box = interruptionObserver.withLock({
            defer { $0 = nil }
            return $0
        }) {
            NotificationCenter.default.removeObserver(box.value)
        }
    }

    private var activeDeck: AVPlayer { activeIsA ? deckA : deckB }
    private var standbyDeck: AVPlayer { activeIsA ? deckB : deckA }

    private func applyResolvedClip(
        _ resolved: YearClipAsset?,
        song: Song,
        ticket: YearClipTicket,
        startMs: Int,
        fallbackDurationMs: Int?
    ) {
        guard guardState.shouldApplyClipCompletion(ticket) else {
            discardedLateClipCount += 1
            return
        }
        guard let resolved else {
            silenceActiveDeck()
            return
        }
        let durationMs = resolved.durationMs ?? fallbackDurationMs ?? 0
        let clipLengthMs: Int
        if durationMs > 0 {
            let clamped = YearHighlights.clipLengthMs(startMs: startMs, durationMs: durationMs)
            guard clamped > 0 else {
                silenceActiveDeck()
                return
            }
            clipLengthMs = clamped
        } else {
            clipLengthMs = YearHighlights.maxClipLengthMs
        }

        let incoming = standbyDeck
        let outgoing = activeDeck
        let item = AVPlayerItem(asset: resolved.asset)
        incoming.replaceCurrentItem(with: item)
        incoming.volume = 0
        let seekTime = CMTime(value: CMTimeValue(max(0, startMs)), timescale: 1_000)
        incoming.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero)

        activeIsA.toggle()
        activeVideoId = song.videoId
        activeTicket = ticket
        remainingClipMs = clipLengthMs
        clipPlayStartedAt = nil
        appliedClipCount += 1
        lastAppliedStartMs = max(0, startMs)
        lastAppliedClipLengthMs = clipLengthMs

        if !muted && !held {
            incoming.play()
            isClipPlaying = true
            clipPlayStartedAt = .now
            startCrossfade(incoming: incoming, outgoing: outgoing, ticket: ticket)
            scheduleClipStop(afterMs: clipLengthMs, ticket: ticket)
        } else {
            outgoing.pause()
            outgoing.volume = 0
            outgoing.replaceCurrentItem(with: nil)
            incoming.volume = muted ? 0 : 1
            isClipPlaying = false
        }
    }

    private func pauseActiveClipPlayback() {
        fadeTask?.cancel()
        fadeTask = nil
        stopTask?.cancel()
        stopTask = nil
        remainingClipMs = currentRemainingClipMs()
        clipPlayStartedAt = nil
        activeDeck.pause()
        standbyDeck.pause()
        standbyDeck.volume = 0
        isClipPlaying = false
    }

    private func resumeActiveClipPlaybackIfEligible() {
        guard !isClipPlaying, !held, !muted, activeVideoId != nil, let ticket = activeTicket,
            guardState.shouldApplyClipCompletion(ticket), remainingClipMs > 0
        else {
            return
        }
        standbyDeck.pause()
        standbyDeck.volume = 0
        activeDeck.volume = 1
        activeDeck.play()
        isClipPlaying = true
        clipPlayStartedAt = .now
        scheduleClipStop(afterMs: remainingClipMs, ticket: ticket)
    }

    private func currentRemainingClipMs() -> Int {
        guard let started = clipPlayStartedAt else { return remainingClipMs }
        let elapsed = started.duration(to: .now)
        let elapsedMs =
            Int(elapsed.components.seconds) * 1_000
            + Int(elapsed.components.attoseconds / 1_000_000_000_000_000)
        return max(0, remainingClipMs - max(0, elapsedMs))
    }

    private static func loadAssetDurationMs(_ asset: AVAsset) async -> Int? {
        guard let duration = try? await asset.load(.duration), duration.isNumeric else { return nil }
        let seconds = CMTimeGetSeconds(duration)
        guard seconds.isFinite, seconds > 0 else { return nil }
        return Int((seconds * 1_000).rounded())
    }

    private func startCrossfade(incoming: AVPlayer, outgoing: AVPlayer, ticket: YearClipTicket) {
        fadeTask?.cancel()
        fadeTask = Task { [weak self] in
            let stepNs = Self.crossfadeDurationNs / UInt64(Self.crossfadeSteps)
            for step in 1...Self.crossfadeSteps {
                try? await Task.sleep(nanoseconds: stepNs)
                guard let self, !Task.isCancelled, !self.held, self.guardState.shouldApplyClipCompletion(ticket) else {
                    outgoing.pause()
                    outgoing.volume = 0
                    return
                }
                let progress = Float(step) / Float(Self.crossfadeSteps)
                incoming.volume = self.muted ? 0 : progress
                outgoing.volume = self.muted ? 0 : (1 - progress)
            }
            outgoing.pause()
            outgoing.volume = 0
            outgoing.replaceCurrentItem(with: nil)
        }
    }

    private func scheduleClipStop(afterMs lengthMs: Int, ticket: YearClipTicket) {
        stopTask?.cancel()
        let clampedMs = max(0, min(lengthMs, YearHighlights.maxClipLengthMs))
        stopTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(clampedMs) * 1_000_000)
            guard let self, !Task.isCancelled, !self.held, !self.muted,
                self.guardState.shouldApplyClipCompletion(ticket)
            else { return }
            self.remainingClipMs = 0
            self.clipPlayStartedAt = nil
            self.activeDeck.pause()
            self.isClipPlaying = false
        }
    }

    private func silenceActiveDeck() {
        activeVideoId = nil
        activeTicket = nil
        remainingClipMs = 0
        clipPlayStartedAt = nil
        isClipPlaying = false
        activeDeck.pause()
        activeDeck.volume = 0
    }

    private func stopBothDecks() {
        activeVideoId = nil
        activeTicket = nil
        remainingClipMs = 0
        clipPlayStartedAt = nil
        isClipPlaying = false
        deckA.pause()
        deckA.volume = 0
        deckA.replaceCurrentItem(with: nil)
        deckB.pause()
        deckB.volume = 0
        deckB.replaceCurrentItem(with: nil)
    }

    private func cancelClipTasks() {
        loadTask?.cancel()
        loadTask = nil
        stopTask?.cancel()
        stopTask = nil
        fadeTask?.cancel()
        fadeTask = nil
    }
}
