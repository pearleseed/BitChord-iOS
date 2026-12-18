import BitChordCore
import Foundation
import Observation

// Small pieces the rest of the module leans on. Nothing here is public: each is a detail of how the
// Android `object`s (ConcurrentHashMaps behind StateFlows) are carried over to instances that are
// safe to call from the player's threads and observable from SwiftUI.

/// Seconds on a clock that only moves forward and keeps counting while the device sleeps.
///
/// Android's `SystemClock.elapsedRealtime()`, which every expiry here was measured against. The
/// distinction matters for exactly the thing those expiries protect: a signed stream URL dies on
/// wall-clock time, so a clock that pauses during sleep (`ProcessInfo.systemUptime`) would let a
/// phone left in a pocket overnight wake up still trusting a URL that expired hours ago. Darwin's
/// `CLOCK_MONOTONIC` is the continuous one.
func monotonicSeconds() -> TimeInterval {
    TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000
}

/// Runs `body` on the main thread: at once when already there — so a test, or a view that reads
/// straight after a write, sees the change announced — and asynchronously otherwise.
///
/// The observable state in this module is written from the player's loading threads as often as
/// from the main one (a read-ahead resolve starts a lossless race for a track nobody is looking
/// at), and SwiftUI wants its invalidations on the main thread. The value itself is readable under
/// its lock before the announcement lands; this only decides when views are told.
func onMainThread(_ body: @escaping @Sendable () -> Void) {
    if Thread.isMainThread {
        body()
    } else {
        DispatchQueue.main.async(execute: body)
    }
}

typealias SourceTrackKey = BitChordCore.SourceTrackKey

extension StringProtocol {
    /// Kotlin's `substringBefore(delimiter)`: everything before the first occurrence, or the whole
    /// string when there is none.
    func before(_ delimiter: String) -> SubSequence {
        guard let range = range(of: delimiter) else { return self[...] }
        return self[..<range.lowerBound]
    }

    /// Kotlin's `substringAfter(delimiter, missingDelimiterValue)`.
    func after(_ delimiter: String, missing: String) -> String {
        guard let range = range(of: delimiter) else { return missing }
        return String(self[range.upperBound...])
    }
}
