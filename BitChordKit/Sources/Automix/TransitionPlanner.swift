// Ported from Orchard (https://github.com/SFG5453/Orchard), merging its
// TransitionPlanner.kt and WsolaPlanner.kt into one file.
//
// Copyright (C) 2026 SFG545 (original Orchard implementation)
// Copyright (C) 2026 Kushagra Singh (BitChord adaptation)
//
// Orchard's original source is licensed under the GNU Affero General Public
// License, version 3 or later. Per AGPLv3 section 13, this file is combined
// here into BitChord -- a work licensed under the GNU General Public
// License, version 3 or later -- and remains itself governed by the AGPLv3
// as part of that combination.
//
// This program is distributed in the hope that it will be useful, but
// WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU Affero
// General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program. If not, see <https://www.gnu.org/licenses/>.

import BitChordCore
import Foundation

/// Which crossfade behaviour the listener asked for: a fixed-length fade, or Automix.
public enum TransitionPlanMode: String, Sendable, Equatable {
    case standard
    case smart
}

/// The minimal facts about a queue item the planner needs, independent of the player's own item
/// type — kept separate so the planner stays pure and testable. Maps directly from Core's `Song`
/// (videoId, duration, title, artists, album, albumId).
public struct TransitionTrackInfo: Sendable, Equatable {
    public var id: String
    public var durationMs: Int64
    public var title: String
    public var artist: String
    public var album: String
    public var albumId: String

    public init(
        id: String,
        durationMs: Int64,
        title: String = "",
        artist: String = "",
        album: String = "",
        albumId: String = ""
    ) {
        self.id = id
        self.durationMs = durationMs
        self.title = title
        self.artist = artist
        self.album = album
        self.albumId = albumId
    }
}

/// How the renderer should execute a planned transition. ``TransitionAutomation`` turns each
/// style into concrete gain and filter curves.
public enum TransitionStyle: String, Sendable, Equatable, CaseIterable {
    /// A constant-power fade, unfiltered unless two vocals collide. The only style the bottom tier permits.
    case equalPower
    /// Album siblings played through: a near-instant handoff, not a mix.
    case gapless
    /// Beat-aligned blend with a bass swap, for matching or near-matching tempi.
    case djBlend
    /// Filtered handoff for tempi too far apart to blend flat.
    case djFilter
}

/// The planned transition for one pair of tracks, in outgoing-track timeline seconds.
///
/// A plan is produced on every tick; ``shouldStart`` is what says the playhead has actually
/// reached it. ``markerVisible`` is separate because the UI draws the upcoming transition before
/// it begins. When ``blocked`` is true nothing should happen at all and ``reason`` says why.
///
/// Executing it (Playback's job): start the fade at ``transitionStart``, run it for
/// ``fadeSeconds``, cue the incoming track to ``incomingCueTime`` instead of 0, play it at
/// ``incomingPlaybackRate`` (the tempo stretch; 1.0 is none), and ride ``automation`` for the
/// per-deck gains and filter cutoffs against fade progress.
public struct TransitionPlan: Sendable, Equatable {
    public static let defaultHandoffFraction = 0.5
    public static let defaultBedPosition = 0.5

    public var shouldStart: Bool
    public var markerVisible: Bool
    public var blocked: Bool
    public var reason: String
    public var transitionStart: Double
    public var transitionEnd: Double
    public var fadeSeconds: Double
    public var transitionStyle: TransitionStyle
    /// Where in the incoming track playback should be cued to when the transition opens.
    public var incomingCueTime: Double
    /// Where the incoming track's arrangement lands, on its own timeline.
    public var incomingHandoffTime: Double
    /// The tempo stretch applied to the incoming track for the blend. 1.0 is no stretch.
    public var incomingPlaybackRate: Double
    public var handoffStartSeconds: Double
    public var handoffDuration: Double
    public var pickupSeconds: Double
    public var transitionBeats: Int
    public var bassSwap: Bool
    public var handoffFraction: Double
    public var bedPosition: Double
    /// Where in the fade (0...1) the low end changes hands, on a shared-grid beat.
    public var bassSwapFraction: Double
    /// How far the outgoing low-pass ride travels, 0...1. Nonzero means "ride the filter instead
    /// of blending"; a beat-matched blend deliberately asks for none of it.
    public var filterSweep: Double
    /// How strongly the two tracks are expected to be singing over each other through this
    /// overlap, 0...1 — the vocal-clash avoidance input.
    ///
    /// Separate from ``filterSweep`` because it is a property of the *material*, not the style, and
    /// applies whatever the style: two tempo-matched vocals on the same grid is the case a blend
    /// handles worst. Zero whenever either track lacks a vocal mask.
    public var vocalOverlap: Double
    /// The tempi the overlap is built on, which are **not** the analyses' raw BPMs: the incoming
    /// one has been folded into the outgoing one's octave. Zero when the plan is not beat-matched.
    public var outgoingBPM: Double
    public var incomingBPM: Double
    /// Why the policy landed where it did, when it declined to be more ambitious.
    public var policyReasons: [String]

    public init(
        shouldStart: Bool = false,
        markerVisible: Bool = false,
        blocked: Bool = false,
        reason: String = "",
        transitionStart: Double = 0,
        transitionEnd: Double = 0,
        fadeSeconds: Double = 0,
        transitionStyle: TransitionStyle = .equalPower,
        incomingCueTime: Double = 0,
        incomingHandoffTime: Double = 0,
        incomingPlaybackRate: Double = 1,
        handoffStartSeconds: Double = 0,
        handoffDuration: Double = 0,
        pickupSeconds: Double = 0,
        transitionBeats: Int = 0,
        bassSwap: Bool = false,
        handoffFraction: Double = TransitionPlan.defaultHandoffFraction,
        bedPosition: Double = TransitionPlan.defaultBedPosition,
        bassSwapFraction: Double = 0.7,
        filterSweep: Double = 0,
        vocalOverlap: Double = 0,
        outgoingBPM: Double = 0,
        incomingBPM: Double = 0,
        policyReasons: [String] = []
    ) {
        self.shouldStart = shouldStart
        self.markerVisible = markerVisible
        self.blocked = blocked
        self.reason = reason
        self.transitionStart = transitionStart
        self.transitionEnd = transitionEnd
        self.fadeSeconds = fadeSeconds
        self.transitionStyle = transitionStyle
        self.incomingCueTime = incomingCueTime
        self.incomingHandoffTime = incomingHandoffTime
        self.incomingPlaybackRate = incomingPlaybackRate
        self.handoffStartSeconds = handoffStartSeconds
        self.handoffDuration = handoffDuration
        self.pickupSeconds = pickupSeconds
        self.transitionBeats = transitionBeats
        self.bassSwap = bassSwap
        self.handoffFraction = handoffFraction
        self.bedPosition = bedPosition
        self.bassSwapFraction = bassSwapFraction
        self.filterSweep = filterSweep
        self.vocalOverlap = vocalOverlap
        self.outgoingBPM = outgoingBPM
        self.incomingBPM = incomingBPM
        self.policyReasons = policyReasons
    }

    /// Convenience for an engine that schedules in milliseconds.
    public var fadeMs: Int64 { Int64((fadeSeconds * 1000).rounded()) }

    /// Whether executing this does something a plain crossfade could not — a filtering style, an
    /// incoming track cued into its arrangement, or a tempo stretch. What the scrubber's "mixing"
    /// highlight promises; an unanalysed pair cued at 0:00 fading equal-power is not one.
    public var isRealMix: Bool {
        transitionStyle == .djBlend || transitionStyle == .djFilter || incomingCueTime > 0 || incomingPlaybackRate != 1
    }

    /// The span of the outgoing track the transition occupies, as fractions of `durationSeconds`,
    /// for drawing the marker on the scrubber. Nil when there is nothing to draw.
    public func markerWindow(durationSeconds: Double) -> (start: Double, end: Double)? {
        guard !blocked, markerVisible, durationSeconds > 0 else { return nil }
        return (
            (transitionStart / durationSeconds).coerced(0, 1),
            (transitionEnd / durationSeconds).coerced(0, 1)
        )
    }

    /// The gain and filter automation that renders this plan. See ``TransitionAutomation``.
    public var automation: TransitionAutomation { TransitionAutomation(plan: self) }
}

/// The outcome of planning one beat-matched transition.
///
/// ``refused(_:)`` is a routing decision, not an error: the caller falls back to the adaptive
/// overlap, which degrades further on its own.
public enum WsolaPlanResult: Sendable, Equatable {
    case refused(String)
    case planned(WsolaPlan)
}

/// A planned beat-matched phrase switch. All times are seconds on each track's own timeline.
public struct WsolaPlan: Sendable, Equatable {
    public var tier: TransitionTier
    public var beatConfidence: Double
    public var mixOutType: String
    public var vocalClash: Bool
    public var transitionStart: Double
    public var transitionEnd: Double
    public var overlapSeconds: Double
    public var beats: Int
    public var fadeBeats: Int
    public var handoffFraction: Double
    public var bedPosition: Double
    public var bassSwapFraction: Double
    public var filterSweep: Double
    public var outgoingBPM: Double
    public var incomingBPM: Double
    public var stretchRatio: Double
    public var incomingCueTime: Double
    public var incomingDropTime: Double
    public var incomingHandoffTime: Double
    public var incomingResumeTime: Double
}

/// Turns stored analysis into a concrete transition plan for one pair of tracks.
///
/// Nothing here touches PCM; the planner decides *where* a transition happens and *how*
/// ambitious it is. Playback executes the plan (see ``TransitionPlan``).
public enum TransitionPlanner {

    /// Four bars. Overlaps are counted in beats because that is what the ear hears; the seconds
    /// values are rails for tempi where four bars would be absurd. Eight to sixteen beats is the
    /// range the automatic-DJ literature reports for stable dance material, and less for dense pop.
    static let autoTransitionMaxBeats = 16.0
    static let autoMinSeconds = 4.0
    static let autoFastTrackMinSeconds = 6.0
    static let autoTransitionMaxSeconds = 12.0
    static let autoFallbackSeconds = 8.0

    /// Below this a track would spend too much of itself transitioning to be worth planning.
    static let minSmartDurationSeconds = 45.0

    /// Leave enough incoming material after a calibrated handoff to avoid landing in its outro.
    static let minIncomingClearanceSeconds = 5.0

    // The fade is bounded in beats because overlap length is musical: bounding it in seconds makes
    // a faster track get a longer mix, which is backwards. Four bars is the ceiling and one bar
    // the floor, the latter for tracks whose intro cannot cover more.
    static let minFadeBeats = 4
    static let maxFadeBeats = 16

    /// A ceiling on the whole overlap regardless of how long the incoming intro is.
    static let maxOverlapSeconds = 16.0

    /// Moving both decks by the same musical amount preserves the beat grid and overlap length
    /// while putting the incoming arrangement inside the blend instead of making it the finish
    /// line. Applied only to a content-end exit on the outgoing side.
    static let arrangementOverlapBeats = 8

    /// The prior for where the low end hands over, on a pairing with no useful structural change.
    static let defaultBassSwapFraction = 0.7

    /// Analysis may move the swap later than the prior, but never so late the outgoing low end
    /// survives almost to silence.
    static let maxBassSwapFraction = 0.85

    /// A normalized low-band step smaller than this is too weak to move the swap from its prior.
    static let minBassStructureScore = 0.25

    /// Capped in absolute seconds too, so a long overlap does not scale the hold up with it.
    static let bassSwapMaxSeconds = 6.0

    /// How far the outgoing track's low-pass sweep travels by the end of the overlap, as a
    /// fraction of a full ride. 1.0 is the whole way down to ``TransitionAutomation/filterFloorHz``.
    public static let filterSweep = 1.0

    /// The outgoing track must have this much audio before the overlap and the incoming this much after it.
    static let minClearanceSeconds = 5.0

    static let keyIndex: [String: Int] = [
        "C": 0, "C♯": 1, "D♭": 1, "D": 2, "D♯": 3, "E♭": 3,
        "E": 4, "F": 5, "F♯": 6, "G♭": 6, "G": 7, "G♯": 8,
        "A♭": 8, "A": 9, "A♯": 10, "B♭": 10, "B": 11
    ]

    /// Anything matching this is spoken or already a performance; mixing it is never wanted.
    static let blockedText = compiledPattern(
        pattern: #"\b(podcast|episode|audiobook|live|concert|performance)\b"#,
        options: [.caseInsensitive]
    )

}
