import AVFoundation
import BitChordCore
import Canvas
import CoreImage
import Observation
import SwiftUI
import Theming
import UIKit

/// Owns the silent player, its looper, the ready-for-display observation and the frame reads.
///
/// `onRendered(true)` is reported only once `AVPlayerLayer.isReadyForDisplay` says a decoded frame
/// is on the layer — until then the view above keeps the layer transparent and the still art is
/// what shows. Frame reads for the backdrop follow ``CanvasFrameReadSchedule``: the first as soon
/// as the clip is displayed, then every few seconds while it plays; black or missing reads are
/// dropped here, before they can reach a mesh.
final class PlayerCanvasUIView: UIView {
    /// A sublayer, not the view's own layer, so its resize happens here with actions off. The dock
    /// resizes this view on every frame of an open or close, and a player layer resized outside
    /// an animation moves its picture with an implicit one: the clip trailed the sleeve, held
    /// still, jumped, and landed oversized over the mini player before settling, where a still
    /// cover flew smoothly.
    let playerLayer = AVPlayerLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        // The video inside is laid out now, under the same no-actions transaction.
        playerLayer.layoutIfNeeded()
        CATransaction.commit()
    }

    var onRendered: (Bool) -> Void = { _ in }
    var onAspect: (CGFloat) -> Void = { _ in }
    var onFrame: ((ArtworkPixels) -> Void)? {
        didSet {
            guard (oldValue == nil) != (onFrame == nil) else { return }
            if onFrame == nil {
                detachOutput()
            } else {
                attachOutput(to: player?.currentItem)
            }
            if displayed { apply(schedule.displayChanged(onFrame != nil)) }
        }
    }

    weak var decoders: CanvasDecoderPool?
    var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var mountState = PlayerCanvasMountState()
    private var wantsPlay = false
    var displayed = false
    private var schedule = CanvasFrameReadSchedule()
    private var readTimer: Timer?
    private var readyObservation: NSKeyValueObservation?
    private var statusObservation: NSKeyValueObservation?
    private var itemObservation: NSKeyValueObservation?
    private var videoOutput: AVPlayerItemVideoOutput?
    private weak var attachedItem: AVPlayerItem?
    private var endObserver: NSObjectProtocol?
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    func mount(_ url: URL?, fallback: URL?) {
        switch mountState.mount(url, fallback: fallback) {
        case .unchanged:
            break
        case .start(let next):
            tearDownPlayer()
            guard let next else { return }
            start(next)
        case .stop:
            break
        }
    }

    private var displayTrace = LoadingTrace()

    func start(_ url: URL) {
        displayTrace = LoadingTrace()
        displayTrace.mark("decoder started")
        decoders?.acquire(self)
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        let player = AVQueuePlayer()
        // Silent, and never the app's audio: taking focus here would duck the music it decorates.
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.allowsExternalPlayback = false
        configureLooping(player: player, item: item, url: url)
        self.player = player
        observe(player: player)
        if wantsPlay { player.play() }
    }

    private func configureLooping(player: AVQueuePlayer, item: AVPlayerItem, url: URL) {
        if url.pathExtension.lowercased() == "m3u8" {
            // AVPlayerLooper can't loop an HLS playlist; going back to zero at the end can, as long
            // as the queue keeps the finished item rather than advancing past it.
            player.actionAtItemEnd = .none
            player.insert(item, after: nil)
            endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self, weak player] _ in
                MainActor.assumeIsolated {
                    guard let self, let player, self.player === player else { return }
                    player.seek(to: .zero)
                    if self.wantsPlay { player.play() }
                }
            }
        } else {
            looper = AVPlayerLooper(player: player, templateItem: item)
        }
    }

    private func observe(player: AVQueuePlayer) {
        // The looper plays copies of its template item; the output follows whichever is current,
        // attached before that copy decodes so a read on first display finds a buffer waiting.
        let playerID = ObjectIdentifier(player)
        itemObservation = player.observe(\.currentItem, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.player, ObjectIdentifier(player) == playerID else { return }
                self.attachOutput(to: player.currentItem)
            }
        }
        attachOutput(to: player.currentItem)
        statusObservation = player.observe(\.currentItem?.status, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, let player = self.player, ObjectIdentifier(player) == playerID else { return }
                if player.currentItem?.status == .failed {
                    self.failed()
                } else if !self.wantsPlay, player.status == .readyToPlay, player.currentItem?.status == .readyToPlay {
                    player.preroll(atRate: 1) { _ in }
                }
            }
        }
        playerLayer.player = player
        readyObservation = playerLayer.observe(
            \.isReadyForDisplay, options: [.initial, .new]
        ) { [weak self] layer, _ in
            let ready = layer.isReadyForDisplay
            Task { @MainActor [weak self] in
                guard let self, let player = self.player, ObjectIdentifier(player) == playerID else { return }
                self.displayChanged(ready)
            }
        }
    }

    private func attachOutput(to item: AVPlayerItem?) {
        guard onFrame != nil, let item, item !== attachedItem else { return }
        let output =
            videoOutput
            ?? AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
        videoOutput = output
        if let attachedItem, attachedItem.outputs.contains(where: { $0 === output }) { attachedItem.remove(output) }
        if !item.outputs.contains(where: { $0 === output }) { item.add(output) }
        attachedItem = item
    }

    private func displayChanged(_ ready: Bool) {
        guard player != nil, ready != displayed else { return }
        if ready { displayTrace.mark("frame ready") }
        displayed = ready
        onRendered(ready)
        if ready { reportAspect() }
        apply(schedule.displayChanged(ready && onFrame != nil))
    }

    func failed() {
        switch mountState.failed() {
        case .start(let next):
            tearDownPlayer()
            guard let next else { return }
            start(next)
        case .stop:
            setUndisplayed()
        case .unchanged:
            break
        }
    }

    func setPlaying(_ playing: Bool) {
        guard wantsPlay != playing else { return }
        wantsPlay = playing
        if playing { player?.play() } else { player?.pause() }
        // Called on every SwiftUI update; only a real change may touch the pending read.
        guard playing != schedule.playing else { return }
        apply(schedule.playingChanged(playing))
    }

    private func reportAspect() {
        guard let track = player?.currentItem?.presentationSize, track.height > 0 else { return }
        onAspect(track.width / track.height)
    }

    // MARK: Frame reads

    private func apply(_ next: CanvasFrameReadSchedule.Next) {
        readTimer?.invalidate()
        readTimer = nil
        switch next {
        case .none:
            break
        case .now:
            // One run-loop turn, so the frame that just made the layer ready is the one read
            // (Android's `withFrameMillis {}` before its first capture).
            DispatchQueue.main.async { [weak self] in self?.readFrame() }
        case .after(let delay):
            readTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in self?.readFrame() }
            }
        }
    }

    private func readFrame() {
        guard displayed, player != nil, let onFrame else { return }
        let pixels = captureFrame()
        let valid = pixels.map { !$0.isLikelyBlackFrame } ?? false
        if valid, let pixels { onFrame(pixels) }
        apply(schedule.readFinished(valid: valid))
    }

    /// One small frame off the clip at its current time. Small is the whole cost: the one caller
    /// averages the frame down to a handful of colours.
    private func captureFrame() -> ArtworkPixels? {
        guard let output = videoOutput, let item = player?.currentItem else { return nil }
        attachOutput(to: item)
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        // Not gated on hasNewPixelBuffer: a paused clip still has the frame on screen worth reading.
        guard
            let buffer = output.copyPixelBuffer(
                forItemTime: time.isValid ? time : item.currentTime(), itemTimeForDisplay: nil)
                ?? output.copyPixelBuffer(forItemTime: item.currentTime(), itemTimeForDisplay: nil)
        else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        let scale = 128 / max(image.extent.width, image.extent.height, 1)
        let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = Self.ciContext.createCGImage(small, from: small.extent) else { return nil }
        return ArtworkPixels(image: cgImage)
    }

    // MARK: Teardown

    private func setUndisplayed() {
        if displayed { onRendered(false) }
        displayed = false
        apply(schedule.displayChanged(false))
    }

    private func tearDownPlayer() {
        setUndisplayed()
        readyObservation = nil
        statusObservation = nil
        itemObservation = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        looper?.disableLooping()
        looper = nil
        player?.cancelPendingPrerolls()
        player?.pause()
        detachOutput()
        playerLayer.player = nil
        if let player {
            player.removeAllItems()
            decoders?.retire(self, player: player)
        }
        player = nil
    }

    private func detachOutput() {
        if let output = videoOutput, let attachedItem, attachedItem.outputs.contains(where: { $0 === output }) {
            attachedItem.remove(output)
        }
        attachedItem = nil
        videoOutput = nil
    }

    func tearDown() {
        tearDownPlayer()
        mountState.reset()
    }
}

/// Per Now Playing surface. A rotation or dock change may mount the replacement
/// view before SwiftUI dismantles the old ones. Detach the oldest decoder first.
@MainActor
final class CanvasDecoderPool {
    private struct Slot {
        weak var owner: PlayerCanvasUIView?
    }

    private var slots: [Slot] = []
    private var retired: [AVQueuePlayer] = []
    private var releaseTask: Task<Void, Never>?
    var isMixing = false

    func acquire(_ view: PlayerCanvasUIView) {
        slots.removeAll { $0.owner == nil || $0.owner === view }
        if slots.count == 2 {
            let previous = slots.removeFirst().owner
            previous?.tearDown()
        }
        slots.append(Slot(owner: view))
    }

    func retire(_ view: PlayerCanvasUIView, player: AVQueuePlayer) {
        slots.removeAll { $0.owner == nil || $0.owner === view }
        // Items and outputs have already been detached. Bound even the empty
        // player shells during a burst of skips and release off the final frame.
        if retired.count == 2 { retired.removeFirst() }
        retired.append(player)
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            repeat {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            } while self?.isMixing == true
            self?.retired.removeAll()
        }
    }
}
