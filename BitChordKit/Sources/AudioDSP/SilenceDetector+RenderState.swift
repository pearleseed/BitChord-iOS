import Foundation

extension SilenceDetector {

    struct RenderState {
        var sampleRate = 0
        var channelCount = 0
        var bytesPerFrame = 0
        var halfBufferFrames = 0
        var bufferFrames = 0
        var maxKeepFrames = 0
        var threshold: Float = 1
        var wasEnabled = false

        var nextFrame: Int64 = 0
        var inRun = false
        var runStart: Int64 = 0
        var contents = 0
        var outputSinceNoise = 0
        var keptLeading: Int64 = 0
        var phase = SilencePhase.sound
    }

    // ---- Control side ------------------------------------------------------

    /// The "skip silence" setting. Off by default, as on Android. Switching it
    /// off abandons any run in progress at the next block.
    public var isEnabled: Bool {
        get { enabledFlag.load() != 0 }
        set { enabledFlag.store(newValue ? 1 : 0) }
    }

    /// The detector's phase as of the last block it analysed.
    public var phase: SilencePhase {
        SilencePhase(rawValue: Int(phaseWord.load())) ?? .sound
    }

    /// Events the ring had no room for because nobody was reading them.
    public var droppedEventCount: Int {
        events.droppedCount
    }

    /// The oldest undelivered event, or nil.
    public func nextEvent() -> SilenceEvent? {
        events.pop()
    }

    /// Every undelivered event, oldest first.
    public func drainEvents() -> [SilenceEvent] {
        var drained: [SilenceEvent] = []
        while let event = events.pop() { drained.append(event) }
        return drained
    }

    /// Announces that the player is about to seek to [frame] to skip the silence
    /// in progress, so the next discontinuity continues the same run instead of
    /// abandoning it. The frames jumped over are accounted as silence played
    /// through Media3's rules, so the phase and the span's kept/skipped figures
    /// come out as they would have on Android.
    public func expectSeek(toFrame frame: Int64) {
        pendingSeek.store(frame)
    }

    // ---- Audio side --------------------------------------------------------

    public func configure(sampleRate: Double, channelCount: Int) {
        let renderState = render
        let rate = Int(sampleRate.rounded())
        renderState.pointee.sampleRate = rate
        renderState.pointee.channelCount = channelCount
        // Media3 counts in 16-bit frames: its shortening arithmetic rounds to
        // whole bytes of a 16-bit frame, and so does this.
        renderState.pointee.bytesPerFrame = max(channelCount, 1) * 2
        // Half the minimum on each side of the cut, as Media3 splits its
        // "maybe silence" buffer. Media3 1.11 mixes frames and bytes twice:
        // it sizes that buffer in bytes from a count of frames (so for 16-bit
        // stereo its floor is 250 ms, not the second BitChord asked for), and
        // its keep-limit subtracts that byte length from a frame count (so a
        // long silence stops at about 1.6 s kept, not 2 s). The iOS port uses
        // the durations BitChord configured — the Kotlin comment on
        // MIN_SILENCE_US says a one-second floor is the point of the setting.
        // SilenceDetectionTests.testWhatAnAndroidPhoneActuallySkips measures the gap.
        let minimumFrames = Self.frames(for: configuration.minimumSilenceDuration, sampleRate: rate)
        renderState.pointee.halfBufferFrames = minimumFrames / 2
        renderState.pointee.bufferFrames = renderState.pointee.halfBufferFrames * 2
        renderState.pointee.maxKeepFrames = Self.frames(for: configuration.maxSilenceToKeepDuration, sampleRate: rate)
        renderState.pointee.threshold = configuration.thresholdAmplitude
        renderState.pointee.nextFrame = 0
        resetRun(emitInterrupted: false)
    }

    /// Analyses [channels], taking its first frame to follow the previous block's last.
    public func process(_ channels: DSPChannels) {
        process(channels, sourceFramePosition: nil)
    }

    /// Analyses [channels], whose first frame is [sourceFramePosition] in the
    /// item's timeline (from the tap's source time range). A position that
    /// doesn't follow on from the last block is a seek: the run in progress is
    /// abandoned (reported as `.interrupted`) unless `expectSeek` announced it.
    /// The audio is never modified.
    public func process(_ channels: DSPChannels, sourceFramePosition: Int64?) {
        let renderState = render
        let frameCount = channels.frameCount
        let enabled = enabledFlag.load() != 0
        if !enabled {
            if renderState.pointee.wasEnabled {
                resetRun(emitInterrupted: true)
                renderState.pointee.wasEnabled = false
            }
            renderState.pointee.nextFrame = (sourceFramePosition ?? renderState.pointee.nextFrame) + Int64(frameCount)
            return
        }
        renderState.pointee.wasEnabled = true
        let channelCount = renderState.pointee.channelCount
        guard frameCount > 0, renderState.pointee.bufferFrames >= 2, channels.channelCount == channelCount else {
            renderState.pointee.nextFrame = (sourceFramePosition ?? renderState.pointee.nextFrame) + Int64(frameCount)
            return
        }

        if let position = sourceFramePosition,
            abs(position - renderState.pointee.nextFrame) > DSPChain.continuityToleranceFrames
        {
            handleDiscontinuity(to: position)
        }

        let stride = channels.stride
        let threshold = renderState.pointee.threshold
        let first = renderState.pointee.nextFrame
        // Silent frames are counted up and handed to the state machine a run at a time.
        var silentFrom = -1
        var frame = 0
        while frame < frameCount {
            let index = frame * stride
            var loud = false
            var channel = 0
            while channel < channelCount {
                if abs(channels.base(of: channel)[index]) >= threshold {
                    loud = true
                    break
                }
                channel += 1
            }
            if loud {
                if silentFrom >= 0 {
                    advanceSilence(by: frame - silentFrom, from: first + Int64(silentFrom))
                    silentFrom = -1
                }
                if renderState.pointee.inRun { endRun(at: first + Int64(frame), reachedEndOfStream: false) }
            } else if silentFrom < 0 {
                silentFrom = frame
            }
            frame += 1
        }
        if silentFrom >= 0 {
            advanceSilence(by: frameCount - silentFrom, from: first + Int64(silentFrom))
        }
        renderState.pointee.nextFrame = first + Int64(frameCount)
        publishPhase()
    }

    /// End of stream: a silence still open here is the track's run-out, and
    /// ends at the last frame analysed (Media3's `onQueueEndOfStream`).
    public func finish() {
        let renderState = render
        if renderState.pointee.inRun { endRun(at: renderState.pointee.nextFrame, reachedEndOfStream: true) }
        publishPhase()
    }

    /// Forgets the run in progress and restarts frame counting at zero.
    public func flush() {
        resetRun(emitInterrupted: true)
        render.pointee.nextFrame = 0
        pendingSeek.store(Self.noSeek)
    }

    public func reset() {
        resetRun(emitInterrupted: false)
        let renderState = render
        renderState.pointee.nextFrame = 0
        renderState.pointee.sampleRate = 0
        renderState.pointee.channelCount = 0
        renderState.pointee.bufferFrames = 0
        renderState.pointee.halfBufferFrames = 0
        pendingSeek.store(Self.noSeek)
    }

    // ---- Media3's state machine, in frames ---------------------------------

    /// [count] silent frames, the first at [position]. Walks Media3's buffer a
    /// fill at a time rather than a frame at a time.
    private func advanceSilence(by count: Int, from position: Int64) {
        let renderState = render
        if !renderState.pointee.inRun {
            renderState.pointee.inRun = true
            renderState.pointee.runStart = position
            renderState.pointee.contents = 0
            renderState.pointee.outputSinceNoise = 0
            renderState.pointee.keptLeading = 0
            renderState.pointee.phase = .pending
        }
        var remaining = count
        var next = position
        while remaining > 0 {
            let step = min(remaining, renderState.pointee.bufferFrames - renderState.pointee.contents)
            renderState.pointee.contents += step
            next += Int64(step)
            remaining -= step
            if renderState.pointee.contents == renderState.pointee.bufferFrames {
                bufferFilled(lastFrame: next - 1)
            }
        }
    }

    /// Media3's `outputShortenedSilenceBuffer(false)`: the buffer is full.
    private func bufferFilled(lastFrame position: Int64) {
        let renderState = render
        let half = renderState.pointee.halfBufferFrames
        if renderState.pointee.outputSinceNoise == 0 {
            // FADE_OUT: the first half-buffer of silence is kept, as padding.
            renderState.pointee.keptLeading += Int64(half)
            renderState.pointee.outputSinceNoise += half
            renderState.pointee.contents -= half
            renderState.pointee.phase = .shortening
            emit(.started, endFrame: position + 1, trailing: 0, reachedEndOfStream: false)
        } else {
            // MUTE: consume all but the half-buffer held back for the fade-in,
            // keeping the retention ratio of it until the maximum is reached.
            let consumed = renderState.pointee.contents - half
            let kept = shortened(consumed)
            renderState.pointee.keptLeading += Int64(kept)
            renderState.pointee.outputSinceNoise += kept
            renderState.pointee.contents -= consumed
        }
        if renderState.pointee.phase == .shortening && neededBytes() <= 0 {
            renderState.pointee.phase = .discarding
            emit(.discarding, endFrame: position + 1, trailing: 0, reachedEndOfStream: false)
        }
    }

    /// Sound resumed at [position] (or the stream ended there).
    private func endRun(at position: Int64, reachedEndOfStream: Bool) {
        let renderState = render
        if renderState.pointee.outputSinceNoise > 0 {
            // FADE_IN: the held-back half-buffer, plus the retention ratio of
            // whatever silence arrived after it.
            let half = renderState.pointee.halfBufferFrames
            let remainder = renderState.pointee.contents - half
            let trailing = Int64(half + shortened(remainder))
            emit(.ended, endFrame: position, trailing: trailing, reachedEndOfStream: reachedEndOfStream)
        }
        // Otherwise the silence was shorter than the minimum and Media3 hands it
        // on unchanged (DO_NOT_CHANGE_VOLUME): nothing to skip, nothing to report.
        clearRun()
    }

    /// Media3's `calculateShortenedSilenceLength`, in frames. Float arithmetic
    /// and byte alignment as Media3 does them, so the frame counts agree.
    private func shortened(_ frames: Int) -> Int {
        let renderState = render
        let bytesPerFrame = renderState.pointee.bytesPerFrame
        let available = Float(max(neededBytes(), 0))
        let value = min(Float(frames * bytesPerFrame) * configuration.silenceRetentionRatio + 0.5, available)
        return Int(value) / bytesPerFrame
    }

    /// Bytes of silence that may still be kept before the maximum, net of the
    /// fade-in half-buffer that will be kept at the end.
    private func neededBytes() -> Int {
        let renderState = render
        return (renderState.pointee.maxKeepFrames - renderState.pointee.outputSinceNoise)
            * renderState.pointee.bytesPerFrame - renderState.pointee
            .halfBufferFrames * renderState.pointee.bytesPerFrame
    }

    private func handleDiscontinuity(to position: Int64) {
        let renderState = render
        let announced = pendingSeek.exchange(Self.noSeek)
        let tolerance = Int64(max(2_048, renderState.pointee.sampleRate / 20))
        let continuesRun =
            announced != Self.noSeek && abs(position - announced) <= tolerance && renderState.pointee.inRun
            && renderState.pointee.outputSinceNoise > 0 && position > renderState.pointee.nextFrame
        if continuesRun {
            // The frames jumped over were silence the player chose not to hear:
            // account for them as Media3 would have, had they been played through.
            advanceSilence(by: Int(position - renderState.pointee.nextFrame), from: renderState.pointee.nextFrame)
        } else {
            resetRun(emitInterrupted: true)
        }
        renderState.pointee.nextFrame = position
    }
}
