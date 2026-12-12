// Ported from Orchard (https://github.com/SFG5453/Orchard).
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

import Foundation

/// The confidence-aware transition policy.
///
/// Analysis happens ahead of playback (see ``TrackAnalyzer``), and the runtime only decides how
/// ambitious a transition the stored evidence can support. Ambition degrades in explicit tiers as
/// certainty falls (see ``TransitionTier``) rather than letting one engine quietly do beat math on
/// junk data.
///
/// Every judgement here is made from stored analysis fields and their confidences; nothing in
/// this file touches PCM. A caseless enum rather than free functions so the app, which imports
/// every module, does not collect a dozen generic top-level names.
public enum TransitionPolicy {

    /// Below this the analyzer's beat grid is treated as a guess, and no renderer may stretch or
    /// phase-align against it. Catalog tempo lookups merge in with `beatConfidence` 0, so a
    /// metadata BPM alone can never authorize beat-matching.
    public static let minBeatmatchConfidence = 0.55

    /// Below this on both tracks, even the DJ-assisted crossfade (beat-quantized anchors, EQ
    /// handoff) is off the table and the mix degrades to a plain fade.
    public static let minDJConfidence = 0.2

    /// One octave either side of a typical dance tempo; outside this the analysis is noise.
    public static let minBPM = 40.0
    public static let maxBPM = 220.0

    /// How far a tempo pairing may drift from unity and still be considered transparent to stretch.
    public static let maxStretchDeviation = 0.04

    /// A vocal-activity mask value at or above this counts as singing. A fallback analyzer that
    /// emits a flat 0.5 mask never trips vocal logic; only a real mask can.
    public static let vocalActiveThreshold = 0.6

    /// How much of the outgoing track's remaining *music* a transition may skip by ending before
    /// its content does. A transition is allowed to leave a short tail unplayed; it is not allowed
    /// to cut the song short.
    public static let maxDiscardedMusicSeconds = 12.0

    /// How much simultaneous vocal a transition may carry before it counts as a clash worth
    /// reshaping the overlap for.
    ///
    /// Not zero. A mask is a model's estimate sampled on a coarse grid, and both edges of a vocal
    /// phrase are soft, so demanding literal zero would refuse overlaps that sound clean and spend
    /// the fade budget chasing a rounding error. A twentieth of the window is roughly one
    /// energy-curve sample either side of a boundary.
    public static let vocalClashTolerance = 0.05

    /// Fraction of a track's own loud-end reference below which a sample counts as silence rather
    /// than music, so a genuine gap costs nothing against the budget.
    static let audibleEnergyFraction = 0.1

    /// How much each candidate type is trusted as an entry point before scoring. Drops are where
    /// an arrangement arrives, so they dominate; a pickup is just "the file starts making sound"
    /// and a phrase boundary is only a grid line.
    static let mixInTypeWeight: [String: Double] = [
        "main_drop": 0.5,
        "intro_drop": 0.4,
        "pickup": 0.15,
        "phrase": 0.1
    ]

    /// Mirrors the analyzer's own scoring of mix-out candidates, used when an analysis carries the
    /// scalar fields but not the candidate list.
    static let mixOutTypeScore: [String: Double] = [
        "energy_cliff": 0.95,
        "interior_mix_out": 0.95,
        "outro_start": 0.9,
        "content_end": 0.75
    ]

}
