import Foundation

/// One calendar day's listening total used by the compact Home weekly chart.
public struct ReplayDayListening: Hashable, Sendable, Identifiable {
    public var date: Date
    public var dayKey: String
    public var milliseconds: Int64

    public var id: String { dayKey }

    public init(date: Date, dayKey: String, milliseconds: Int64 = 0) {
        self.date = date
        self.dayKey = dayKey
        self.milliseconds = milliseconds
    }
}

/// Rolling multi-day listening summary built from stored monthly Replay buckets.
public struct ReplayWeeklyHighlights: Hashable, Sendable {
    public var days: [ReplayDayListening]
    public var totalMs: Int64
    public var activeDays: Int
    public var peakDay: ReplayDayListening?

    public var isEmpty: Bool { totalMs <= 0 }
    public var totalMinutes: Int64 { totalMs / 60_000 }

    public init(
        days: [ReplayDayListening] = [],
        totalMs: Int64 = 0,
        activeDays: Int = 0,
        peakDay: ReplayDayListening? = nil
    ) {
        self.days = days
        self.totalMs = totalMs
        self.activeDays = activeDays
        self.peakDay = peakDay
    }
}

extension ReplayListeningStats {
    /// Returns daily totals for the trailing `count` calendar days ending on `todayDate` (inclusive),
    /// spanning month and year boundaries and merging synced peer buckets without mutating disk.
    public func weeklyHighlights(days count: Int = 7, today todayDate: Date? = nil) -> ReplayWeeklyHighlights {
        flush()
        let clamped = max(1, count)
        let anchor = calendar.startOfDay(for: todayDate ?? now())
        let dates = (0..<clamped).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: anchor)
        }
        let months = Set(dates.map { ReplayMonth($0, calendar: calendar) })
        var totalsByKey: [String: Int64] = [:]
        for month in months {
            for bucket in mergedBuckets(for: month) {
                for (day, ms) in bucket.days where ms > 0 {
                    let key = String(format: "%@-%02d", bucket.month, day)
                    totalsByKey[key, default: 0] += ms
                }
            }
        }
        let entries = dates.map { date in
            let components = calendar.dateComponents([.year, .month, .day], from: date)
            let key = String(
                format: "%04d-%02d-%02d",
                components.year ?? 2000, components.month ?? 1, components.day ?? 1)
            return ReplayDayListening(date: date, dayKey: key, milliseconds: totalsByKey[key] ?? 0)
        }
        let totalMs = entries.reduce(Int64(0)) { $0 + $1.milliseconds }
        let activeDays = entries.count { $0.milliseconds > 0 }
        let peakDay = entries.filter { $0.milliseconds > 0 }.max { $0.milliseconds < $1.milliseconds }
        return ReplayWeeklyHighlights(days: entries, totalMs: totalMs, activeDays: activeDays, peakDay: peakDay)
    }
}
