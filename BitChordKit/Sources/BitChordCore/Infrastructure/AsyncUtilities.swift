import Foundation
import os

/// Resumes its continuation at most once, whether `resume(returning:)` wins the race or `wait(_:)`
/// attaches first.
public final class OneShotContinuation<Value: Sendable>: Sendable {
    /// Parks `continuation` until resolved, or resumes it immediately if a result arrived first.
    private enum Resolution: Sendable {
        case pending
        case resolved(Value)
    }

    private struct State: Sendable {
        var continuation: CheckedContinuation<Value, Never>?
        var result: Resolution = .pending
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Parks `continuation` until resolved, or resumes it immediately if a result arrived first.
    public func wait(_ continuation: CheckedContinuation<Value, Never>) {
        let resolved: Value? = state.withLock { state in
            if case .resolved(let value) = state.result {
                return value
            }
            state.continuation = continuation
            return nil
        }
        if let resolved {
            continuation.resume(returning: resolved)
        }
    }

    /// Delivers `value` to the waiter at most once; later calls are ignored.
    public func resume(returning value: Value) {
        let waiting: CheckedContinuation<Value, Never>? = state.withLock { state in
            guard case .pending = state.result else { return nil }
            state.result = .resolved(value)
            let continuation = state.continuation
            state.continuation = nil
            return continuation
        }
        waiting?.resume(returning: value)
    }
}

/// Wraps a non-`Sendable` platform or FFI value so callers can hold or pass it across isolation
/// boundaries when access is externally serialized.
///
/// SAFETY: Callers guarantee mutual exclusion or actor/serial-queue confinement of `value`.
public struct UncheckedSendableBox<Value>: @unchecked Sendable {
    public var value: Value

    public init(_ value: Value) {
        self.value = value
    }
}

/// Runs `operation` and returns its result, or `nil` once `timeout` elapses or the calling task
/// cancels.
///
/// Both the work task and the sleep timer are cancelled as soon as either finishes, while still
/// returning promptly at the deadline if uncooperative work ignores cooperative cancellation.
public func withDeadline<T: Sendable>(
    _ timeout: Duration, _ operation: @escaping @Sendable () async -> T?
) async -> T? {
    let once = OneShotContinuation<T?>()
    let work = Task {
        let value = await operation()
        once.resume(returning: value)
    }
    let timer = Task {
        if timeout > .zero {
            try? await Task.sleep(for: timeout)
        }
        guard !Task.isCancelled else { return }
        once.resume(returning: nil)
    }
    defer {
        work.cancel()
        timer.cancel()
    }
    return await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            once.wait(continuation)
        }
    } onCancel: {
        once.resume(returning: nil)
        work.cancel()
        timer.cancel()
    }
}

/// Runs `operation`, failing with `timeoutError()` if it hasn't finished within `seconds` or with
/// `CancellationError` if the calling task cancels first.
///
/// Both the work task and the sleep timer are cancelled immediately on first completion.
public func withDeadline<T: Sendable>(
    _ seconds: TimeInterval,
    timeoutError: @escaping @Sendable () -> any Error = { URLError(.timedOut) },
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let once = OneShotContinuation<Result<T, any Error>>()
    let work = Task {
        do {
            once.resume(returning: .success(try await operation()))
        } catch {
            once.resume(returning: .failure(error))
        }
    }
    let timer = Task {
        if seconds > 0 {
            try? await Task.sleep(for: .seconds(seconds))
        }
        guard !Task.isCancelled else { return }
        once.resume(returning: .failure(timeoutError()))
    }
    defer {
        work.cancel()
        timer.cancel()
    }
    let result = await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result<T, any Error>, Never>) in
            once.wait(continuation)
        }
    } onCancel: {
        once.resume(returning: .failure(CancellationError()))
        work.cancel()
        timer.cancel()
    }
    return try result.get()
}

/// Awaits `task.value`, returning `nil` immediately if the caller is cancelled without cancelling
/// `task` itself.
public func awaitUnlessCancelled<T: Sendable>(_ task: Task<T?, Never>) async -> T? {
    if Task.isCancelled { return nil }
    let once = OneShotContinuation<T?>()
    let observer = Task {
        once.resume(returning: await task.value)
    }
    defer { observer.cancel() }
    return await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            once.wait(continuation)
        }
    } onCancel: {
        once.resume(returning: nil)
    }
}

/// Awaits `task.value`, throwing `CancellationError` immediately if the caller is cancelled
/// without cancelling `task` itself.
public func awaitUnlessCancelled<T: Sendable>(
    _ task: Task<Result<T, any Error>, Never>
) async throws -> T {
    try Task.checkCancellation()
    let once = OneShotContinuation<Result<T, any Error>>()
    let observer = Task {
        once.resume(returning: await task.value)
    }
    defer { observer.cancel() }
    let result = await withTaskCancellationHandler {
        await withCheckedContinuation { (continuation: CheckedContinuation<Result<T, any Error>, Never>) in
            once.wait(continuation)
        }
    } onCancel: {
        once.resume(returning: .failure(CancellationError()))
    }
    return try result.get()
}
