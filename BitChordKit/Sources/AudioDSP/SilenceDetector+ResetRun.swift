import Foundation

extension SilenceDetector {

    func resetRun(emitInterrupted: Bool) {
        let renderState = render
        if emitInterrupted && renderState.pointee.inRun && renderState.pointee.outputSinceNoise > 0 {
            emit(.interrupted, endFrame: renderState.pointee.nextFrame, trailing: 0, reachedEndOfStream: false)
        }
        clearRun()
        publishPhase()
    }

    func clearRun() {
        let renderState = render
        renderState.pointee.inRun = false
        renderState.pointee.contents = 0
        renderState.pointee.outputSinceNoise = 0
        renderState.pointee.keptLeading = 0
        renderState.pointee.phase = .sound
    }

    func emit(_ kind: SilenceEvent.Kind, endFrame: Int64, trailing: Int64, reachedEndOfStream: Bool) {
        let renderState = render
        let span = SilenceSpan(
            startFrame: renderState.pointee.runStart,
            endFrame: endFrame,
            keptLeadingFrames: renderState.pointee.keptLeading,
            keptTrailingFrames: trailing,
            sampleRate: Double(renderState.pointee.sampleRate),
            reachedEndOfStream: reachedEndOfStream)
        events.push(SilenceEvent(kind: kind, span: span))
    }

    func publishPhase() {
        let value = Int64(render.pointee.phase.rawValue)
        if phaseWord.load() != value { phaseWord.store(value) }
    }

    /// Media3's `durationUsToFrames`: whole microseconds × rate / 1e6, truncated.
    static func frames(for duration: TimeInterval, sampleRate: Int) -> Int {
        let microseconds = Int64((duration * 1_000_000).rounded())
        return Int(microseconds * Int64(sampleRate) / 1_000_000)
    }

    // ---- Offline -----------------------------------------------------------

    /// Every span "skip silence" would shorten in a whole decoded stream of
    /// interleaved Float32 samples — for audio decoded before it plays. Spans
    /// Media3 fades but keeps whole (a silence exactly the minimum long) have
    /// nothing to seek over and are left out.
    public static func scan(
        interleaved samples: UnsafeBufferPointer<Float>,
        channelCount: Int,
        sampleRate: Double,
        configuration: SilenceSkipConfiguration = .bitChord
    ) -> [SilenceSpan] {
        precondition(channelCount > 0, "channelCount must be positive: \(channelCount)")
        guard let base = samples.baseAddress else { return [] }
        let detector = SilenceDetector(configuration: configuration)
        detector.isEnabled = true
        detector.configure(sampleRate: sampleRate, channelCount: channelCount)
        let totalFrames = samples.count / channelCount
        let chunk = 4_096
        var spans: [SilenceSpan] = []
        func collect() {
            while let event = detector.nextEvent() {
                if event.kind == .ended && event.span.skippedFrames > 0 { spans.append(event.span) }
            }
        }
        var frame = 0
        while frame < totalFrames {
            let count = min(chunk, totalFrames - frame)
            let channels = DSPChannels(
                interleaved: UnsafeMutablePointer(mutating: base + frame * channelCount),
                channelCount: channelCount, frameCount: count)
            detector.process(channels)
            collect()
            frame += count
        }
        detector.finish()
        collect()
        return spans
    }
}

/// Fixed-capacity single-producer/single-consumer queue of `SilenceEvent`s.
/// The producer (audio thread) never blocks or allocates; when the consumer
/// falls behind, new events are dropped and counted.
final class SilenceEventRing: @unchecked Sendable {
    let capacity: Int
    private let storage: UnsafeMutablePointer<SilenceEvent>
    private let head = AtomicWord(0) // next slot to read; written by the consumer
    private let tail = AtomicWord(0) // next slot to write; written by the producer
    private let dropped = AtomicWord(0)

    init(capacity: Int) {
        precondition(capacity > 0, "capacity must be positive")
        self.capacity = capacity
        storage = .allocate(capacity: capacity)
    }

    deinit {
        storage.deallocate()
    }

    var droppedCount: Int { Int(dropped.load()) }

    /// Producer side.
    @discardableResult
    func push(_ event: SilenceEvent) -> Bool {
        let tail = self.tail.load()
        guard tail - head.load() < Int64(capacity) else {
            dropped.store(dropped.load() + 1)
            return false
        }
        (storage + Int(tail % Int64(capacity))).initialize(to: event)
        self.tail.store(tail + 1)
        return true
    }

    /// Consumer side.
    func pop() -> SilenceEvent? {
        let head = self.head.load()
        guard head < tail.load() else { return nil }
        let event = storage[Int(head % Int64(capacity))]
        self.head.store(head + 1)
        return event
    }
}
