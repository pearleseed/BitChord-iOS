import Foundation
import os

/// The result of one resolve walk, awaited by every caller that asked for the same track.
///
/// Waiting is cancellable per caller while the walk itself is not: a caller that gives up on
/// its own timeout (playback does) stops waiting, and the walk carries on for whoever else is
/// waiting — read-ahead, typically. That is the property Android got from parenting the walk to
/// its own scope, and the reason this is not simply `await task.value`, which ignores the
/// awaiting task's cancellation.
final class SharedWalk<Value: Sendable>: Sendable {
    private struct State: Sendable {
        var outcome: Result<Value, Error>?
        var waiters: [Int: CheckedContinuation<Value, Error>] = [:]
        var nextWaiter = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    func fulfil(_ result: Result<Value, Error>) {
        let pending: [CheckedContinuation<Value, Error>] = state.withLock { state in
            guard state.outcome == nil else { return [] }
            state.outcome = result
            defer { state.waiters.removeAll() }
            return Array(state.waiters.values)
        }
        for continuation in pending { continuation.resume(with: result) }
    }

    func value() async throws -> Value {
        let id: Int = state.withLock { state in
            defer { state.nextWaiter += 1 }
            return state.nextWaiter
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
                // nil: registered, the walk will resume it; non-nil: resume now.
                let immediate: Result<Value, Error>? = state.withLock { state in
                    if let outcome = state.outcome { return outcome }
                    if Task.isCancelled { return .failure(CancellationError()) }
                    state.waiters[id] = continuation
                    return nil
                }
                if let immediate { continuation.resume(with: immediate) }
            }
        } onCancel: {
            let continuation = state.withLock { $0.waiters.removeValue(forKey: id) }
            continuation?.resume(throwing: CancellationError())
        }
    }
}
