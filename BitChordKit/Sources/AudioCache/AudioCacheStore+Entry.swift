import BitChordCore
import CryptoKit
import Foundation

extension AudioCacheStore {

    // MARK: Persistence

    func entry(for key: AudioCacheKey) -> Entry {
        if let entry = entries[key] { return entry }
        nextID += 1
        let entry = Entry(key: key, base: Self.fileBase(for: key), generation: nextID)
        entries[key] = entry
        return entry
    }

    func markDirty(_ entry: Entry, persistNow: Bool) {
        entry.dirty = true
        if persistNow {
            save(entry)
        } else if flushTask == nil {
            flushTask = Task {
                try? await Task.sleep(for: Self.flushDelay)
                await self.flushDirty()
            }
        }
    }

    /// Writes back every index with unsaved touches.
    func flushDirty() async {
        ensureLoaded()
        flushTask?.cancel()
        flushTask = nil
        for entry in entries.values where entry.dirty { save(entry) }
    }

    private func save(_ entry: Entry) {
        guard entries[entry.key] === entry else { return }
        if entry.needsBarrierSync {
            let localDescriptor = entry.descriptor
            if localDescriptor >= 0 {
                _ = fcntl(localDescriptor, F_BARRIERFSYNC)
            }
            entry.needsBarrierSync = false
        }
        let record = EntryRecord(
            version: Self.recordVersion,
            key: entry.key,
            contentLength: entry.contentLength,
            mimeType: entry.mimeType,
            contentType: entry.contentType,
            spans: entry.spans.map { SpanRecord(start: $0.start, length: $0.length, touched: $0.touched) }
        )
        do {
            try JSONEncoder().encode(record).write(to: recordURL(entry.base), options: .atomic)
            entry.dirty = false
        } catch {
            TrackLog.w(
                Self.category, "could not save the index of \(entry.key)", error: error, about: entry.key.trackID)
        }
    }

    struct LoadedEntry {
        let key: AudioCacheKey
        let base: String
        let contentLength: Int64?
        let mimeType: String?
        let contentType: String?
        let spans: [AudioCacheSpan]
        let dirty: Bool
    }

    nonisolated static func loadEntries(in directory: URL) -> [LoadedEntry] {
        let manager = FileManager.default
        let names = (try? manager.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        var loaded: [LoadedEntry] = []
        var described: Set<String> = []
        for name in names where name.hasSuffix(".json") {
            let base = String(name.dropLast(5))
            let recordURL = directory.appending(path: name)
            let dataURL = directory.appending(path: base + ".audio")
            guard let data = try? Data(contentsOf: recordURL),
                let record = try? JSONDecoder().decode(EntryRecord.self, from: data),
                record.version == recordVersion
            else {
                try? manager.removeItem(at: recordURL)
                continue
            }
            let size = (try? manager.attributesOfItem(atPath: dataURL.path(percentEncoded: false))[.size] as? NSNumber)?
                .int64Value
            guard let size else {
                // The bytes are gone; the index means nothing.
                try? manager.removeItem(at: recordURL)
                continue
            }
            let spans = record.spans
                .filter { $0.length > 0 && $0.start >= 0 && $0.start + $0.length <= size }
                .sorted { $0.start < $1.start }
                .reduce(into: [AudioCacheSpan]()) { kept, span in
                    if let last = kept.last, span.start < last.end { return }
                    kept.append(
                        AudioCacheSpan(key: record.key, start: span.start, length: span.length, touched: span.touched))
                }
            guard !spans.isEmpty else {
                try? manager.removeItem(at: recordURL)
                try? manager.removeItem(at: dataURL)
                continue
            }
            described.insert(base)
            loaded.append(
                LoadedEntry(
                    key: record.key, base: base, contentLength: record.contentLength, mimeType: record.mimeType,
                    contentType: record.contentType, spans: spans, dirty: spans.count != record.spans.count
                ))
        }
        for name in names where name.hasSuffix(".audio") && !described.contains(String(name.dropLast(6))) {
            try? manager.removeItem(at: directory.appending(path: name))
        }
        return loaded
    }

    // MARK: Files

    private nonisolated static func fileBase(for key: AudioCacheKey) -> String {
        SHA256.hash(data: Data(key.rawValue.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func dataURL(_ base: String) -> URL { directory.appending(path: base + ".audio") }
    func recordURL(_ base: String) -> URL { directory.appending(path: base + ".json") }

    func descriptor(for entry: Entry) -> Int32 {
        if entry.descriptor >= 0 {
            if let index = openFiles.firstIndex(of: entry.key) {
                openFiles.remove(at: index)
                openFiles.append(entry.key)
            }
            return entry.descriptor
        }
        let descriptor = open(dataURL(entry.base).path(percentEncoded: false), O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else { return -1 }
        entry.descriptor = descriptor
        openFiles.append(entry.key)
        while openFiles.count > Self.maxOpenFiles {
            let oldest = openFiles.removeFirst()
            if let other = entries[oldest], other !== entry { closeDescriptor(of: other) }
        }
        return descriptor
    }

    func closeDescriptor(of entry: Entry) {
        guard entry.descriptor >= 0 else { return }
        close(entry.descriptor)
        entry.descriptor = -1
        openFiles.removeAll { $0 == entry.key }
    }

    func write(_ data: Data, to entry: Entry, at offset: Int64) -> Bool {
        let localDescriptor = descriptor(for: entry)
        guard localDescriptor >= 0 else { return false }
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var done = 0
            while done < raw.count {
                let count = pwrite(localDescriptor, base + done, raw.count - done, off_t(offset) + off_t(done))
                if count < 0 {
                    if errno == EINTR { continue }
                    TrackLog.w(
                        Self.category, "write to \(entry.key) failed (errno \(errno)); streaming past the disk",
                        about: entry.key.trackID)
                    return false
                }
                done += count
            }
            return true
        }
    }

    func timestamp() -> Int64 {
        Int64((configuration.clock().timeIntervalSince1970 * 1_000).rounded())
    }

    // MARK: Errors

    static func attach(_ key: AudioCacheKey, to error: Error) -> Error {
        if case AudioCacheError.contentChanged(nil, let expected, let actual)? = error as? AudioCacheError {
            return AudioCacheError.contentChanged(key: key, expected: expected, actual: actual)
        }
        return error
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let url = error as? URLError, url.code == .cancelled { return true }
        return false
    }
}
