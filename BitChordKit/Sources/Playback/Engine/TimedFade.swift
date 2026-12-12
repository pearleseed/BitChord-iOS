import Foundation

enum TimedFade {
    static func gain(remainingMs: Double, enabled: Bool) -> Double {
        enabled ? min(1, max(0, remainingMs / 30_000)) : 1
    }
}
