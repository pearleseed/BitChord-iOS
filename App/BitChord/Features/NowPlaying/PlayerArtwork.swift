import BitChordCore
import Canvas
import MediaPlayer
import Observation
import PlaybackQueue
import SwiftUI
import Theming

// Ports PlayerState.kt's PlayerArtwork (one cover for every surface, whether it has loaded, and
// the bounded retries after a failure) and the artwork halves of NowPlayingScreen.kt: the sleeve,
// the full-bleed banner it dissolves into, and the stats for nerds on its foot.

// MARK: - The cover

/// The player's cover: loaded once at the player's size and shared by the sleeve, the banner, the
/// thumbnail over a panel and the landscape sleeve, so none of them reloads it.
///
/// A cover that fails gets a few more goes, spaced out: the usual reason is no network at all,
/// and past a few tries the placeholder tile is the honest thing to draw.
@MainActor
@Observable
final class PlayerArtworkLoader {
    nonisolated static let retries = 3
    nonisolated static let retryDelay: TimeInterval = 1.5

    private(set) var url: URL?
    private(set) var image: UIImage?
    /// Which go at this cover we are on.
    private(set) var attempt = 0

    var loaded: Bool { image != nil }

    typealias Fetch = @Sendable (URL) async -> UIImage?

    @ObservationIgnored private let fetch: Fetch
    @ObservationIgnored private let retryDelay: TimeInterval

    init(
        initialURL: URL? = nil,
        retryDelay: TimeInterval = PlayerArtworkLoader.retryDelay,
        fetch: @escaping Fetch = { await ArtworkImageCache.shared.image(for: $0) }
    ) {
        self.retryDelay = retryDelay
        self.fetch = fetch
        if let initialURL, let cached = ArtworkImageCache.shared.memoryImage(for: initialURL) {
            self.url = initialURL
            self.image = cached
        }
    }

    /// The cover for `song` at the player's size (the widget and the lock screen ask for the same
    /// rung, so one fetch serves all of them).
    static func url(for song: Song?) -> URL? {
        Artwork.resized(song?.thumbnailUrl, to: ArtworkSize.player).flatMap(URL.init(string:))
    }

    private struct RetainedStandIn {
        let videoId: String
        let url: URL
        let image: UIImage
    }

    private static var retainedStandIn: RetainedStandIn?

    /// Keeps the current mini-player thumbnail in memory so expanding Now Playing after a memory
    /// warning never reads or decodes from disk during view evaluation.
    static func retainStandIn(_ image: UIImage, for song: Song, url: URL) {
        retainedStandIn = RetainedStandIn(videoId: song.videoId, url: url, image: image)
    }

    static func clearStandIn() {
        retainedStandIn = nil
    }

    /// The mini player's cover: what the first frames of a flight show while the player's own
    /// 1200 px cover is still loading, instead of the placeholder tile over a cover the mini player
    /// is plainly showing. Uses only in-memory images (the retained mini-player thumbnail for this
    /// track, then the image cache) so view evaluation never hits disk.
    static func standIn(for song: Song?) -> UIImage? {
        guard let song,
            let url = Artwork.resized(song.thumbnailUrl, to: ArtworkSize.row).flatMap(URL.init(string:))
        else {
            return nil
        }
        if let retained = retainedStandIn, retained.videoId == song.videoId, retained.url == url {
            return retained.image
        }
        return ArtworkImageCache.shared.memoryImage(for: url, pixels: ArtworkSize.row)
    }

    /// Loads `url`, retrying a failure up to ``retries`` times. Call from `.task(id: url)`.
    func load(_ url: URL?) async {
        guard !Task.isCancelled else { return }
        if url != self.url {
            self.url = url
            attempt = 0
            // Two tracks off one album share a cover: keep it on screen rather than blanking it.
            if url == nil { image = nil }
        }
        guard let url else { return }
        if let cached = ArtworkImageCache.shared.memoryImage(for: url) {
            if image !== cached { image = cached }
            return
        }
        while !Task.isCancelled {
            let fetched = await fetch(url)
            guard !Task.isCancelled, url == self.url else { return }
            if let fetched {
                image = fetched
                return
            }
            guard attempt < Self.retries else {
                image = nil
                return
            }
            attempt += 1
            try? await Task.sleep(for: .seconds(retryDelay))
        }
    }
}

// MARK: - Warming

/// Warms the covers a skip is about to show: the next and previous queue entries' player cover,
/// mesh, tint and blurred backdrop, so the swap paints them on its first frame. Everything is read
/// at the URL and size the player itself asks for, and the colour reads take the cover's bytes from
/// the image cache, so each neighbour costs one download and nothing is fetched twice.
///
/// Like the list prefetch it has no data-saver gate: the app has no such setting to read.
@MainActor
final class PlayerArtworkWarmer {
    /// Skipping through several tracks in a row warms only where it comes to rest.
    nonisolated static let settleDelay: Duration = .seconds(1.5)

    private let images: ArtworkImageCache
    private let palettes: ArtworkPaletteCache
    private let delay: Duration
    private var pending: Task<Void, Never>?

    init(
        images: ArtworkImageCache = .shared, palettes: ArtworkPaletteCache = .shared,
        delay: Duration = PlayerArtworkWarmer.settleDelay
    ) {
        self.images = images
        self.palettes = palettes
        self.delay = delay
    }

    /// The entries a skip back or forward lands on.
    static func neighbours(in state: PlaybackQueueState) -> [Song] {
        [state.previousIndex, state.nextIndex].compactMap {
            $0.flatMap { state.songs.indices.contains($0) ? state.songs[$0] : nil }
        }
    }

    /// Current track first so tapping the mini player finds it warm, followed by unique neighbours.
    static func targets(in state: PlaybackQueueState) -> [Song] {
        var seen = Set<String>()
        return ([state.currentSong].compactMap { $0 } + neighbours(in: state)).filter {
            seen.insert($0.videoId).inserted
        }
    }

    /// Warms `songs` once the queue has stayed put for ``settleDelay``.
    func schedule(_ songs: [Song]) {
        pending?.cancel()
        pending = Task { [self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await warm(songs)
        }
    }

    func warm(_ songs: [Song]) async {
        let urls = songs.compactMap(PlayerArtworkLoader.url(for:))
        let size = ArtworkSize.player
        for url in urls {
            // Unsized, the key the player draws its cover from.
            async let cover = images.image(for: url)
            async let mesh = palettes.mesh(for: url, artPixels: size)
            async let seed = palettes.seed(for: url, artPixels: size)
            async let blur = palettes.blurredArtwork(for: url, artPixels: size)
            _ = await (cover, mesh, seed, blur)
        }
    }
}

// MARK: - Now Playing artwork

/// Both roles stay in the same keyed stack, so promoting a prepared video
/// preserves its player layer, first frame and playback position.
struct PlayerArtworkSurface: View {
    enum Style { case sleeve, banner, landscape }

    let style: Style
    let image: UIImage?
    var mixOutgoingImage: UIImage?
    var mixProgress: Double = 0
    var canvas: PlayerCanvasModel?
    var isPlaying = false
    var pausedForTransition = false
    var onCanvasFrame: ((ArtworkPixels) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let blending = mixOutgoingImage != nil && mixProgress < 1
        let audioProgress = blending ? max(0, mixProgress) : 1
        let progress = canvas?.mix.window?.reveal(audioProgress) ?? audioProgress
        let layers =
            canvas?.mix.layers(
                current: canvas?.canvas, portrait: style == .banner, progress: audioProgress) ?? []
        let liveIncoming = canvas?.mix.sealed == true && layers.contains { $0.aboveCover }
        // Overlays keep a filled image from widening the dock's proposed bounds.
        Color.black.opacity(style == .sleeve ? 0.18 : 0)
            .overlay {
                ZStack {
                    if blending, let mixOutgoingImage {
                        Color.clear.overlay { Image(uiImage: mixOutgoingImage).resizable().scaledToFill() }
                    }
                    Color.clear.overlay { still }
                        .opacity(liveIncoming && blending ? 0 : progress)
                        .zIndex(2)
                    ForEach(layers) { layer in
                        clip(layer)
                            .opacity(layer.opacity)
                            .zIndex(layer.aboveCover ? 3 : 1)
                            .transition(.identity)
                    }
                }
            }
    }

    @ViewBuilder private var still: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .contentTransition(.opacity)
                .animation(
                    reduceMotion || mixOutgoingImage != nil ? nil : .easeInOut(duration: 0.24),
                    value: ObjectIdentifier(image))
        } else if style == .sleeve {
            Image(systemName: AppSymbol.musicNote)
                .font(.largeTitle.weight(.medium))
                .foregroundStyle(.white.opacity(0.35))
        }
    }

    @ViewBuilder private func clip(_ layer: CanvasMix.Layer) -> some View {
        let video = PlayerCanvasView(
            canvas: layer.clip, isPlaying: isPlaying,
            pausedForTransition: pausedForTransition || layer.paused,
            decoders: canvas?.mix.decoders,
            onRenderedChange: { [weak canvas] ready in
                canvas?.mix.display(layer.id, ready: ready)
            },
            onFrame: layer.aboveCover && !layer.paused ? onCanvasFrame : nil)
        if style == .sleeve { video } else { video.dockClipFade() }
    }
}

// MARK: - Stats for nerds

/// The measured stream on the foot of the sleeve, and under it what Automix's analysis is doing.
/// A shadow keeps the white line legible over a pale stretch of cover.
struct PlayerNerdStatsOverlay: View {
    let statsLine: String?
    let automixLine: String?
    var body: some View {
        VStack(spacing: 1) {
            if let statsLine {
                Text(statsLine)
                    .foregroundStyle(.white.opacity(0.65))
                    .accessibilityIdentifier("nowPlaying.nerdStats")
            }
            if let automixLine {
                Text(automixLine).foregroundStyle(.white.opacity(0.5))
            }
        }
        .font(.caption2.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .multilineTextAlignment(.center)
        .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .allowsHitTesting(false)
    }
}
