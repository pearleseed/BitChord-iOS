import BitChordCore
import Canvas
import Foundation
import Observation
import Playback

extension CanvasArtwork {
    func rendition(portrait: Bool) -> Self {
        guard portrait, let tallUrl, !tallUrl.isEmpty, tallUrl != url else { return self }
        var copy = self
        copy.url = tallUrl
        copy.fallbackUrl = url
        copy.tallUrl = nil
        return copy
    }
}

/// The audio handoff owns timing. A decoder can join the dissolve only if its
/// actual layer was ready before the reveal. A poster never counts as ready.
@MainActor
@Observable
final class CanvasMix {
    struct Request: Equatable {
        let id: UInt64
        let song: Song
        let spotifyFirst: Bool
        let spotifyDisabled: Bool
    }

    struct Layer: Identifiable {
        let clip: CanvasArtwork
        let opacity: Double
        let paused: Bool
        let aboveCover: Bool
        var id: String { clip.url }
    }

    /// Android AutoMixArtworkTuning, on the engine's incoming audio clock.
    /// Short overlaps give up the lead time before shortening the dissolve.
    struct Window {
        let startMs: Int
        let durationMs: Int
        let lengthMs: Int

        init(lengthMs: Int, preparedMs: Int) {
            self.lengthMs = max(1, lengthMs)
            let lead = min(max(0, 1500 - preparedMs), max(0, self.lengthMs - 800))
            durationMs = min(2600, self.lengthMs - lead)
            startMs = max(lead, min(600, self.lengthMs - durationMs))
        }

        func reveal(_ audioProgress: Double) -> Double {
            let elapsed = audioProgress * Double(lengthMs) - Double(startMs)
            let t = min(1, max(0, elapsed / Double(durationMs)))
            return 0.75 * t * t * (3 - 2 * t) + 0.25 * t
        }
    }

    let decoders = CanvasDecoderPool()
    private(set) var request: Request?
    private(set) var generation: UInt64?
    private(set) var sealed = false
    private var outgoing: CanvasArtwork?
    private(set) var window: Window?
    private var armedAt: ContinuousClock.Instant?
    private(set) var incoming: CanvasArtwork?
    private var acceptedURL: String?
    private var readySince: [String: ContinuousClock.Instant] = [:]

    func arm(
        _ handoff: TransitionHandoff, song: Song, current: CanvasArtwork?,
        spotifyFirst: Bool, spotifyDisabled: Bool
    ) {
        guard handoff.phase == .armed, handoff.isSmartMix, handoff.id != generation,
            song.videoId == handoff.incomingTrackID, song.canLookUpCanvas
        else { return }
        reset()
        generation = handoff.id
        armedAt = .now
        outgoing = current
        request = Request(id: handoff.id, song: song, spotifyFirst: spotifyFirst, spotifyDisabled: spotifyDisabled)
    }

    func prepare(_ target: Request, lookup: PlayerCanvasLookup) async {
        guard request == target, !Task.isCancelled else { return }
        let clip = await lookup.lookUpCanvas(for: target.song, spotifyFirst: target.spotifyFirst)
        guard !Task.isCancelled, request == target, let clip,
            !(target.spotifyDisabled && clip.source == .spotify)
        else { return }
        incoming = clip
    }

    func display(_ url: String, ready: Bool, at now: ContinuousClock.Instant = .now) {
        if ready {
            if readySince[url] == nil { readySince[url] = now }
        } else {
            readySince[url] = nil
            if acceptedURL == url { acceptedURL = nil }
        }
    }

    /// A layout change can select a different rendition. Only the URL whose
    /// first frame was observed on this surface may be promoted.
    func advance(_ handoff: TransitionHandoff, at now: ContinuousClock.Instant = .now) {
        guard !sealed || generation != handoff.id else { return }
        if generation != handoff.id { reset() }
        generation = handoff.id
        if window == nil {
            let lead = (armedAt ?? now).duration(to: now).components
            let elapsed = Int(lead.seconds * 1000 + lead.attoseconds / 1_000_000_000_000_000)
            window = Window(lengthMs: handoff.lengthMs, preparedMs: max(0, elapsed - handoff.elapsedMs))
            decoders.isMixing = true
        }
        guard let window, handoff.elapsedMs >= window.startMs else { return }
        sealed = true
        request = nil
        if let outgoing, !isDisplayed(outgoing) { self.outgoing = nil }
        guard let incoming else { return }
        let cutoff = now - .milliseconds(50 + min(handoff.elapsedMs, handoff.lengthMs) - window.startMs)
        acceptedURL = [incoming.url, incoming.tallUrl].compactMap { $0 }.first {
            guard let instant = readySince[$0] else { return false }
            return instant <= cutoff
        }
    }

    func isDisplayed(_ clip: CanvasArtwork) -> Bool {
        readySince[clip.url] != nil || clip.tallUrl.flatMap { readySince[$0] } != nil
    }

    func reset() {
        request = nil
        generation = nil
        window = nil
        armedAt = nil
        outgoing = nil
        incoming = nil
        acceptedURL = nil
        sealed = false
        decoders.isMixing = false
    }

    func layers(current: CanvasArtwork?, portrait: Bool, progress audioProgress: Double) -> [Layer] {
        let progress = window?.reveal(audioProgress) ?? audioProgress
        let primary = (window == nil ? current : outgoing)?.rendition(portrait: portrait)
        let standby = incoming?.rendition(portrait: portrait)
        var layers: [Layer] = []
        if let primary, !sealed || readySince[primary.url] != nil {
            let shared = primary.url == standby?.url && (!sealed || acceptedURL == primary.url)
            // A full-screen Spotify video retires to its still before the next cover takes over.
            let retiring = window != nil && !shared && primary.source == .spotify
            let elapsedMs = audioProgress * Double(window?.lengthMs ?? 0)
            layers.append(
                Layer(
                    clip: primary, opacity: retiring ? max(0, 1 - elapsedMs / 700) : 1,
                    paused: sealed && !shared, aboveCover: !sealed || shared))
            if shared { return layers }
        }
        if let standby, !sealed || (standby.url == acceptedURL && standby.source != .spotify) {
            layers.append(
                Layer(
                    clip: standby, opacity: sealed ? progress : 0,
                    paused: !sealed, aboveCover: true))
        }
        return layers
    }
}
