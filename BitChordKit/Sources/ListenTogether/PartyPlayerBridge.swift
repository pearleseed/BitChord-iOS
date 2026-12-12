import BitChordCore
import Foundation

// MARK: - Bridge

/// A point-in-time read of the local player for the party sync engine.
public struct PartyPlayerSnapshot: Sendable {
    public var songs: [Song]
    public var currentIndex: Int
    public var positionMs: Int64
    /// The decoder's length for the current item when the player has one; the queue's
    /// metadata can name a different cut of the same track.
    public var currentDurationMs: Int64?
    public var isPlaying: Bool
    /// Only a settled player can be measured: while buffering, `positionMs` is where it
    /// will resume rather than where it is.
    public var isReady: Bool
    /// The audio is transiently held elsewhere (a notification chime): the playhead is
    /// frozen meanwhile and reads as drift that is not there.
    public var audioSuppressed: Bool

    public init(
        songs: [Song] = [],
        currentIndex: Int = -1,
        positionMs: Int64 = 0,
        currentDurationMs: Int64? = nil,
        isPlaying: Bool = false,
        isReady: Bool = true,
        audioSuppressed: Bool = false
    ) {
        self.songs = songs
        self.currentIndex = currentIndex
        self.positionMs = positionMs
        self.currentDurationMs = currentDurationMs
        self.isPlaying = isPlaying
        self.isReady = isReady
        self.audioSuppressed = audioSuppressed
    }
}

/// What the party needs to read and command on the player. The app adapts its AVPlayer
/// engine; the module declares this protocol so the package never depends on the player.
/// (Ports the `Player` surface `PartySync` uses in `playback/PartySync.kt`.)
public protocol PartyPlayerBridge: AnyObject, Sendable {
    func snapshot() async -> PartyPlayerSnapshot?
    /// Loads the party's running order and starts at its position. False when the player was not
    /// there to take it, so the sync engine tries again instead of believing it is on its way.
    func load(tracks: [PartyTrack], index: Int, positionMs: Int64, startPlaying: Bool) async -> Bool
    func play() async
    func pause() async
    func seek(to positionMs: Int64) async
    /// Replaces everything after the current item in one atomic edit.
    func setUpcoming(_ tracks: [PartyTrack]) async
    func appendUpcoming(_ tracks: [PartyTrack]) async
    func trimUpcoming(toCount: Int) async
    func moveUpcoming(from: Int, to destination: Int) async
}

/// Personal-queue hand-off across a party visit. The app adapts
/// `PlaybackQueue.PartyPersonalQueueStash` (which owns the file); the sync engine only
/// needs these three verbs, so neither module depends on the other.
public protocol PartyQueueStashing: Sendable {
    func stash(songs: [Song], index: Int, positionMs: Int64, isPlaying: Bool) async
    func loadStash() async -> PartyStashedQueue?
    func clearStash() async
}

public struct PartyStashedQueue: Sendable {
    public var songs: [Song]
    public var index: Int
    public var positionMs: Int64
    public var wasPlaying: Bool

    public init(songs: [Song], index: Int, positionMs: Int64, wasPlaying: Bool) {
        self.songs = songs
        self.index = index
        self.positionMs = positionMs
        self.wasPlaying = wasPlaying
    }
}

// MARK: - Drift policy

/// When an over-limit playhead difference is worth an audible seek. Pure, so the rule is
/// unit-testable without a player: a correction has to be asked for twice in a row before
/// it happens (one reading taken while the pipeline catches up cannot trigger anything),
/// and after one the player is left alone long enough to settle. A party a second out for
/// a few seconds is fine; a party seeking every 1.4 s is not listenable.
/// (Ports the drift branch of `PartySync.reconcile`.)
public struct PartyDriftPolicy: Sendable {
    public var strikes = 0
    public var cooldownUntilMs: Int64 = 0

    public init() {}

    /// - Returns: whether to seek now.
    public mutating func evaluate(driftMs: Int64, nowMs: Int64) -> Bool {
        guard abs(driftMs) > PartyLimits.driftLimitMs else {
            strikes = 0
            return false
        }
        guard nowMs >= cooldownUntilMs else { return false }
        strikes += 1
        guard strikes >= PartyLimits.driftStrikes else { return false }
        strikes = 0
        cooldownUntilMs = nowMs + PartyLimits.driftCooldownMs
        return true
    }
}
