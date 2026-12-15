import Foundation

/// Lifecycle stage of a transition handoff emitted by ``CrossfadeController``.
public enum TransitionHandoffPhase: String, Hashable, Sendable {
    /// Standby deck is armed for an upcoming transition; audio has not blended yet.
    case armed
    /// Outgoing and incoming decks are actively blending.
    case fading
    /// The transition ran to completion naturally.
    case completed
    /// The transition was interrupted (skip, seek, error, queue change, or toggle off).
    case cancelled
}

/// Snapshot of an in-flight or just-settled deck transition for UI presentation.
///
/// Each transition receives a strictly increasing ``id`` so UI surfaces can drop stale frames
/// and isolate per-surface preference cutoffs without cancelling other surfaces.
public struct TransitionHandoff: Hashable, Sendable {
    public var id: UInt64
    public var outgoingItemID: String
    public var incomingItemID: String
    public var outgoingTrackID: String
    public var incomingTrackID: String
    public var outgoingArtworkURL: String?
    public var incomingArtworkURL: String?
    public var isSmartMix: Bool
    public var phase: TransitionHandoffPhase
    public var elapsedMs: Int
    public var lengthMs: Int

    public init(
        id: UInt64,
        outgoingItemID: String,
        incomingItemID: String,
        outgoingTrackID: String,
        incomingTrackID: String,
        outgoingArtworkURL: String? = nil,
        incomingArtworkURL: String? = nil,
        isSmartMix: Bool,
        phase: TransitionHandoffPhase,
        elapsedMs: Int,
        lengthMs: Int
    ) {
        self.id = id
        self.outgoingItemID = outgoingItemID
        self.incomingItemID = incomingItemID
        self.outgoingTrackID = outgoingTrackID
        self.incomingTrackID = incomingTrackID
        self.outgoingArtworkURL = outgoingArtworkURL
        self.incomingArtworkURL = incomingArtworkURL
        self.isSmartMix = isSmartMix
        self.phase = phase
        self.elapsedMs = max(elapsedMs, 0)
        self.lengthMs = max(lengthMs, 0)
    }

    /// Bounded handoff progress in `0.0...1.0`. Cancelled and armed handoffs always report `0.0`.
    public var progress: Double {
        switch phase {
        case .armed, .cancelled:
            return 0.0
        case .completed:
            return 1.0
        case .fading:
            guard lengthMs > 0 else { return 0.0 }
            return min(max(Double(elapsedMs) / Double(lengthMs), 0.0), 1.0)
        }
    }
}
