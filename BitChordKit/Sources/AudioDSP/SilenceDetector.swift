import Foundation

/// How "skip silence" decides what counts as silence and how much of it to keep.
///
/// The defaults are what Android's `PlaybackService.silenceSkippingRenderers`
/// passes to Media3's `SilenceSkippingAudioProcessor`: its stock retention
/// ratio, maximum kept silence and threshold, with the minimum raised from
/// Media3's 100 ms to a second. The stock threshold eats the breaths, rests and
/// pre-chorus beats *inside* a song — the setting reads as "make the music
/// sound rushed" rather than "trim dead air". A second-long floor leaves musical
/// pauses alone and still collapses the run-in and run-out of a track.
public struct SilenceSkipConfiguration: Equatable, Sendable {
    /// How long audio must stay below the threshold before any of it is skipped.
    public var minimumSilenceDuration: TimeInterval

    /// Fraction of a long silence kept (0...1) until `maxSilenceToKeepDuration` is reached.
    public var silenceRetentionRatio: Float

    /// The most silence kept from one run, padding included.
    public var maxSilenceToKeepDuration: TimeInterval

    /// A frame is silent when every sample's 16-bit magnitude is at most this.
    public var silenceThresholdLevel: Int16

    public init(
        minimumSilenceDuration: TimeInterval = 1.0,
        silenceRetentionRatio: Float = 0.2,
        maxSilenceToKeepDuration: TimeInterval = 2.0,
        silenceThresholdLevel: Int16 = 1024
    ) {
        precondition((0...1).contains(silenceRetentionRatio), "silenceRetentionRatio must be within 0...1")
        self.minimumSilenceDuration = minimumSilenceDuration
        self.silenceRetentionRatio = silenceRetentionRatio
        self.maxSilenceToKeepDuration = maxSilenceToKeepDuration
        self.silenceThresholdLevel = silenceThresholdLevel
    }

    /// BitChord's configuration (`MIN_SILENCE_US` = 1 s, Media3 defaults otherwise).
    public static let bitChord = SilenceSkipConfiguration()

    /// Media3's stock `SilenceSkippingAudioProcessor()`: a 100 ms minimum.
    public static let media3Default = SilenceSkipConfiguration(minimumSilenceDuration: 0.1)

    /// The threshold as a float amplitude: a sample is loud when its 16-bit
    /// value would exceed `silenceThresholdLevel`.
    var thresholdAmplitude: Float {
        (Float(silenceThresholdLevel) + 0.5) / 32768
    }
}

/// One run of silence long enough to shorten, in source frames, and what
/// Android's silence skipping would have done with it.
///
/// Media3 keeps half a minimum-silence of padding at each end (faded out, then
/// back in), keeps `silenceRetentionRatio` of what lies between until
/// `maxSilenceToKeepDuration` of silence has been kept, and drops the rest.
/// Android drops those frames from the stream as it plays. An `AVPlayer` tap
/// can't, so this reports the cut as a range to seek over: play
/// `keptLeadingFrames` of the silence, jump to `skipRange.upperBound`, and the
/// remaining `keptTrailingFrames` lead back into the music. The total heard is
/// what Android keeps.
public struct SilenceSpan: Equatable, Sendable {
    /// First silent frame.
    public let startFrame: Int64

    /// First frame after the silence (exclusive): where sound resumed, the end
    /// of the stream, or — for an in-progress event — the frame just analysed.
    public let endFrame: Int64

    /// Silence kept before the cut: the fade-out padding plus what the retention ratio keeps.
    public let keptLeadingFrames: Int64

    /// Silence kept after the cut, leading back into the music. Zero until the silence has ended.
    public let keptTrailingFrames: Int64

    public let sampleRate: Double

    /// The silence ran to the end of the stream (a track's run-out).
    public let reachedEndOfStream: Bool

    public init(
        startFrame: Int64, endFrame: Int64, keptLeadingFrames: Int64, keptTrailingFrames: Int64,
        sampleRate: Double, reachedEndOfStream: Bool
    ) {
        self.startFrame = startFrame
        self.endFrame = endFrame
        self.keptLeadingFrames = keptLeadingFrames
        self.keptTrailingFrames = keptTrailingFrames
        self.sampleRate = sampleRate
        self.reachedEndOfStream = reachedEndOfStream
    }

    public var frameCount: Int64 { endFrame - startFrame }
    public var keptFrames: Int64 { keptLeadingFrames + keptTrailingFrames }
    public var skippedFrames: Int64 { frameCount - keptFrames }

    /// The frames Android would drop, as one contiguous range to seek over.
    public var skipRange: Range<Int64> {
        let lower = startFrame + keptLeadingFrames
        return lower..<max(lower, endFrame - keptTrailingFrames)
    }

    public var startTime: TimeInterval { Double(startFrame) / sampleRate }
    public var endTime: TimeInterval { Double(endFrame) / sampleRate }
    public var skipStartTime: TimeInterval { Double(skipRange.lowerBound) / sampleRate }
    public var skipEndTime: TimeInterval { Double(skipRange.upperBound) / sampleRate }
    public var skippedDuration: TimeInterval { Double(skippedFrames) / sampleRate }
}

/// Something the detector noticed, for the player to act on.
public struct SilenceEvent: Equatable, Sendable {
    public enum Kind: UInt8, Sendable {
        /// The silence has lasted `minimumSilenceDuration`: Android would now be
        /// fading out and keeping only `silenceRetentionRatio` of what follows.
        case started
        /// `maxSilenceToKeepDuration` of silence has been kept: Android would now
        /// be dropping every further silent frame until sound resumes.
        case discarding
        /// Sound resumed (or the stream ended). The span is complete.
        case ended
        /// The stream jumped somewhere else mid-silence (a seek the detector wasn't
        /// told about, or a flush). The span stops at the last frame analysed.
        case interrupted
    }

    public let kind: Kind
    public let span: SilenceSpan

    public init(kind: Kind, span: SilenceSpan) {
        self.kind = kind
        self.span = span
    }
}

/// Where the detector is in a run of silence right now.
public enum SilencePhase: Int, Sendable {
    /// Sound, or no silence at all yet.
    case sound = 0
    /// Silent, but not yet for `minimumSilenceDuration`; nothing would be skipped so far.
    case pending = 1
    /// Past the minimum: Android keeps `silenceRetentionRatio` of this.
    case shortening = 2
    /// Past the kept maximum: Android keeps none of this.
    case discarding = 3
}

/// Finds the silences Android's "skip silence" would shorten, reproducing
/// Media3's `SilenceSkippingAudioProcessor` decisions frame for frame.
///
/// ## Why a detector and not a skipper
///
/// On Android the processor removes silent frames from the stream before they
/// reach the output. An `MTAudioProcessingTap` sees an `AVPlayer`'s audio but
/// cannot shorten the item's timeline, so on iOS this reports instead, and
/// Playback moves the player:
///
/// - **Ahead of time** — for audio that can be decoded before it plays (a
///   download, a cached file), feed it through a detector (or `scan`) and seek
///   over each span's `skipRange` when playback reaches it. This matches
///   Android exactly: the same frames are heard.
/// - **Live**, from the tap — watch `nextEvent()` / `phase`. On `.started` the
///   silence is confirmed; on `.discarding` Android would be dropping
///   everything, so call `expectSeek(toFrame:)` and seek ahead (or advance to
///   the next item if this is the run-out); on `.ended` sound is back. Telling
///   the detector about the seek first keeps the run open across the jump, so
///   one silence stays one span however many seeks it takes.
///
/// ## Threading
///
/// `process`, `finish` and `flush` run on the audio thread (or on whatever
/// single thread is decoding offline) and never allocate or lock. Events are
/// handed over through a fixed-size single-producer/single-consumer ring:
/// `nextEvent()` must be called from one consumer thread at a time.
public final class SilenceDetector: FloatAudioProcessor, @unchecked Sendable {

    public let configuration: SilenceSkipConfiguration

    let render: UnsafeMutablePointer<RenderState>
    let enabledFlag = AtomicWord(0)
    let phaseWord = AtomicWord(Int64(SilencePhase.sound.rawValue))
    let pendingSeek = AtomicWord(SilenceDetector.noSeek)
    let events: SilenceEventRing

    static let noSeek = Int64.min

    public init(configuration: SilenceSkipConfiguration = .bitChord, eventCapacity: Int = 64) {
        self.configuration = configuration
        events = SilenceEventRing(capacity: eventCapacity)
        render = .allocate(capacity: 1)
        render.initialize(to: RenderState())
    }

    deinit {
        render.deallocate()
    }

}
