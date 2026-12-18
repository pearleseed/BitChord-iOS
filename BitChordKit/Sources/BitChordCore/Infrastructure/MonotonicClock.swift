import Foundation

/// Monotonic elapsed time backed by Swift's ``ContinuousClock`` (avoids `ProcessInfo.systemUptime`).
public enum MonotonicClock {
    private static let epoch = ContinuousClock.now

    public static func uptimeMilliseconds() -> Int64 {
        let elapsed = epoch.duration(to: .now)
        let (seconds, attoseconds) = elapsed.components
        return seconds * 1_000 + attoseconds / 1_000_000_000_000_000
    }

    public static func uptimeSeconds() -> TimeInterval {
        let elapsed = epoch.duration(to: .now)
        let (seconds, attoseconds) = elapsed.components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
