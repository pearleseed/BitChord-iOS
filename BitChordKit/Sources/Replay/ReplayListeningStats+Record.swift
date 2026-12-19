import BitChordCore
import Foundation

extension ReplayListeningStats {

    // MARK: Writing

    /// Adds `playedMs` of `song` to the current month.
    ///
    /// `countsAsPlay` separates the two things a listener means by "played": the minutes are what
    /// actually came out of the speaker and are added on every sample; a *play* is a whole listen
    /// and is counted once, by whoever is watching the track (see `ReplayListeningRecorder`, which
    /// holds the same threshold the scrobbler uses).
    public func record(_ song: Song, playedMs: Int64, countsAsPlay: Bool, at date: Date? = nil) {
        replayRecord(song, playedMs: playedMs, countsAsPlay: countsAsPlay, at: date ?? now())
    }

    public func replayRecord(_ song: Song, playedMs: Int64, countsAsPlay: Bool, at date: Date) {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        if playedMs <= 0 && !countsAsPlay { return }
        if song.videoId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        do {
            try recoverIfNeeded()
        } catch {
            let sample = PendingSample(song: song, milliseconds: playedMs, counts: countsAsPlay, date: date)
            state.withLock { $0.pendingSamples.append(sample) }
            return
        }
        let month = ReplayMonth(date, calendar: calendar)
        preloadBucketIfNeeded(month)
        let needsMonthPrune = state.withLock { state -> Bool in
            let timestamp = date
            var bucket = openOrCreateBucketLocked(month, state: &state)
            var track =
                bucket.tracks[song.videoId]
                ?? ReplayTrackEntry(
                    id: song.videoId, title: song.title, artist: song.artist,
                    album: song.albumName, albumId: song.albumId, artistId: song.artistId,
                    art: song.thumbnailUrl
                )
            track.milliseconds += playedMs
            track.last = Int64(timestamp.timeIntervalSince1970 * 1000)
            // Filled in as it becomes known: a track queued from search reaches the player with no
            // album, and the lookup that finds one lands while it is already playing.
            if track.album == nil { track.album = song.albumName }
            if track.albumId == nil { track.albumId = song.albumId }
            if track.artistId == nil { track.artistId = song.artistId }
            if track.art == nil { track.art = song.thumbnailUrl }
            if countsAsPlay { track.plays += 1 }
            bucket.tracks[song.videoId] = track

            // The lead artist, not the credit as a string. A track billed "Cheema Y & Gur Sidhu"
            // is not a third artist who happens to share both their names; the *lead* rather than
            // everyone named, which is the reading the rest of the app already makes (a row's
            // artist id points at whoever its page opens).
            if let lead = replayLeadArtist(of: song.artist) {
                facts?.noteReplayArtist(lead)
                let key = lead.lowercased()
                var artist = bucket.artists[key] ?? ReplayNameEntry(name: lead, art: song.thumbnailUrl)
                artist.milliseconds += playedMs
                if countsAsPlay { artist.plays += 1 }
                if artist.id == nil { artist.id = song.artistId }
                bucket.artists[key] = artist
            }

            let albumName = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !albumName.isEmpty {
                // Keyed on album *and* artist: "Greatest Hits" is not one release, and merging
                // every one of them into a single row is how a compilation nobody owns tops the
                // album chart.
                let key = replayAlbumKey(name: albumName, artist: song.artist)
                var album =
                    bucket.albums[key] ?? ReplayNameEntry(name: albumName, sub: song.artist, art: song.thumbnailUrl)
                album.milliseconds += playedMs
                if countsAsPlay { album.plays += 1 }
                if album.id == nil { album.id = song.albumId }
                bucket.albums[key] = album
            }

            let hour = calendar.component(.hour, from: timestamp)
            if (0..<24).contains(hour) { bucket.hours[hour] += playedMs }
            let day = calendar.component(.day, from: timestamp)
            bucket.days[day, default: 0] += playedMs
            if playedMs > 0 {
                bucket.dayTracks[day, default: [:]][song.videoId, default: 0] += playedMs
            }
            state.open[bucket.key] = bucket
            state.knownMonths.insert(month)
            state.dirty.insert(bucket.key)
            trimOpenBucketsLocked(state: &state)
            return state.knownMonths.count > Self.keepMonths
        }
        if needsMonthPrune {
            ioQueue.sync { pruneOverflowMonthsOnIOQueue() }
        }
    }

    public func noteMetadata(_ song: Song) {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard (try? recoverIfNeeded()) != nil else { return }
        updateMetadata(song)
    }

    private func updateMetadata(_ song: Song) {
        let keysToLoad = months()
        for month in keysToLoad {
            preloadBucketIfNeeded(month)
        }
        state.withLock { state in
            for month in keysToLoad {
                guard var bucket = state.open[month.key], var track = bucket.tracks[song.videoId] else { continue }
                if track.album == nil, let album = song.albumName {
                    track.album = album
                    let albumKey = replayAlbumKey(name: album, artist: track.artist)
                    var row =
                        bucket.albums[albumKey]
                        ?? ReplayNameEntry(
                            name: album, sub: track.artist, art: song.thumbnailUrl ?? track.art
                        )
                    row.milliseconds += track.milliseconds
                    row.plays += track.plays
                    if row.id == nil { row.id = song.albumId ?? track.albumId }
                    if row.art == nil { row.art = song.thumbnailUrl ?? track.art }
                    bucket.albums[albumKey] = row
                    state.dirty.insert(bucket.key)
                }
                if track.albumId == nil, let albumId = song.albumId {
                    track.albumId = albumId
                    state.dirty.insert(bucket.key)
                }
                if track.artistId == nil, let artistId = song.artistId {
                    track.artistId = artistId
                    if let lead = replayLeadArtist(of: track.artist) {
                        let artistKey = lead.lowercased()
                        if var row = bucket.artists[artistKey], row.id == nil {
                            row.id = artistId
                            bucket.artists[artistKey] = row
                        }
                    }
                    state.dirty.insert(bucket.key)
                }
                if track.art == nil, let art = song.thumbnailUrl {
                    track.art = art
                    state.dirty.insert(bucket.key)
                }
                bucket.tracks[song.videoId] = track
                state.open[bucket.key] = bucket
            }
            for (key, bucket) in state.open where bucket.tracks[song.videoId] != nil {
                state.dirty.insert(key)
            }
        }
    }

    /// Writes every changed month out. Called on a cadence rather than on every sample: the
    /// numbers are worth losing a few seconds of, and a music player has better uses for its disk
    /// than re-serialising a month every time a track ticks over.
    public func flush() {
        replayFlush()
    }

    public func replayFlush() {
        mutationLock.lock()
        defer { mutationLock.unlock() }
        guard (try? recoverIfNeeded()) != nil else { return }
        ioQueue.sync {
            ensureDiskPreparedOnIOQueue()
            let dirtyKeys = state.withLock { state -> [String] in
                let keys = Array(state.dirty)
                state.dirty.removeAll()
                return keys
            }
            var snapshots: [(String, ReplayStoredBucket)] = []
            for key in dirtyKeys {
                let held = state.withLock { $0.open[key] }
                guard var bucket = held else { continue }
                if bucket.unread, ReplayMonth(key: key) != nil {
                    if let loaded = try? load(key) {
                        var refreshed = OpenBucket(key: key, stored: loaded)
                        refreshed.absorb(bucket)
                        bucket = refreshed
                        let refreshedSnapshot = refreshed
                        state.withLock { $0.open[key] = refreshedSnapshot }
                    } else {
                        state.withLock { _ = $0.dirty.insert(key) }
                        continue
                    }
                }
                snapshots.append((key, bucket.snapshot()))
            }

            var wrote = false
            if !snapshots.isEmpty, let db = openDatabase() {
                let encoder = JSONEncoder()
                let nowSec = Date().timeIntervalSince1970
                do {
                    try db.transaction { conn in
                        for (key, snapshot) in snapshots {
                            let data = try encoder.encode(snapshot)
                            try conn.execute(
                                """
                                INSERT OR REPLACE INTO replay_months (month_key, payload, updated_at)
                                VALUES (?, ?, ?)
                                """,
                                bindings: [.text(key), .blob(data), .real(nowSec)]
                            )
                        }
                    }
                    wrote = true
                    for (key, _) in snapshots where store.exists("\(key).json") {
                        try? store.remove("\(key).json")
                    }
                } catch {
                    for (key, _) in snapshots {
                        state.withLock { _ = $0.dirty.insert(key) }
                    }
                }
            } else {
                for (key, snapshot) in snapshots {
                    do {
                        try store.save(snapshot, to: "\(key).json")
                        wrote = true
                    } catch {
                        state.withLock { _ = $0.dirty.insert(key) }
                    }
                }
            }
            pruneOverflowMonthsOnIOQueue()
            if wrote {
                state.withLock { state in
                    state.version += 1
                }
            }
        }
    }

    // MARK: Reading

    /// Invalidates cached Replay summaries after synced peer listening is updated or cleared.
    public func peersChanged() {
        state.withLock { state in
            state.version += 1
            state.cached = nil
        }
    }

    /// The Replay for `period`, merged off disk (this device's months plus synced peers). Flushes
    /// first so the page agrees with what has just been playing. Results are cached on every input
    /// to the merge (period, stored version, artist-facts revision, and — because "this month" and
    /// "this year" are relative — the day), since the Library tab asks for this often and usually
    /// for an unchanged answer.
    public func summary(for period: ReplayPeriod, today todayDate: Date? = nil) -> ReplaySummary {
        flush()
        let today = todayDate ?? now()
        let todayMonth = ReplayMonth(today, calendar: calendar)
        let dayKey = String(
            format: "%04d-%02d-%02d",
            calendar.component(.year, from: today),
            calendar.component(.month, from: today),
            calendar.component(.day, from: today))
        let factsRevision = facts?.replayFactsRevision ?? 0
        let (startVersion, cachedSummary): (Int64, ReplaySummary?) = state.withLock { state in
            if let cached = state.cached, cached.period == period, cached.version == state.version,
                cached.facts == factsRevision, cached.day == dayKey
            {
                return (state.version, cached.summary)
            }
            return (state.version, nil)
        }
        if let cachedSummary { return cachedSummary }

        var merger = ReplayBucketMerger()
        for month in allMonths() where period.covers(monthKey: month.key, today: todayMonth) {
            for bucket in mergedBuckets(for: month) {
                merger.add(bucket)
            }
        }
        let summary = merger.toSummary(
            period: period, label: period.label(today: today, calendar: calendar), facts: facts)
        state.withLock {
            $0.cached = Cached(
                period: period, version: startVersion, facts: factsRevision, day: dayKey, summary: summary)
        }
        return summary
    }

    /// Fixed-calendar-year aggregate for annual Replay (`YYYY-01` through `YYYY-12` in this store's
    /// local time zone), merging this device's buckets with synced peer buckets. Flushes pending
    /// in-memory plays first so live listening is included.
    public func year(_ year: Int) -> ReplayYearData {
        flush()
        var merger = ReplayBucketMerger()
        var combinedByMonth: [String: ReplayStoredBucket] = [:]
        var monthTops: [ReplayMonthTop] = []
        for month in allMonths() where month.year == year {
            let monthBuckets = mergedBuckets(for: month).filter { $0.month == month.key }
            guard !monthBuckets.isEmpty else { continue }
            for bucket in monthBuckets {
                merger.add(bucket)
            }
            let combined = monthBuckets.dropFirst().reduce(monthBuckets[0]) { acc, next in
                ReplayBucketMath.plus(acc, next)
            }
            combinedByMonth[month.key] = combined
            if let top = combined.tracks.max(by: {
                $0.milliseconds != $1.milliseconds ? $0.milliseconds < $1.milliseconds : $0.plays < $1.plays
            }) {
                let song = Song(
                    videoId: top.id, title: top.title, artist: top.artist,
                    thumbnailUrl: top.art, artistId: top.artistId,
                    albumId: top.albumId, albumName: top.album)
                monthTops.append(
                    ReplayMonthTop(
                        month: month,
                        song: ReplayRankedSong(song: song, ms: top.milliseconds, plays: top.plays)))
            }
        }
        let summary = merger.toSummary(period: .thisYear, label: String(year), facts: facts)
        let busiestDaySong = Self.busiestDaySong(
            for: summary.busiestDay, bucketsByMonth: combinedByMonth, mergedTracks: merger.tracks)
        return ReplayYearData(
            year: year, summary: summary, dayMs: merger.days, monthTops: monthTops, busiestDaySong: busiestDaySong)
    }

    /// Local bucket first, then every synced peer's copy of `month`.
    func mergedBuckets(for month: ReplayMonth) -> [ReplayStoredBucket] {
        var list: [ReplayStoredBucket] = []
        if let local = read(month.key) {
            list.append(local)
        }
        if let peerBuckets = peers?.buckets(for: month.key) {
            list.append(contentsOf: peerBuckets)
        }
        return list
    }

    private static func busiestDaySong(
        for isoDay: String?,
        bucketsByMonth: [String: ReplayStoredBucket],
        mergedTracks: [String: ReplayTrackEntry]
    ) -> Song? {
        guard let isoDay, isoDay.count == 10 else { return nil }
        let monthKey = String(isoDay.prefix(7))
        let dayPart = Int(isoDay.suffix(2))
        guard let bucket = bucketsByMonth[monthKey] else { return nil }
        if let dayPart, let perTrack = bucket.dayTracks?[dayPart],
            let winner = perTrack.max(by: { $0.value < $1.value })?.key,
            let entry = bucket.tracks.first(where: { $0.id == winner }) ?? mergedTracks[winner]
        {
            return Song(
                videoId: entry.id, title: entry.title, artist: entry.artist,
                thumbnailUrl: entry.art, artistId: entry.artistId,
                albumId: entry.albumId, albumName: entry.album)
        }
        // Fallback for legacy buckets written before per-day track totals existed.
        guard
            let top = bucket.tracks.max(by: {
                $0.milliseconds != $1.milliseconds ? $0.milliseconds < $1.milliseconds : $0.plays < $1.plays
            })
        else { return nil }
        return Song(
            videoId: top.id, title: top.title, artist: top.artist,
            thumbnailUrl: top.art, artistId: top.artistId,
            albumId: top.albumId, albumName: top.album)
    }

    /// Every local month with a file, oldest first. Unparseable files are ignored, never deleted here.
    /// Used by `exportAll()` and Drive push so only this device's own listening is exported/uploaded.
    public func months() -> [ReplayMonth] {
        ioQueue.sync {
            ensureDiskPreparedOnIOQueue()
            return state.withLock { state in
                state.knownMonths.union(state.open.keys.compactMap(ReplayMonth.init(key:))).sorted()
            }
        }
    }

    /// Union of local months and synced peer months, oldest first. Used when reading Replay views.
    public func allMonths() -> [ReplayMonth] {
        var combined = Set(months())
        if let peerMonths = peers?.months() {
            combined.formUnion(peerMonths)
        }
        return combined.sorted()
    }

    private func preloadBucketIfNeeded(_ month: ReplayMonth) {
        let needsLoad = state.withLock { state -> Bool in
            guard let held = state.open[month.key] else { return true }
            return held.unread
        }
        guard needsLoad else { return }
        ioQueue.sync {
            ensureDiskPreparedOnIOQueue()
            let alreadyLoaded = state.withLock { state -> Bool in
                guard let held = state.open[month.key] else { return false }
                return !held.unread
            }
            if alreadyLoaded { return }
            var loadedBucket: OpenBucket
            do {
                loadedBucket = OpenBucket(
                    key: month.key, stored: try load(month.key) ?? ReplayStoredBucket(month: month.key))
            } catch {
                loadedBucket = OpenBucket(key: month.key)
                loadedBucket.unread = true
            }
            let loadedSnapshot = loadedBucket
            state.withLock { state in
                var merged = loadedSnapshot
                if let held = state.open[month.key] {
                    if !held.unread { return }
                    merged.absorb(held)
                }
                state.open[month.key] = merged
                state.knownMonths.insert(month)
                trimOpenBucketsLocked(state: &state)
            }
        }
    }

    private func openOrCreateBucketLocked(_ month: ReplayMonth, state: inout State) -> OpenBucket {
        if let held = state.open[month.key] { return held }
        let bucket = OpenBucket(key: month.key)
        state.open[month.key] = bucket
        state.knownMonths.insert(month)
        return bucket
    }

    /// Only absence is empty. Preserve unreadable history for a later retry.
    func load(_ key: String) throws -> ReplayStoredBucket? {
        let bucket: ReplayStoredBucket?
        if let db = openDatabase(),
            let data = try db.query(
                "SELECT payload FROM replay_months WHERE month_key = ? LIMIT 1",
                bindings: [.text(key)],
                { $0.data(0) }
            ).first
        {
            bucket = try JSONDecoder().decode(ReplayStoredBucket.self, from: data)
        } else {
            bucket = try store.load(ReplayStoredBucket.self, from: "\(key).json")
        }
        if let bucket, bucket.month != key { throw BackupRestoreError.incompleteHistory }
        return bucket
    }

    func read(_ key: String) -> ReplayStoredBucket? {
        try? load(key)
    }

    private func pruneOverflowMonthsOnIOQueue() {
        let staleMonths = state.withLock { state -> [ReplayMonth] in
            let existing = state.knownMonths.union(state.open.keys.compactMap(ReplayMonth.init(key:))).sorted()
            guard existing.count > Self.keepMonths else { return [] }
            let stale = Array(existing.prefix(existing.count - Self.keepMonths))
            for month in stale {
                state.knownMonths.remove(month)
                state.open.removeValue(forKey: month.key)
                state.dirty.remove(month.key)
            }
            return stale
        }
        guard !staleMonths.isEmpty else { return }
        if let db = openDatabase() {
            try? db.transaction { conn in
                for stale in staleMonths {
                    try conn.execute(
                        "DELETE FROM replay_months WHERE month_key = ?",
                        bindings: [.text(stale.key)]
                    )
                }
            }
        }
        for stale in staleMonths {
            try? store.remove("\(stale.key).json")
            try? store.remove("\(stale.key).json.migrated")
        }
    }

    private func trimOpenBucketsLocked(state: inout State) {
        for key in Array(state.open.keys) {
            guard var bucket = state.open[key] else { continue }
            trim(&bucket.tracks, limit: Self.maxTracks) { $0.milliseconds }
            trim(&bucket.artists, limit: Self.maxNames) { $0.milliseconds }
            trim(&bucket.albums, limit: Self.maxNames) { $0.milliseconds }
            state.open[key] = bucket
        }
    }

    private func trim<Value>(_ map: inout [String: Value], limit: Int, weight: (Value) -> Int64) {
        if map.count <= limit { return }
        let victims = map.sorted { weight($0.value) < weight($1.value) }.prefix(map.count - limit)
        for victim in victims { map.removeValue(forKey: victim.key) }
    }
}
