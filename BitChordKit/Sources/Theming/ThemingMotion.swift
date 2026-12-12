import Foundation
import SwiftUI

/// Easing curves the Android colour transitions run on.
public enum ThemingMotion {
    /// Compose's `FastOutSlowInEasing`, `cubic-bezier(0.4, 0, 0.2, 1)` — the
    /// default for every `tween` in this code (tint fades, mesh colour fades, the
    /// mesh backdrop's crossfade, the blobs settling).
    public static func fastOutSlowIn(_ fraction: Double) -> Double {
        cubicBezier(x1: 0.4, y1: 0, x2: 0.2, y2: 1, at: fraction)
    }

    /// The same curve as a SwiftUI animation, for views that let SwiftUI
    /// interpolate rather than sampling ``ThemingTransition``.
    public static func fastOutSlowInAnimation(duration: TimeInterval) -> Animation {
        .timingCurve(0.4, 0, 0.2, 1, duration: duration)
    }

    /// Evaluates a CSS-style cubic Bézier easing (endpoints (0,0) and (1,1)) at
    /// `fraction`, solving x(t) = fraction by Newton's method with a bisection
    /// fallback. Outside `0<…<1` the fraction is returned as is, as Compose does.
    static func cubicBezier(
        x1 controlX1: Double, y1 controlY1: Double, x2 controlX2: Double, y2 controlY2: Double, at fraction: Double
    ) -> Double {
        guard fraction > 0, fraction < 1 else { return fraction }
        func sample(_ coefficient1: Double, _ coefficient2: Double, _ progress: Double) -> Double {
            // Bernstein form with P0 = 0, P3 = 1.
            let inverseProgress = 1 - progress
            return 3 * inverseProgress * inverseProgress * progress * coefficient1 + 3 * inverseProgress * progress
                * progress * coefficient2 + progress * progress * progress
        }
        func slope(_ coefficient1: Double, _ coefficient2: Double, _ progress: Double) -> Double {
            let inverseProgress = 1 - progress
            return 3 * inverseProgress * inverseProgress * coefficient1 + 6 * inverseProgress * progress
                * (coefficient2 - coefficient1) + 3 * progress * progress * (1 - coefficient2)
        }
        var progress = fraction
        for _ in 0..<8 {
            let error = sample(controlX1, controlX2, progress) - fraction
            if abs(error) < 1e-7 { return sample(controlY1, controlY2, progress) }
            let decimal = slope(controlX1, controlX2, progress)
            if abs(decimal) < 1e-6 { break }
            progress -= error / decimal
        }
        var low = 0.0
        var high = 1.0
        progress = fraction
        for _ in 0..<60 {
            let horizontal = sample(controlX1, controlX2, progress)
            if abs(horizontal - fraction) < 1e-9 { break }
            if horizontal < fraction { low = progress } else { high = progress }
            progress = (low + high) / 2
        }
        return sample(controlY1, controlY2, progress)
    }
}

/// A value that can be crossfaded the way the Android code animates it.
public protocol ThemingInterpolatable: Equatable, Sendable {
    static func interpolate(from: Self, to destination: Self, fraction: Double) -> Self
}

extension ThemeColor: ThemingInterpolatable {
    /// Oklab, as Compose's `animateColorAsState`.
    public static func interpolate(from: ThemeColor, to destination: ThemeColor, fraction: Double) -> ThemeColor {
        interpolateOklab(from: from, to: destination, fraction: fraction)
    }
}

/// `animate*AsState` without Compose: a value easing towards a target over a
/// fixed duration, retargetable mid-flight.
///
/// A new target starts a fresh tween *from wherever the value is right now*,
/// for the full duration, which is what a Compose tween does when its target
/// changes under it — so a skip during a crossfade never jumps. A nil duration
/// is a snap (Compose's `snap()`), used for "reduce animation" and for colours
/// that were known on the first frame.
///
/// Times are any monotonic seconds, e.g. `TimelineView`'s
/// `context.date.timeIntervalSinceReferenceDate`.
public struct ThemingTransition<Value: ThemingInterpolatable>: Sendable {
    public private(set) var from: Value
    public private(set) var target: Value
    public private(set) var startTime: TimeInterval
    public private(set) var duration: TimeInterval

    public init(value: Value) {
        from = value
        target = value
        startTime = 0
        duration = 0
    }

    /// The eased value at `time`.
    public func value(at time: TimeInterval) -> Value {
        guard duration > 0 else { return target }
        let linear = (time - startTime) / duration
        if linear >= 1 { return target }
        if linear <= 0 { return from }
        return Value.interpolate(from: from, to: target, fraction: ThemingMotion.fastOutSlowIn(linear))
    }

    /// Whether the value has arrived — nothing left to redraw.
    public func isSettled(at time: TimeInterval) -> Bool {
        duration <= 0 || time - startTime >= duration
    }

    /// Heads for `newTarget`, starting from the current value at `time`. A
    /// target equal to the current one leaves a running animation alone.
    public mutating func retarget(to newTarget: Value, at time: TimeInterval, duration newDuration: TimeInterval?) {
        if newTarget == target { return }
        guard let newDuration, newDuration > 0 else {
            from = newTarget
            target = newTarget
            startTime = time
            duration = 0
            return
        }
        from = value(at: time)
        target = newTarget
        startTime = time
        duration = newDuration
    }
}
