import Foundation

/// A single-use or resettable synchronization primitive for deterministic async test coordination.
public actor AsyncSignal {
    private var signalled = false
    private var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    public init() {}

    /// Releases any waiting tasks and marks the signal as fired until ``reset()`` is called.
    public func signal() {
        signalled = true
        let pending = Array(waiters.values)
        waiters.removeAll(keepingCapacity: true)
        for continuation in pending {
            continuation.resume()
        }
    }

    /// Resets the signal back to the unsignalled state for reuse.
    public func reset() {
        signalled = false
    }

    private func cancelWaiter(id: UUID) {
        guard let continuation = waiters.removeValue(forKey: id) else { return }
        continuation.resume(throwing: CancellationError())
    }

    private func registerWaiter(id: UUID, continuation: CheckedContinuation<Void, any Error>) {
        if signalled {
            continuation.resume()
        } else if Task.isCancelled {
            continuation.resume(throwing: CancellationError())
        } else {
            waiters[id] = continuation
        }
    }

    /// Suspends until ``signal()`` has fired or throws `CancellationError` / timeout failure.
    public func wait(timeout: Duration = .seconds(5)) async throws {
        if signalled { return }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await self.awaitSignal()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw AsyncSignalTimeoutError()
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private func awaitSignal() async throws {
        if signalled { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                registerWaiter(id: id, continuation: continuation)
            }
        } onCancel: {
            Task { await self.cancelWaiter(id: id) }
        }
    }
}

/// Thrown when ``AsyncSignal/wait(timeout:)`` expires before being signalled.
public struct AsyncSignalTimeoutError: Error, LocalizedError, Sendable {
    public var errorDescription: String? { "Timed out waiting for AsyncSignal." }
}

/// Polls `condition` every `pollInterval` until it returns `true` or `timeout` elapses.
@discardableResult
public func eventually(
    timeout: Duration = .seconds(5),
    pollInterval: Duration = .milliseconds(10),
    _ condition: @Sendable () async -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while await !condition() {
        if clock.now >= deadline { return false }
        let remaining = deadline - clock.now
        let step = min(pollInterval, max(.zero, remaining))
        try? await Task.sleep(for: step)
    }
    return true
}

/// Main-actor convenience wrapper for ``eventually(timeout:pollInterval:_:)``.
@discardableResult
@MainActor
public func eventuallyOnMain(
    timeout: Duration = .seconds(5),
    pollInterval: Duration = .milliseconds(10),
    _ condition: @MainActor () -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + timeout
    while !condition() {
        if clock.now >= deadline { return false }
        let remaining = deadline - clock.now
        let step = min(pollInterval, max(.zero, remaining))
        try? await Task.sleep(for: step)
    }
    return true
}
