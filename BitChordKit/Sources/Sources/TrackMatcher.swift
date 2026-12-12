import BitChordCore
import Foundation

// Ports data/sources/TrackMatcher.kt, rule for rule.

/// Decides whether one catalogue's track is the same recording as another's, and what to ask that
/// catalogue for in the first place.
///
/// Both failure modes are silent:
/// - **Too loose** and the wrong recording plays under the right title — a cover, a remix, an
///   hour-long loop — with nothing on screen to say so.
/// - **Too strict** and the source the user configured is quietly never used, which is what
///   a title with a `(From "<film>")` suffix and one credited singer does against a catalogue
///   holding the same audio under the bare title and both singers of the duet.
///
/// The way out of both is to be explicit about *which part of a title carries identity*. A title is
/// taken apart into its words (must agree exactly), its version markers — remix, live, acoustic
/// (must agree exactly, both directions) — and its context, everything thrown away with the
/// brackets (never a veto, only a tie-break). Artist and runtime are then checked against that.
public enum TrackMatcher {

    // MARK: Weights

    static let base = 100
    static let artistExact = 25
    static let artistShared = 10
    /// A match the runtime vouched for rather than the credit: a penalty, so any properly credited
    /// candidate beats it.
    static let creditsDisagree = -30
    /// How exactly runtimes must agree to stand in for a shared credit.
    static let creditOverrideSec = 2
    static let durationTight = 40
    static let durationLoose = 15
    static let albumExact = 35
    static let explicitExact = 20
    static let contextShared = 20
    /// Within this many seconds is the same master, allowing for trimmed silence.
    static let durationTightSec = 3
    /// Past this, two tracks sharing a title are not sharing a recording.
    public static let durationLimitSec = 30
    /// Visual intros/outros can make a video substantially longer than its audio master.
    static let videoDurationLimitSec = 90
    static let bracketPasses = 3
    static let dashPasses = 3

    static let bracketed = Pattern(#"[(\[]([^()\[\]]*)[)\]]"#)
    static let dash = Pattern(#"\s+[-–—|]+\s+"#)
    static let featuring = Pattern(#"\b(feat|ft|featuring|with)\b.*"#)
    static let wordSplit = Pattern(#"[\s.·]+"#)
    static let nonAlnum = Pattern(#"[^a-z0-9]"#)
    static let artistSeparators =
        Pattern(#"\s*(?:[,&/;·|]|\band\b|\bx\b|\bvs\.?\b|\bfeat\.?\b|\bft\.?\b|\bfeaturing\b|\bwith\b)\s*"#)

    /// What makes a listing a different recording. On one side only, refused outright.
    static let versionWords: Set<String> = [
        "remix", "remixes", "rmx", "refix", "flip", "bootleg", "mashup", "medley",
        "live", "concert", "unplugged", "acoustic", "instrumental", "karaoke",
        // A stem is not the song: "Vocals Only" carries the right title and artist.
        "vocals", "vocal", "acapella", "acappella", "backing", "stems", "stem",
        "cover", "demo", "reprise", "remake", "rework", "extended", "edit",
        "version", "mix", "dub", "vip", "session", "sessions",
        "sped", "slowed", "reverb", "nightcore", "lofi", "orchestral", "symphonic",
        "part", "pt", "chapter"
    ]

    /// Asides that read like a version and describe the ordinary release.
    static let neutralSegments: Set<String> = [
        "albumversion", "originalversion", "originalmix", "singleversion",
        "radioversion", "radioedit", "stereoversion", "monoversion",
        "studioversion", "fullversion", "standardversion", "explicitversion",
        "deluxeversion", "originaltrack"
    ]

    /// Packaging words, worth nothing as a tie-break because everything has them.
    static let noiseWords: Set<String> = [
        "official", "video", "audio", "lyrics", "lyric", "lyrical", "visualizer",
        "song", "songs", "full", "music", "the", "and", "from", "feat", "ft",
        "featuring", "with", "new", "latest", "free", "download", "remaster",
        "remastered", "explicit", "clean", "bonus", "track", "deluxe", "original",
        "album", "single", "hd", "hq", "4k", "mp3"
    ]

    static let albumNoiseWords: Set<String> = [
        "album", "deluxe", "edition", "expanded", "remaster", "remastered",
        "version", "explicit", "clean", "bonus", "anniversary"
    ]

    /// Trailing labels an upload hangs on a title with no brackets to hold them.
    static let trailingNoise: Set<String> = [
        "song", "songs", "video", "audio", "lyrics", "lyric", "lyrical",
        "official", "full", "hd", "hq", "4k", "mp3", "ost", "soundtrack"
    ]

    /// Dropped from the core so "Jack and Jill" and "Jack & Jill" are one title.
    static let joiningWords: Set<String> = ["and"]

}
