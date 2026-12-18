import Foundation
import Observation

/// Re-runs `apply` whenever what `read` observes changes, for wiring one `@Observable` object's
/// state into another (settings into the engine, the queue into the engine's look-ahead).
///
/// `withObservationTracking` fires once per registration; this re-arms after every change and
/// drops repeated values, so `apply` runs only for real changes. Changes are applied on the next
/// main-actor turn, coalescing a burst of writes (a preset writing seven bands) into one call.
@MainActor
final class ChangeTracker {
    @MainActor
    private protocol AnyRunner: AnyObject, Sendable {
        func prime()
        func step()
    }

    @MainActor
    private final class Runner<Value: Equatable>: AnyRunner {
        let read: @MainActor () -> Value
        let apply: @MainActor (Value) -> Void
        var last: Value

        init(read: @escaping @MainActor () -> Value, initial: Bool, apply: @escaping @MainActor (Value) -> Void) {
            self.read = read
            self.apply = apply
            let first = read()
            self.last = first
            if initial { apply(first) }
        }

        func prime() {
            _ = read()
        }

        func step() {
            let now = read()
            if now != last { apply(now) }
            last = now
        }
    }

    private var cancelled = false

    /// Starts tracking. `apply` runs once now with the current value unless `initial` is false.
    @discardableResult
    static func track<Value: Equatable>(
        _ read: @escaping @MainActor () -> Value,
        initial: Bool = true,
        apply: @escaping @MainActor (Value) -> Void
    ) -> ChangeTracker {
        let tracker = ChangeTracker()
        let runner = Runner(read: read, initial: initial, apply: apply)
        tracker.arm(runner)
        return tracker
    }

    func cancel() { cancelled = true }

    private func arm(_ runner: any AnyRunner) {
        guard !cancelled else { return }
        withObservationTracking {
            runner.prime()
        } onChange: { [weak self, runner] in
            Task { @MainActor [weak self, runner] in
                guard let self, !self.cancelled else { return }
                runner.step()
                self.arm(runner)
            }
        }
    }
}
