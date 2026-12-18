import Foundation
import os

// Ports ManualUpgradeThrottle from playback/PlaybackService.kt.

/// App-side gate for explicit quality retries (the player menu's "Upgrade quality").
///
/// Automatic upgrades never pass through this. Returning the remaining wait rather than a Bool gives
/// the log enough to tell a deliberate throttle from a search that failed to start. Time before the
/// first request does not count against it: however long the app has been playing, the first
/// explicit request is accepted.
public final class ManualUpgradeThrottle: Sendable {
    private let cooldownMs: Int64
    private let lastAcceptedAtMs = OSAllocatedUnfairLock<Int64?>(initialState: nil)

    public init(cooldownMs: Int64) {
        self.cooldownMs = cooldownMs
    }

    /// 0 when the request is accepted (and the cooldown starts), otherwise the milliseconds left.
    ///
    /// - Parameter nowMs: a monotonic clock in milliseconds.
    public func tryAcquire(nowMs: Int64) -> Int64 {
        lastAcceptedAtMs.withLock { previous in
            if let previous {
                let remaining = cooldownMs - (nowMs - previous)
                if remaining > 0 { return remaining }
            }
            previous = nowMs
            return 0
        }
    }
}
