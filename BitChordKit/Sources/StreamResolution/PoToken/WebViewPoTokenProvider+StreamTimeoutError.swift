import BitChordCore
import Foundation
import WebKit

// MARK: - Timeout

struct StreamTimeoutError: Error {}

/// Runs `operation`, giving up after `seconds`. The operation is cancelled, but work that does
/// not observe cancellation (a web view call) is only abandoned — callers clean up after it.
///
/// Not a task group racing a sleep: a group waits for every child at its closing brace, so the
/// timeout only arrived once the web view call it was meant to cut short came back.
func withStreamTimeout<T: Sendable>(
    _ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    let gate = StreamTimeoutGate<T>()
    let work = Task {
        do {
            let value = try await operation()
            gate.finish(.success(value))
        } catch {
            gate.finish(.failure(error))
        }
    }
    let timer = Task {
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        gate.finish(.failure(StreamTimeoutError()))
    }
    defer {
        work.cancel()
        timer.cancel()
    }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            gate.wait(continuation)
        }
    } onCancel: {
        gate.finish(.failure(CancellationError()))
    }
}

/// Answers `withStreamTimeout`'s caller exactly once: with the first of the result, the timeout
/// and a cancellation, even when that comes before the caller's continuation is stored.
private final class StreamTimeoutGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    var continuation: CheckedContinuation<T, Error>?
    private var outcome: Result<T, Error>?

    func wait(_ continuation: CheckedContinuation<T, Error>) {
        let known: Result<T, Error>? = lock.withLock {
            if self.outcome == nil { self.continuation = continuation }
            return self.outcome
        }
        if let known { continuation.resume(with: known) }
    }

    func finish(_ result: Result<T, Error>) {
        let waiting: CheckedContinuation<T, Error>? = lock.withLock {
            guard self.outcome == nil else { return nil }
            self.outcome = result
            defer { self.continuation = nil }
            return self.continuation
        }
        waiting?.resume(with: result)
    }
}
