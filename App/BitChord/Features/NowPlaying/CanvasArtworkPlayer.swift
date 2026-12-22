import AVFoundation
import BitChordCore
import Canvas
import CoreImage
import Downloads
import Observation
import SwiftUI
import Theming
import UIKit

// Ports ui/player/PlayerState.kt's `rememberCanvasArtwork` (which clip belongs to the playing
// track) and ui/player/PlayerCanvasView.kt (the silent looping video over the sleeve). Android
// used a second ExoPlayer on a TextureView; iOS loops an AVPlayerLayer: AVPlayerLooper for a
// progressive MP4 served from CanvasClipCache, seek-to-zero for Apple's HLS.

// MARK: - Which clip

extension Song {
    /// DownloadLibrary supplies both paths for saved catalogue tracks. Keep
    /// imported recordings and network-library filenames out of public searches.
    var canLookUpCanvas: Bool {
        guard !LocalMusicImporter.isImportedID(videoId) else { return false }
        guard let localUri else { return localPath == nil }
        return localPath != nil && URL(string: localUri)?.isFileURL == true
            && !videoId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Where a canvas comes from; the repository in the app, a fake in tests.
protocol PlayerCanvasLookup: Sendable {
    /// Anything already settled for this track, without a network request.
    func existingLookup(for song: Song, spotifyFirst: Bool) async -> Task<CanvasArtwork?, Never>?
    func cachedCanvas(for song: Song, spotifyFirst: Bool) async -> CanvasArtwork?
    func lookUpCanvas(for song: Song, spotifyFirst: Bool) async -> CanvasArtwork?
}

extension PlayerCanvasLookup {
    func existingLookup(for song: Song, spotifyFirst: Bool) async -> Task<CanvasArtwork?, Never>? { nil }
}

extension CanvasRepository: PlayerCanvasLookup {
    func cachedCanvas(for song: Song, spotifyFirst: Bool) async -> CanvasArtwork? {
        await cached(song, spotifyFirst: spotifyFirst)
    }

    func lookUpCanvas(for song: Song, spotifyFirst: Bool) async -> CanvasArtwork? {
        await canvasFor(song, spotifyFirst: spotifyFirst)
    }
}

/// The looping clip some releases publish alongside their cover, for the playing track, or nil —
/// a miss is the normal answer.
@MainActor
@Observable
final class PlayerCanvasModel {
    /// How long a lookup waits for the track's album name before going without it: long enough to
    /// cover the album lookup on a normal connection, short enough not to be noticed.
    nonisolated static let albumSettle: TimeInterval = 0.7

    private(set) var canvas: CanvasArtwork?
    /// Whether the clip has a frame on screen right now.
    var rendered: Bool { canvas.map { mix.isDisplayed($0) } ?? false }
    let mix = CanvasMix()

    /// The identity a clip is kept across: title and artist, not the video id. A version switch
    /// swaps the video id for another cut of the same song, and a canvas is searched for by title
    /// and artist — resetting on the id threw a playing clip out mid-loop.
    @ObservationIgnored private var identity: String?
    @ObservationIgnored private let albumSettle: TimeInterval

    init(albumSettle: TimeInterval = PlayerCanvasModel.albumSettle) {
        self.albumSettle = albumSettle
    }

    /// Finds the clip for `song`. Call from `.task(id:)` keyed on the song's id, album and the
    /// policy inputs.
    ///
    /// - Parameter allowed: the switch and the Wi-Fi-only rule (``CanvasPolicy``) together.
    func load(
        for song: Song?, allowed: Bool, spotifyFirst: Bool, spotifyDisabled: Bool = false, lookup: PlayerCanvasLookup
    ) async {
        guard !Task.isCancelled else { return }
        guard let song, allowed, song.canLookUpCanvas else {
            mix.reset()
            setCanvas(nil)
            identity = nil
            return
        }
        let key = "\(song.title)\u{1F}\(song.artist)"
        if key != identity || (spotifyDisabled && canvas?.source == .spotify) {
            identity = key
            setCanvas(nil)
        }
        // Anything settled for this track paints at once. Across a version switch the clip found
        // for the last cut is carried over — but only while it still answers to what is playing:
        // `matches` is what stops a preserved clip from being a different song's that shares a title.
        let trace = LoadingTrace()
        trace.mark("canvas requested")
        let cached = await lookup.cachedCanvas(for: song, spotifyFirst: spotifyFirst)
        let carried =
            canvas?.matches(title: song.title, artist: song.artist, album: song.albumName) == true ? canvas : nil
        // A skip during the lookup: the next track's load has taken over.
        guard !Task.isCancelled, identity == key else { return }
        setCanvas(cached ?? carried)
        if cached != nil { trace.mark("canvas cached") }

        // The album name lands a moment after the player opens and is what makes the catalogue
        // searches match. Give it that moment; if it arrives the task restarts, and a track with
        // no album still gets its search a beat later.
        if await settleOrJoinLookup(
            for: song, key: key, spotifyFirst: spotifyFirst, lookup: lookup, trace: trace)
        {
            return
        }
        let found = await lookup.lookUpCanvas(for: song, spotifyFirst: spotifyFirst)
        guard !Task.isCancelled, identity == key else { return }
        // Keep what an earlier pass found if this one comes back empty, rather than pulling a
        // playing clip out from under itself.
        trace.mark(found == nil ? "canvas missing" : "canvas found")
        if let found { setCanvas(found) }
    }

    private func settleOrJoinLookup(
        for song: Song, key: String, spotifyFirst: Bool, lookup: PlayerCanvasLookup, trace: LoadingTrace
    ) async -> Bool {
        guard canvas == nil, song.albumName == nil, albumSettle > 0 else { return false }
        if let pending = await lookup.existingLookup(for: song, spotifyFirst: spotifyFirst) {
            let found = await pending.value
            guard !Task.isCancelled, identity == key else { return true }
            if let found { setCanvas(found) }
            trace.mark("canvas joined")
            return true
        }
        try? await Task.sleep(for: .seconds(albumSettle))
        return Task.isCancelled
    }

    private func setCanvas(_ next: CanvasArtwork?) {
        guard next != canvas else { return }
        canvas = next
    }
}

// MARK: - The clip on screen

/// Clips downloaded once and looped from disk: a five-second clip behind a four-minute track loops
/// fifty times, and every loop re-downloading it was Android's "40 MB for one song".
enum PlayerCanvasClips {
    static let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appending(path: "com.music.bitchord/canvas", directoryHint: .isDirectory)
    static let cache = CanvasClipCache(directory: directory)
}

/// A clip's first frame, shown under the clip. A player takes about 0.4 s to show its first frame,
/// and a clip is framed unlike the still cover, so a sheet opening from the mini player had the
/// picture change as it reached the top. With the frame up from the start, the clip arriving over
/// it changes nothing.
@MainActor
enum PlayerCanvasPosters {
    private static let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 8
        return cache
    }()

    static func cached(for canvas: CanvasArtwork) -> UIImage? {
        images.object(forKey: canvas.url as NSString)
    }

    /// Nil until the clip is on disk: an HLS stream has no frame to read until it has been joined.
    @discardableResult
    static func load(for canvas: CanvasArtwork) async -> UIImage? {
        if let image = cached(for: canvas) { return image }
        guard let file = PlayerCanvasClips.cache.cachedLocalClip(for: CanvasArtwork(url: canvas.url)),
            let frame = await firstFrame(of: file)
        else { return nil }
        let image = UIImage(cgImage: frame)
        images.setObject(image, forKey: canvas.url as NSString)
        return image
    }

    private nonisolated static func firstFrame(of file: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 1200, height: 1200)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try? await generator.image(at: .zero).image
    }
}

/// The looping video over a track's cover, filling and clipped by whatever lays it out.
///
/// Silent, and it follows the transport: pausing the track stops the sleeve moving too. Nothing is
/// drawn until the first frame arrives and it fades in from there, so a failed or slow clip simply
/// leaves the still art showing. The fallback rendition gets one try if the first won't play.
struct PlayerCanvasView: View {
    let canvas: CanvasArtwork
    var isPlaying: Bool
    /// Halts decoding while the sleeve collapses into a panel and back; the last frame stays up.
    var pausedForTransition = false
    var decoders: CanvasDecoderPool?
    var contentMode: ContentMode = .fill
    var onRenderedChange: (Bool) -> Void = { _ in }
    var onAspectChange: (CGFloat) -> Void = { _ in }
    /// A frame off the clip as soon as it is displayed, then every
    /// ``ArtworkMeshBackdropStyle/canvasRefreshInterval`` while it plays, for a backdrop that
    /// re-tints around it; never a black or empty one. Nil when nothing wants one.
    var onFrame: ((ArtworkPixels) -> Void)?

    @Environment(AppModel.self) var app
    @State private var rendered = false
    @State private var source: URL?
    @State private var poster: UIImage?

    var body: some View {
        PlayerCanvasClipView(
            decoders: decoders,
            url: source,
            fallback: canvas.fallbackUrl.flatMap(URL.init(string:)),
            playing: isPlaying && app.isInForeground && !pausedForTransition,
            gravity: contentMode == .fill ? .resizeAspectFill : .resizeAspect,
            captureFrames: onFrame != nil && app.isInForeground,
            onRendered: { value in
                rendered = value
                onRenderedChange(value)
            },
            onAspect: onAspectChange,
            onFrame: { onFrame?($0) }
        )
        .opacity(rendered ? 1 : 0)
        .animation(.easeOut(duration: 0.32), value: rendered)
        .background {
            if let poster {
                Image(uiImage: poster)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.32), value: poster == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: canvas.url) {
            // A new clip starts hidden: the last one's `rendered` would show an empty layer.
            rendered = false
            source = nil
            poster = PlayerCanvasPosters.cached(for: canvas)
            // Mount a cached video immediately. Extracting its poster can run while it decodes.
            let trace = LoadingTrace()
            trace.mark("clip requested")
            guard !Task.isCancelled else { return }
            // Reuse the lock screen's assembled MP4 instead of opening a second HLS stream.
            let fetched: URL
            if let local = PlayerCanvasClips.cache.cachedLocalClip(for: CanvasArtwork(url: canvas.url)) {
                fetched = local
            } else {
                fetched = await PlayerCanvasClips.cache.fetchClip(for: canvas, session: BitChordHTTP.session)
            }
            // A cancelled fetch still answers (with the remote URL); the next clip's task owns `source`.
            guard !Task.isCancelled else { return }
            source = fetched
            trace.mark("clip source ready")
            // A clip this fetch brought down.
            if poster == nil { await showPoster() }
        }
        .onDisappear { onRenderedChange(false) }
    }

    private func showPoster() async {
        let image = await PlayerCanvasPosters.load(for: canvas)
        if !Task.isCancelled { poster = image }
    }
}

/// The AVPlayerLayer behind ``PlayerCanvasView``.
struct PlayerCanvasClipView: UIViewRepresentable {
    var decoders: CanvasDecoderPool?
    let url: URL?
    let fallback: URL?
    let playing: Bool
    let gravity: AVLayerVideoGravity
    let captureFrames: Bool
    let onRendered: (Bool) -> Void
    let onAspect: (CGFloat) -> Void
    let onFrame: (ArtworkPixels) -> Void

    func makeUIView(context: Context) -> PlayerCanvasUIView {
        let view = PlayerCanvasUIView()
        view.decoders = decoders
        view.playerLayer.videoGravity = gravity
        return view
    }

    func updateUIView(_ view: PlayerCanvasUIView, context: Context) {
        view.playerLayer.videoGravity = gravity
        view.onRendered = onRendered
        view.onAspect = onAspect
        view.onFrame = captureFrames ? onFrame : nil
        view.mount(url, fallback: fallback)
        view.setPlaying(playing)
    }

    static func dismantleUIView(_ view: PlayerCanvasUIView, coordinator: ()) {
        // SwiftUI is destroying this view's state: a callback that sets it now traps on exclusive
        // access. The view's `.onDisappear` already tells the parent the clip is gone.
        view.onRendered = { _ in }
        view.onAspect = { _ in }
        view.onFrame = nil
        view.tearDown()
    }
}

/// The small state machine behind ``PlayerCanvasUIView/mount(_:fallback:)``: which clip the view
/// was asked for, which rendition is actually playing, and whether the fallback has had its one
/// try.
///
/// Kept apart from the player so the mount/fallback churn that flickered the artwork can be tested
/// without an AVPlayer. The bug it fixes: SwiftUI calls `mount` on every update, including the
/// twice-a-second position ticks, and the view compared the request against the rendition actually
/// playing. Once a failure had moved playback to the fallback, the next update saw the original
/// request differ from the mounted fallback, tore the player down and restarted the original,
/// which failed again — a rebuild several times a second. Remembering the *requested* url instead
/// makes a repeated request a no-op, exactly as Android's own `url` state does.
struct PlayerCanvasMountState: Equatable {
    /// What the view last asked for. A repeated request for this is a no-op however the player
    /// ended up — on the fallback, or given up — so a SwiftUI update cannot disturb a playing clip.
    private(set) var requested: URL?
    /// The rendition actually playing: the requested url until it fails, then the fallback.
    var playing: URL?
    var fallback: URL?
    private(set) var triedFallback = false

    enum Change: Equatable {
        /// The player already holds this request.
        case unchanged
        /// Tear down and start from this url; nil is a request for nothing.
        case start(URL?)
        /// Nothing left to try: stop, leave the still art up, and retry nothing.
        case stop
    }

    /// A SwiftUI update asking for `url` with `fallback`.
    mutating func mount(_ url: URL?, fallback: URL?) -> Change {
        guard url != requested else { return .unchanged }
        requested = url
        playing = url
        self.fallback = fallback
        triedFallback = false
        return .start(url)
    }

    /// The rendition playing failed: one try at the fallback, then nothing.
    mutating func failed() -> Change {
        guard !triedFallback, let fallback, fallback != playing else { return .stop }
        triedFallback = true
        playing = fallback
        return .start(fallback)
    }

    /// The view was dismantled; the next mount starts fresh.
    mutating func reset() {
        self = PlayerCanvasMountState()
    }
}
