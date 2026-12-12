import BitChordCore
import Foundation

extension AddonClient {

    // MARK: Lifecycle

    /// Everything held about this addon, dropped: reached when the source is edited or removed.
    func clear() async {
        await manifests.clear()
        await searches.clear()
        await streams.clear()
        quietLock.withLock {
            quietUntil = .distantPast
            settingsMemo = [:]
        }
    }

    /// Makes the next catalogue and stream lookups real requests without disturbing one in flight —
    /// the listener's explicit "Upgrade quality", which must recover from a cached empty answer.
    func clearCompletedTrackCalls() async {
        await searches.clearCompleted()
        await streams.clearCompleted()
    }

    /// A base URL from whatever was pasted. `https://host/` and `https://host/manifest.json` are
    /// both what people copy; any `.json` filename comes off (a manifest served as `addon.json`
    /// gives the same base), and a token-bearing path is otherwise left intact.
    static func normalizeBase(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingTrailing("/")
        let lastSegment = trimmed.afterLast("/", missing: "")
        if lastSegment.lowercased().hasSuffix(".json"), trimmed.contains("://") {
            return String(trimmed.dropLast(lastSegment.count)).trimmingTrailing("/")
        }
        return trimmed
    }

    static func manifestURL(_ base: String) -> URL {
        URL(string: base + "/manifest.json") ?? URL(string: "about:blank")!
    }

    /// An addon URL with its path hidden, for logging. The protocol puts a user's private token in
    /// the path, so the path is what a log line must not carry; the host is kept for traceability.
    static func redact(_ url: String) -> String {
        guard let parsed = URL(string: url), let scheme = parsed.scheme, let host = parsed.host(), !host.isEmpty else {
            return "***"
        }
        return "\(scheme)://\(host)/***"
    }

    static func describe(_ params: [(String, String)]) -> String {
        params.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    static func queryEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: queryAllowed) ?? value
    }
}

/// Runs `operation`, failing with `URLError(.timedOut)` if it hasn't finished within `seconds`.
func withDeadline<T: Sendable>(
    _ seconds: TimeInterval, _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw URLError(.timedOut)
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw URLError(.timedOut) }
        return first
    }
}
