import AudioCache
import BitChordCore
import Downloads
import Foundation
import os

private struct ReadProgressState: Sendable {
    var total: Int64 = 0
    var window: Int64 = 0
}

private struct LinksInner: Sendable {
    var current: SegmentedAudioSource.Links.State
    var renewing: Task<SegmentedAudioSource.Links.State, Error>?
}

extension SegmentedAudioSource {

    /// `range` read and handed to `deliver` as it arrives, under a watch: a window that brings under
    /// ``stallFloorBytes`` ends the read and throws ``StalledRead``. Both tasks are done when this
    /// returns, so `progress` is final and nothing is delivered behind the next attempt's back.
    func readWatching(
        _ url: URL, _ headers: [String: String], _ range: Range<Int64>, _ progress: ReadProgress,
        deliver: @escaping @Sendable (Data) -> Void
    ) async throws {
        let readSegment = readSegment
        let stallTimer = stallTimer
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await readSegment(url, headers, range) { piece in
                    progress.add(Int64(piece.count))
                    deliver(piece)
                }
            }
            group.addTask {
                while true {
                    try await stallTimer()
                    if progress.takeWindow() < SegmentedAudioSource.stallFloorBytes { throw StalledRead() }
                }
            }
            _ = try await group.next()
            group.cancelAll()
        }
    }

    struct StalledRead: Error {}

    /// How far one slice's read has come, across its attempts.
    final class ReadProgress: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: ReadProgressState())

        var arrived: Int64 { state.withLock { $0.total } }

        func add(_ count: Int64) {
            state.withLock { state in
                state.total += count
                state.window += count
            }
        }

        /// The bytes since the last call.
        func takeWindow() -> Int64 {
            state.withLock { state in
                defer { state.window = 0 }
                return state.window
            }
        }
    }

    /// The links after the stream is found again, unless another read already has. Only a layout
    /// the same as this one carries on: the same init segment, and every segment the same size at
    /// the same place. All of it, not only up to the byte reached: the entry's recorded length is
    /// this layout's, so one that differs further on is another file too. Anything else fails the
    /// read rather than splicing two copies, and the player falls back to YouTube.
    func renew(from stale: Links.State) async throws -> Links.State {
        guard let refresh else { return stale }
        let initialization = initialization
        let parts = parts
        let length = contentLength
        return try await links.renew(from: stale) {
            let fresh = try await refresh()
            guard fresh.initialization == initialization,
                fresh.parts.map({ [$0.offset, $0.length] }) == parts.map({ [$0.offset, $0.length] })
            else {
                TrackLog.d("AudioCache", "segmented stream found again with another layout; not spliced")
                throw AudioCacheError.contentChanged(key: nil, expected: length, actual: fresh.contentLength)
            }
            return fresh.links.state
        }
    }

    /// The segment links in use, shared by every read of one source.
    final class Links: Sendable {
        struct State: Sendable {
            let parts: [Part]
            let headers: [String: String]
            let expiresAt: Date?
            /// Bumped by each renewal, so a read that saw stale links can tell another read
            /// already replaced them.
            var generation = 0

            /// Past the stream's expiry, with the margin ``ResolvedStream/isExpired(at:margin:)`` keeps.
            var isExpired: Bool { expiresAt.map { Date().addingTimeInterval(60) >= $0 } ?? false }
        }

        private let lock: OSAllocatedUnfairLock<LinksInner>

        init(_ state: State) { lock = OSAllocatedUnfairLock(initialState: LinksInner(current: state)) }

        var state: State { lock.withLock { $0.current } }

        func renew(from stale: State, with work: @escaping @Sendable () async throws -> State) async throws -> State {
            let task: Task<State, Error> = lock.withLock { inner in
                if inner.current.generation != stale.generation {
                    let now = inner.current
                    return Task { now }
                }
                if let renewing = inner.renewing { return renewing }
                let task = Task { try await work() }
                inner.renewing = task
                return task
            }
            do {
                let fresh = try await task.value
                return lock.withLock { inner in
                    if inner.renewing == task {
                        inner.renewing = nil
                        var updated = fresh
                        updated.generation = inner.current.generation + 1
                        inner.current = updated
                    }
                    return inner.current
                }
            } catch {
                lock.withLock { if $0.renewing == task { $0.renewing = nil } }
                throw error
            }
        }
    }
}

final class LockedLength: Sendable {
    private let stored = OSAllocatedUnfairLock<Int64?>(initialState: nil)
    var value: Int64? {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
}

struct SegmentedSourceError: Error, CustomStringConvertible {
    let description: String
    static func unsupported(_ why: String) -> SegmentedSourceError { SegmentedSourceError(description: why) }
}
