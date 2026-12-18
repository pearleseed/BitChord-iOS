import os

final class AtomicFlag: Sendable {
    private let stored: OSAllocatedUnfairLock<Bool>
    init(_ value: Bool) { stored = OSAllocatedUnfairLock(initialState: value) }
    var value: Bool {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
    func exchange(_ next: Bool) -> Bool {
        stored.withLock { state in
            let previous = state
            state = next
            return previous
        }
    }
}

final class LockedValue<Value: Sendable>: Sendable {
    private let stored: OSAllocatedUnfairLock<Value>
    init(_ value: Value) { stored = OSAllocatedUnfairLock(initialState: value) }
    var value: Value {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
}
