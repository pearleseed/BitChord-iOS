import BitChordCore
import Foundation

// Ports BoundedQueuePlanner.kt / QueueWindow.kt concepts onto PlaybackQueue.

/// Bounded context-window planning and canonical repeat-cycle occurrence identity.
///
/// Keeps canonical context order and repeat-cycle occurrence identity separate from a bounded active
/// slice (`historyLimit` behind + current + `aheadTarget` ahead, refilling below `refillThreshold`)
/// so duplicate `videoId`s remain distinguishable across repeat cycles, manual queue edits,
/// AutoPlay tails, and restarts.
public enum QueueWindowPlan {
    /// Maximum played entries retained behind the active track.
    public static let historyLimit = QueueHistory.maxEntries
    /// Target number of upcoming context entries held in an active window.
    public static let aheadTarget = 25
    /// Minimum upcoming context entries before a refill pulls more from canonical context.
    public static let refillThreshold = 12

    private static let cycleMarker = "#cycle-"

    /// Active context slice around `selected` (`historyLimit` behind + `selected` + `aheadTarget` ahead),
    /// clamped to `0..<count`.
    public static func contextRange(count: Int, selected: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let safe = min(max(selected, 0), count - 1)
        let start = max(safe - historyLimit, 0)
        let end = min(safe + 1 + aheadTarget, count)
        return start..<end
    }

    /// Number of canonical context entries to pull when `contextAheadCount` falls below `refillThreshold`.
    public static func refillCount(contextAheadCount: Int) -> Int {
        guard contextAheadCount < refillThreshold else { return 0 }
        return max(aheadTarget - max(contextAheadCount, 0), 0)
    }

    /// Strips any trailing `#cycle-<n>` suffix so a canonical entry's base identity stays stable across cycles.
    public static func baseEntryId(of entryId: String) -> String {
        guard let marker = entryId.range(of: cycleMarker, options: .backwards) else { return entryId }
        let suffix = entryId[marker.upperBound...]
        guard !suffix.isEmpty, suffix.allSatisfy({ $0.isASCII && $0.isNumber }) else { return entryId }
        return String(entryId[..<marker.lowerBound])
    }

    /// Distinct occurrence identity for `baseEntryId` in `cycle` (0 keeps the base identity; `1+` scopes it).
    public static func cycleEntryId(baseEntryId: String, cycle: Int) -> String {
        let base = self.baseEntryId(of: baseEntryId)
        return cycle <= 0 ? base : "\(base)\(cycleMarker)\(cycle)"
    }

    /// Returns `song` stamped with a unique `queueEntryId` for repeat `cycle`.
    public static func stampCycle(_ song: Song, cycle: Int) -> Song {
        var entry = song
        let raw = entry.queueEntryId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = (raw?.isEmpty == false ? raw : nil) ?? UUID().uuidString.lowercased()
        entry.queueEntryId = cycleEntryId(baseEntryId: base, cycle: cycle)
        return entry
    }

    /// Ensures every entry in `songs` carries a unique, non-empty `queueEntryId`, preserving existing unique ids.
    public static func canonicalEntries(
        _ songs: [Song],
        makeEntryId: (_ index: Int, _ song: Song) -> String = { _, _ in UUID().uuidString.lowercased() }
    ) -> [Song] {
        let reserved = Set(
            songs.compactMap { $0.queueEntryId?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
        var seen: Set<String> = []
        seen.reserveCapacity(songs.count)
        return songs.enumerated().map { index, song in
            var entry = song
            let existing = entry.queueEntryId?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let existing, !existing.isEmpty, seen.insert(existing).inserted {
                entry.queueEntryId = existing
            } else {
                let base = makeEntryId(index, song)
                var candidate = base
                var attempt = 1
                while reserved.contains(candidate) || !seen.insert(candidate).inserted {
                    candidate = "\(base)-\(attempt)"
                    attempt += 1
                }
                entry.queueEntryId = candidate
            }
            return entry
        }
    }

    /// A bounded active player window paired with the canonical context and repeat cycle it draws from.
    public struct Window: Hashable, Sendable {
        public var canonicalContext: [Song]
        public var nextCanonicalIndex: Int
        public var repeatCycle: Int
        public var activeEntries: [Song]
        public var currentIndex: Int

        public init(
            canonicalContext: [Song],
            nextCanonicalIndex: Int,
            repeatCycle: Int,
            activeEntries: [Song],
            currentIndex: Int
        ) {
            self.canonicalContext = canonicalContext
            self.nextCanonicalIndex = nextCanonicalIndex
            self.repeatCycle = repeatCycle
            self.activeEntries = activeEntries
            self.currentIndex = currentIndex
        }
    }

    /// Builds the initial bounded window around `selected`, preserving `.userQueue` and `.autoplay` tiers.
    public static func makeWindow(
        canonical: [Song],
        selected: Int,
        userQueue: [Song] = [],
        autoplay: [Song] = [],
        repeatAll: Bool = false
    ) -> Window {
        let canonicalList = canonicalEntries(canonical)
        let manual = userQueue.map { $0.asQueueEntry(.userQueue) }
        let auto = autoplay.map { $0.asQueueEntry(.autoplay) }
        guard !canonicalList.isEmpty else {
            return Window(
                canonicalContext: [],
                nextCanonicalIndex: 0,
                repeatCycle: 0,
                activeEntries: manual + auto,
                currentIndex: 0
            )
        }

        let range = contextRange(count: canonicalList.count, selected: selected)
        let safeSelected = min(max(selected, 0), canonicalList.count - 1)
        let history = canonicalList[range.lowerBound..<safeSelected].map {
            stampCycle($0.asQueueEntry(.context), cycle: 0)
        }
        let current = stampCycle(canonicalList[safeSelected].asQueueEntry(.context), cycle: 0)
        let upcomingContext = canonicalList[(safeSelected + 1)..<range.upperBound].map {
            stampCycle($0.asQueueEntry(.context), cycle: 0)
        }

        let initial = Window(
            canonicalContext: canonicalList,
            nextCanonicalIndex: range.upperBound,
            repeatCycle: 0,
            activeEntries: history + [current] + manual + upcomingContext + auto,
            currentIndex: history.count
        )
        return repeatAll ? fillAhead(initial, repeatAll: true) : initial
    }

    /// Trims history past `historyLimit` and refills upcoming context entries up to `aheadTarget`
    /// whenever fewer than `refillThreshold` context tracks remain ahead.
    public static func refill(_ window: Window, repeatAll: Bool) -> Window {
        var next = window
        let excess = QueueHistory.trimCount(currentIndex: next.currentIndex)
        if excess > 0 {
            next.activeEntries.removeFirst(excess)
            next.currentIndex -= excess
        }
        return fillAhead(next, repeatAll: repeatAll)
    }

    private static func fillAhead(_ window: Window, repeatAll: Bool) -> Window {
        var next = window
        guard !next.canonicalContext.isEmpty, next.activeEntries.indices.contains(next.currentIndex) else {
            return next
        }
        let upcomingStart = next.currentIndex + 1
        let upcomingContextCount = next.activeEntries[upcomingStart...].filter { $0.queueTier == .context }.count
        let needed = refillCount(contextAheadCount: upcomingContextCount)
        guard needed > 0 else { return next }

        var pulled: [Song] = []
        pulled.reserveCapacity(needed)
        while pulled.count < needed {
            if next.nextCanonicalIndex >= next.canonicalContext.count {
                guard repeatAll else { break }
                next.repeatCycle += 1
                next.nextCanonicalIndex = 0
            }
            let entry = stampCycle(
                next.canonicalContext[next.nextCanonicalIndex].asQueueEntry(.context),
                cycle: next.repeatCycle
            )
            pulled.append(entry)
            next.nextCanonicalIndex += 1
        }
        guard !pulled.isEmpty else { return next }

        let insertionIndex =
            next.activeEntries[upcomingStart...].firstIndex { $0.queueTier == .autoplay } ?? next.activeEntries.count
        next.activeEntries.insert(contentsOf: pulled, at: insertionIndex)
        return next
    }
}
