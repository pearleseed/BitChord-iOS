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
        if playedMs <= 0 && !countsAsPlay { return }
        if song.videoId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return }
        lock.withLock {
            let timestamp = date
            let month = ReplayMonth(timestamp, calendar: calendar)
            let bucket = bucketFor(month)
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
            dirty.insert(bucket.key)
        }
    }

    /// Backfills metadata for a track whose lookup has just landed (the artist page, the album),
    /// in every month that holds the track.
    ///
    /// The player asks this same question while its screen is up, but most listening happens with
    /// the phone in a pocket — exactly the listening that would otherwise go uncredited on the
    /// album chart. The app calls this when its track-links lookup resolves. Totals are untouched;
    /// only missing metadata fills in, and a track whose album arrives late contributes the
    /// minutes it already banked to that album's row — as if the album had been known when they
    /// played. Calling twice is a no-op: only nil fields fill.
    public func noteMetadata(_ song: Song) {
        lock.withLock {
            for key in monthsLocked() {
                let bucket = bucketFor(key)
                guard var track = bucket.tracks[song.videoId] else { continue }
                if track.album == nil, let album = song.albumName {
                    track.album = album
                    // The minutes were banked before the album was known; move them onto the
                    // album's own row now, creating it when this track is its first.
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
                    dirty.insert(bucket.key)
                }
                if track.albumId == nil, let albumId = song.albumId {
                    track.albumId = albumId
                    dirty.insert(bucket.key)
                }
                if track.artistId == nil, let artistId = song.artistId {
                    track.artistId = artistId
                    // The artist row exists already (it is keyed by name, which was always
                    // known); it just never got a page to open.
                    if let lead = replayLeadArtist(of: track.artist) {
                        let artistKey = lead.lowercased()
                        if var row = bucket.artists[artistKey], row.id == nil {
                            row.id = artistId
                            bucket.artists[artistKey] = row
                        }
                    }
                    dirty.insert(bucket.key)
                }
                if track.art == nil, let art = song.thumbnailUrl {
                    track.art = art
                    dirty.insert(bucket.key)
                }
                bucket.tracks[song.videoId] = track
            }
            // monthsLocked also covers open buckets with no file yet.
            for (key, bucket) in open where bucket.tracks[song.videoId] != nil {
                dirty.insert(key)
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
        let pending: [(String, ReplayStoredBucket)] = lock.withLock {
            let keys = dirty
            dirty.removeAll()
            return keys.compactMap { key -> (String, ReplayStoredBucket)? in
                guard var bucket = open[key] else { return nil }
                if bucket.unread, let month = ReplayMonth(key: key) { bucket = bucketFor(month) }
                if bucket.unread {
                    // Still unreadable: saving now would put these plays alone over the month on
                    // disk. They stay dirty and are written once the file reads.
                    dirty.insert(key)
                    return nil
                }
                return (key, bucket.snapshot())
            }
        }
        var wrote = false
        for (key, snapshot) in pending {
            do {
                try store.save(snapshot, to: "\(key).json")
                wrote = true
            } catch {
                // A failed write re-dirties so the numbers aren't silently dropped; the next
                // flush retries. (Logging lives in the app; this module has no Logger of its own.)
                lock.withLock { _ = dirty.insert(key) }
            }
        }
        if wrote { lock.withLock { version += 1 } }
    }

    // MARK: Reading

    /// Invalidates cached Replay summaries after synced peer listening is updated or cleared.
    public func peersChanged() {
        lock.withLock {
            version += 1
            cached = nil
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
        let (startVersion, cachedSummary): (Int64, ReplaySummary?) = lock.withLock {
            if let cached, cached.period == period, cached.version == version,
                cached.facts == factsRevision, cached.day == dayKey
            {
                return (version, cached.summary)
            }
            return (version, nil)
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
        lock.withLock {
            cached = Cached(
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
            for: summary.busiestDay,
            bucketsByMonth: combinedByMonth,
            mergedTracks: merger.tracks)
        return ReplayYearData(
            year: year,
            summary: summary,
            dayMs: merger.days,
            monthTops: monthTops,
            busiestDaySong: busiestDaySong)
    }

    /// Local bucket first, then every synced peer's copy of `month`.
    private func mergedBuckets(for month: ReplayMonth) -> [ReplayStoredBucket] {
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
        lock.withLock { monthsLocked() }
    }

    /// Union of local months and synced peer months, oldest first. Used when reading Replay views.
    public func allMonths() -> [ReplayMonth] {
        var combined = Set(months())
        if let peerMonths = peers?.months() {
            combined.formUnion(peerMonths)
        }
        return combined.sorted()
    }

    private func monthsLocked() -> [ReplayMonth] {
        var months = Set(open.keys.compactMap(ReplayMonth.init(key:)))
        if let names = try? store.fileNames() {
            for name in names {
                if let month = ReplayMonth(fileName: name) { months.insert(month) }
            }
        }
        return months.sorted()
    }

    private func bucketFor(_ month: ReplayMonth) -> OpenBucket {
        let held = open[month.key]
        if let held, !held.unread { return held }
        let bucket: OpenBucket
        do {
            bucket = OpenBucket(key: month.key, stored: try load(month.key) ?? ReplayStoredBucket(month: month.key))
        } catch {
            // The file is there but can't be read right now (file protection before the first
            // unlock, a passing file-system error). Taking it for an empty month would write that
            // over it on the next flush, so plays are held apart until a later call reads it.
            if let held { return held }
            bucket = OpenBucket(key: month.key)
            bucket.unread = true
        }
        if let held { bucket.absorb(held) }
        open[month.key] = bucket
        prune()
        return bucket
    }

    /// The month on disk, or nil when it has no file or the file is corrupt. Throws when the file
    /// is there but can't be read, so a caller can tell that apart from an empty month.
    func load(_ key: String) throws -> ReplayStoredBucket? {
        do {
            return try store.load(ReplayStoredBucket.self, from: "\(key).json")
        } catch is DecodingError {
            // Corrupt months are discarded (and overwritten on the next flush) rather than crashing
            // the page: one bad file must not take the whole Replay with it.
            return nil
        }
    }

    func read(_ key: String) -> ReplayStoredBucket? {
        try? load(key)
    }

    /// Keeps the folder to `keepMonths` and each open bucket to its entry caps.
    private func prune() {
        let existing = monthsLocked()
        if existing.count > Self.keepMonths {
            for stale in existing.prefix(existing.count - Self.keepMonths) {
                try? store.remove("\(stale.key).json")
                open.removeValue(forKey: stale.key)
            }
        }
        for bucket in open.values {
            trim(&bucket.tracks, limit: Self.maxTracks) { $0.milliseconds }
            trim(&bucket.artists, limit: Self.maxNames) { $0.milliseconds }
            trim(&bucket.albums, limit: Self.maxNames) { $0.milliseconds }
        }
    }

    private func trim<Value>(_ map: inout [String: Value], limit: Int, weight: (Value) -> Int64) {
        if map.count <= limit { return }
        let victims = map.sorted { weight($0.value) < weight($1.value) }.prefix(map.count - limit)
        for victim in victims { map.removeValue(forKey: victim.key) }
    }
}

extension ReplayListeningStats {

    // MARK: Backup

    /// Every bucket, for `ReplayBackup`.
    public func exportAll() -> [ReplayStoredBucket] {
        flush()
        return months().compactMap { read($0.key) }
    }

    /// Replaces everything held with `buckets`.
    ///
    /// A replace rather than a merge, and deliberately so: an import is a restore onto a new
    /// device, and two copies of the same month added together would silently double every number
    /// on the page with no way to tell afterwards.
    ///
    /// Throws on the first month it cannot write, so a restore that fell short says so instead of
    /// reporting success.
    public func importAll(_ buckets: [ReplayStoredBucket]) throws {
        try lock.withLock {
            open.removeAll()
            dirty.removeAll()
            version += 1
            cached = nil
            // Written before anything is removed, so a restore cut short leaves too much rather
            // than nothing; the months the backup lacks go only once every month is on disk.
            var written: Set<String> = []
            for bucket in buckets {
                guard ReplayMonth(key: bucket.month) != nil else { continue }
                let name = "\(bucket.month).json"
                try store.save(bucket, to: name)
                written.insert(name)
            }
            for name in (try? store.fileNames()) ?? [] where !written.contains(name) {
                try? store.remove(name)
            }
        }
    }
}
