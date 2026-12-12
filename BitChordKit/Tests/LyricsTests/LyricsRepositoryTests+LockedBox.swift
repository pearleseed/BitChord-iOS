import XCTest

@testable import Lyrics

/// A tiny thread-safe box for values captured by fake providers.
final class LockedBox<Value>: @unchecked Sendable {
    let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func set(_ value: Value) { lock.withLock { stored = value } }
}
