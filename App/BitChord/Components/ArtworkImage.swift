import BitChordCore
import CryptoKit
import ImageIO
import SwiftUI
import Theming
import UIKit
import os

// Ports ui/components/RemoteArtwork.kt and the image loader BitChordApplication.kt configured for
// Coil: a memory cache sized to a share of RAM under an absolute ceiling, a 100 MB disk cache
// under Caches, and a short fade so covers develop rather than flicker in.

/// Artwork loading with a memory and a disk cache. Thread-safe; one per process.
final class ArtworkImageCache: Sendable {
    static let shared = ArtworkImageCache()

    /// Coil's disk budget in BitChordApplication.kt.
    static let diskLimitBytes: Int64 = 100 * 1024 * 1024

    /// Coil sizes its memory cache as a share of the *app's* memory; a share of device RAM grows
    /// with the phone instead, so the budget is also held to an absolute ceiling. Android's own
    /// 20% of a 256-512 MB heap is 50-100 MB, so 150 MB is an Android-scale figure with headroom.
    static let memoryBudgetCeilingBytes: Int = 150 * 1024 * 1024

    /// The decoded-image budget for a device with `physicalMemory` bytes of RAM: 20% of RAM,
    /// as Android's MemoryCache.maxSizePercent(0.20), counted in decoded bytes, and never over
    /// ``memoryBudgetCeilingBytes`` whatever the device ships with.
    static func memoryBudgetBytes(physicalMemory: UInt64) -> Int {
        min(Int(Double(physicalMemory) * 0.2), memoryBudgetCeilingBytes)
    }

    /// What this cache's memory budget came out at, in decoded bytes.
    let memoryBudgetBytes: Int

    private struct State: Sendable {
        /// Downloads (or disk reads) running, per URL: every size of a cover shares one.
        var fetches: [URL: Task<Data?, Never>] = [:]
        /// Decodes running, per memory key: rows showing the same cover at one size share one.
        var decodes: [String: Task<UIImage?, Never>] = [:]
        /// Covers ``diskImage(for:pixels:)`` found missing or unreadable, so a body pass that asks
        /// again costs nothing; cleared when a load puts the cover in memory.
        var diskMisses: Set<String> = []
        var trimScheduled = false
    }

    /// Decoded covers, one per URL and drawn size (see ``memoryKey(_:_:)``).
    private let memoryBox = UncheckedSendableBox(NSCache<NSString, UIImage>())
    var memory: NSCache<NSString, UIImage> { memoryBox.value }
    private let directory: URL
    private let session: URLSession
    private let state = OSAllocatedUnfairLock(initialState: State())
    var decodes: [String: Task<UIImage?, Never>] {
        get { state.withLock { $0.decodes } }
        set { state.withLock { $0.decodes = newValue } }
    }
    private static let signposter = OSSignposter(subsystem: "com.music.bitchord", category: "Artwork")

    /// `Library/Caches/BitChord/Artwork`, where the shared cache keeps its files.
    static var defaultDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "BitChord/Artwork", directoryHint: .isDirectory)
    }

    init(directory: URL? = nil, session: URLSession = BitChordHTTP.session) {
        self.directory = directory ?? Self.defaultDirectory
        self.session = session
        let budget = Self.memoryBudgetBytes(physicalMemory: ProcessInfo.processInfo.physicalMemory)
        memoryBudgetBytes = budget
        memory.totalCostLimit = budget
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
        // A cache left over its disk budget — after a lowered limit, or a heavy session that ended
        // before the debounced trim ran — is reclaimed here too: trimming otherwise waits for the
        // next network load, so an over-budget directory would sit that way across launches.
        // The task holds the cache until it is done, so the trim runs whoever drops the cache first.
        Task.detached(priority: .utility) {
            self.trim(to: Self.diskLimitBytes)
        }
    }

    /// The memory cache's key. A cover decoded for a box of `pixels` is its own bitmap: the same
    /// URL (a video thumbnail carries no size hint) can be drawn in a row and in the player.
    private static func memoryKey(_ url: URL, _ pixels: Int?) -> String {
        (pixels.map { "\($0)|" } ?? "") + url.absoluteString
    }

    /// The decoded image already in memory, if any. Cheap enough to call from a view body.
    /// `pixels` is the box it's drawn in, as passed to ``image(for:pixels:)``.
    func memoryImage(for url: URL, pixels: Int? = nil) -> UIImage? {
        memory.object(forKey: Self.memoryKey(url, pixels) as NSString)
    }

    func seedMemory(_ image: UIImage, for url: URL, pixels: Int? = nil) {
        remember(image, forKey: Self.memoryKey(url, pixels))
    }

    func removeMemory(for url: URL, pixels: Int? = nil) {
        memory.removeObject(forKey: Self.memoryKey(url, pixels) as NSString)
    }

    /// The cover's disk copy decoded here and now, for the one frame that can't wait for a task:
    /// a thumbnail-sized read, so a few milliseconds, and nil for anything not already on disk.
    /// Tried once per cover: a hit is kept in memory and a miss is remembered, so a body pass that
    /// asks again is a memory read either way.
    func diskImage(for url: URL, pixels: Int) -> UIImage? {
        let key = Self.memoryKey(url, pixels)
        guard !url.isFileURL, !state.withLock({ $0.diskMisses.contains(key) }) else { return nil }
        guard let data = try? Data(contentsOf: diskURL(for: url)), let image = Self.decode(data, pixels: pixels) else {
            _ = state.withLock { $0.diskMisses.insert(key) }
            return nil
        }
        remember(image, forKey: key)
        return image
    }

    private func remember(_ image: UIImage, forKey key: String) {
        let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
        memory.setObject(image, forKey: key as NSString, cost: cost)
        _ = state.withLock { $0.diskMisses.remove(key) }
    }

    /// Memory, then disk, then the network, decoded for a box `pixels` on its long edge (nil: the
    /// picture's own size). Concurrent requests share one download, and one decode per size.
    /// At `.userInitiated`, as the colour reads that join its download: it's on screen.
    func image(for url: URL, pixels: Int? = nil) async -> UIImage? {
        if let hit = memoryImage(for: url, pixels: pixels) { return hit }
        return await decodeTask(url, pixels: pixels, priority: .userInitiated).value
    }

    /// Starts loading covers a list is about to show, so their rows draw them from memory on their
    /// first frame (UICollectionView's prefetching; a lazy stack has none). Below on-screen covers'
    /// priority; one already in memory or on its way costs nothing.
    func prefetch(_ urls: some Sequence<URL>, pixels: Int) {
        for url in urls where memoryImage(for: url, pixels: pixels) == nil {
            _ = decodeTask(url, pixels: pixels, priority: .utility)
        }
    }

    /// The cover's encoded bytes, for the colour reads (tint, mesh, blur): the disk copy of a cover
    /// already drawn, else the download that draws it, joined if one is running. So a cover shown
    /// and coloured is downloaded once, as Coil serves both on Android.
    func data(for url: URL) async -> Data? {
        await fetchTask(url, priority: .userInitiated).value
    }

    /// The decode of `url` for `pixels`, joined if one is running. Detached, so it runs off the
    /// main thread and finishes into the cache even when the row that asked has scrolled away.
    private func decodeTask(_ url: URL, pixels: Int?, priority: TaskPriority) -> Task<UIImage?, Never> {
        let key = Self.memoryKey(url, pixels)
        return state.withLock { state in
            if let running = state.decodes[key] { return running }
            // Registered under the lock, so the task can't finish (and deregister) first.
            let made = Task.detached(priority: priority) { [weak self] () -> UIImage? in
                guard let self else { return nil }
                defer { self.state.withLock { $0.decodes[key] = nil } }
                guard let data = await self.fetchTask(url, priority: priority).value else { return nil }
                guard let image = Self.decode(data, pixels: pixels) else {
                    // Kept bytes that don't decode go, so the next request downloads the cover
                    // again rather than reading the same broken file (a disk hit is a use, so
                    // the trim would never take it).
                    if !url.isFileURL { try? FileManager.default.removeItem(at: self.diskURL(for: url)) }
                    return nil
                }
                self.remember(image, forKey: key)
                return image
            }
            state.decodes[key] = made
            return made
        }
    }

    /// The bytes at `url`: a file URL's own, else the disk copy, else one download shared by every
    /// caller and kept on disk once it proves to be a picture.
    private func fetchTask(_ url: URL, priority: TaskPriority) -> Task<Data?, Never> {
        state.withLock { state in
            if let running = state.fetches[url] { return running }
            let made = Task.detached(priority: priority) { [weak self] () -> Data? in
                guard let self else { return nil }
                defer { self.state.withLock { $0.fetches[url] = nil } }
                return await self.fetch(url)
            }
            state.fetches[url] = made
            return made
        }
    }

    private func fetch(_ url: URL) async -> Data? {
        if url.isFileURL { return try? Data(contentsOf: url) }
        let file = diskURL(for: url)
        if let data = try? Data(contentsOf: file) {
            touch(file)
            return data
        }
        guard let (data, response) = try? await session.data(from: url),
            (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
            // An error page served with a 200 must not be cached as the cover.
            CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType) != nil
        else { return nil }
        try? data.write(to: file, options: .atomic)
        trimIfNeeded()
        return data
    }

    /// A disk hit is a use, so trimming evicts the least recently used first.
    private func touch(_ file: URL) {
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
    }

    /// Decoded off the main thread so scrolling never pays for it, and at the size it's drawn when
    /// the caller says (Coil decodes to the view's size): ImageIO's thumbnail decoder reads a large
    /// JPEG at a fraction of the work, and the bitmap kept is the box's, not the download's. A
    /// widescreen picture keeps its short side at `pixels`, so it still fills a square box cropped.
    static func decode(_ data: Data, pixels: Int?) -> UIImage? {
        let state = signposter.beginInterval(
            "decode", id: signposter.makeSignpostID(), "\(data.count) bytes for \(pixels ?? 0) px")
        defer { signposter.endInterval("decode", state) }
        if let pixels, pixels > 0,
            let source = CGImageSourceCreateWithData(
                data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            min(width, height) > pixels
        {
            let short = min(width, height)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                // The long edge that puts the short one at `pixels`, rounded up.
                kCGImageSourceThumbnailMaxPixelSize: (pixels * max(width, height) + short - 1) / short
            ]
            if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return UIImage(cgImage: thumbnail)
            }
        }
        guard let image = UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
    }

    private func diskURL(for url: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: digest)
    }

    private func trimIfNeeded() {
        let shouldRun: Bool = state.withLock { state in
            guard !state.trimScheduled else { return false }
            state.trimScheduled = true
            return true
        }
        guard shouldRun else { return }
        Task.detached(priority: .background) { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self else { return }
            self.trim(to: Self.diskLimitBytes)
            self.state.withLock { $0.trimScheduled = false }
        }
    }

    /// Evicts the least recently used files until the cache fits `limit`.
    func trim(to limit: Int64) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
        else { return }
        var entries = files.compactMap { file -> (URL, Int64, Date)? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        guard total > limit else { return }
        entries.sort { $0.2 < $1.2 }
        for entry in entries where total > limit {
            // A cache hit touches the file as it reads it: re-check just before evicting, so a
            // file touched after this listing is kept and what goes is genuinely the least
            // recently used rather than artwork the user is looking at right now. The listing
            // cached its values on the URL, so drop those first or this reads the stale date back.
            var current = entry.0
            current.removeAllCachedResourceValues()
            if let values = try? current.resourceValues(forKeys: [.contentModificationDateKey]),
                let date = values.contentModificationDate,
                date != entry.2
            {
                continue
            }
            try? FileManager.default.removeItem(at: entry.0)
            total -= entry.1
        }
    }

    /// Bytes on disk.
    func diskUsage() -> Int64 {
        let files =
            (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey]))
            ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// "Clear image cache": empties both caches. Returns the bytes freed on disk.
    @discardableResult
    func clear() -> Int64 {
        let freed = diskUsage()
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return freed
    }
}

/// The colour reads (tint, mesh, blur) decode the artwork cache's own bytes: a cover on screen
/// gives its colours with no request, and one not fetched yet is fetched once, for both, through
/// the cache's session (the app's ``BitChordHTTP``).
struct ArtworkCacheLoader: ArtworkImageLoading {
    let cache: ArtworkImageCache

    func loadArtwork(from url: URL, fittingLongestSide side: Int) async throws -> ArtworkPixels {
        guard let data = await cache.data(for: url) else { throw URLError(.resourceUnavailable) }
        guard let pixels = ArtworkPixels(imageData: data, fittingLongestSide: side) else {
            throw ArtworkLoadingError.undecodable
        }
        return pixels
    }
}

extension ArtworkPaletteCache {
    /// The colour reads every surface shares, out of ``ArtworkImageCache/shared``.
    static let shared = ArtworkPaletteCache(loader: ArtworkCacheLoader(cache: .shared))
}

extension View {
    /// When this list item appears, starts loading the covers of the `ahead` items after it, each
    /// item's `covers` at `pixels` (the size its row draws them), so a scroll finds them in memory.
    /// Twenty rows is about an iPad screen; Compose prefetches only the next item.
    func prefetchingCovers<Item>(
        after index: Int, in items: [Item], ahead: Int = 20, pixels: Int = ArtworkSize.row,
        covers: @escaping (Item) -> [String?]
    ) -> some View {
        onAppear {
            let urls = items.dropFirst(index + 1).prefix(ahead).flatMap(covers)
                .compactMap { Artwork.resized($0, to: pixels).flatMap(URL.init(string:)) }
            ArtworkImageCache.shared.prefetch(urls, pixels: pixels)
        }
    }
}
