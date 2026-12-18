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
    try await withDeadline(seconds, timeoutError: { StreamTimeoutError() }, operation)
}
